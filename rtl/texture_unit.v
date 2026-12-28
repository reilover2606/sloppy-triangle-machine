// Looks up textures for new colors. Pixels go in and come out in the same order;
// those that reuse a color pass straight along.
//
// The cache looks ahead. A pixel's texture blocks are looked up as it arrives, and
// missing ones are asked for at once. The pixel then waits in a queue while the
// memory works. A missing block is only put in the cache when the pixel that
// asked for it gets to the front, by which time every earlier pixel has read what
// it needed, so nothing is replaced too soon.
//
// A texture is 1024x1024 texels of 4 bytes (blue, green, red, unused), followed by
// its half-size version, and so on down to 4x4. Each is stored in 64-byte blocks of
// 4x4 texels, in an order that keeps neighbours close (x and y bits interleaved).
// Textures are 8 MB apart. A texel of 128 leaves the color as it is.
//
// With smooth textures, every pixel gets a blend of the four texels around it, and the
// color between its triangle's corners. A block of pixels shares only the choice of the
// four, see cell_pick. Holes and glow go by the nearest one. Only one texture is used.
//
// A triangle can name a texture of its own instead of the frame's. In its record:
//   bytes 44 to 47: where the texture starts, a multiple of 64, plus how many times
//                   smaller than 1024x1024 it is: 0 to 8 halvings
//                   plus 16 if it's squeezed: its blocks are 8 bytes, in the same order. See unsqueeze
//   byte 48:        1: correct for distance   2: see-through   4: always color every pixel
//                   8: glows where a texel's fourth byte is even: drawn as it is
//                   bits 4 to 7: the surface's number, for outlines, see ink_test
//   byte 49:        0 for a solid triangle. Otherwise it's glass, and this is how much of what's
//                   behind it is hidden, in 1/256. See pixel_blend
//   byte 50:        1 for glass that's a shadow, which a pixel has only once. See layer_insert
//                   The other 15 bits of this and byte 51 say how much of each corner's light comes from the sun,
//                   0 to 31 in 32, a lowest: shadows take that away. See shadows
//   bytes 52 to 63: a light map, see light_unit: its address, plus how far apart its texels
//                   are; then the place on it where u is 0, and where v is
//                   Bit 5 of the address: it's added to the color instead of multiplied by it.
//                   Bit 4: it's shine, see light_unit. Bytes 56 to 59 then have the corners' places
//                   across the picture, 10 bits each, and bytes 60 to 63 those down it
//                   Bits 4 and 3: it's bumps, see light_unit. The address is then a start like the texture's,
//                   and those bytes have how much lighter each corner gets by leaning right and up
// A smaller texture is stored like the end of a large one. Its "start" is where the
// large one's would have been, so usually somewhere before it: see sloppy_texture in
// software/sloppy.h. u and v count its own texels, and it repeats after its own size.
// Where a see-through texture's fourth byte is below 128 there is nothing at all.
module texture_unit #(
  parameter PW = 8,                  // bits that just go along
  parameter LINES_LOG = 9            // blocks in the cache: 512 is 32 KB
) (
  input              clk, reset,
  input              smooth,
  input              in_valid,
  output             in_ready,
  input      [25:0]  in_start,       // the texture, in blocks
  input              in_squeezed,    // its blocks are 8 bytes
  input      [1:0]   in_count_log,   // 0, 1, 2: average 1, 2 or 4 textures
  input      [3:0]   in_smaller,     // halvings from 1024x1024, 0 to 8
  input              in_see_through, in_glows,
  input              in_skip,        // needs nothing, it only goes along
  input              in_fresh,       // needs a color; the first of its block
  input      [3:0]   in_block,
  input      [3:0]   in_level,       // 0 is full size, up to 8 - smaller
  input      [15:0]  in_u, in_v,     // texels, 4 fraction bits
  input              wide,           // keep colors up to twice as bright as white: 510 is white, instead of 255
  input      [23:0]  in_rgb,
  input      [PW-1:0] in_data,
  output             out_valid,
  input              out_ready,
  output             out_fresh,
  output             out_hole,       // there is nothing here
  output             out_glow,       // light doesn't change it
  output     [29:0]  out_rgb,
  output     [PW-1:0] out_data,
  output             quiet,
  output reg         ev_miss,
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,       // see texture_store
  input              rvalid,
  input      [127:0] rdata
);
  // ------------------------------------------------------- one lookup per clock
  reg         clearing;                      // the cache starts out empty
  reg         hold_miss;
  wire        hold_f, hold_l;
  wire        stall = clearing || hold_miss || hold_f || hold_l;
  reg  [1:0]  image;
  wire        final_image = image == (in_count_log[1] ? 2'd3 : {1'b0, in_count_log[0]});
  // smooth: a lookup for each block that the four of a cell are in, 1, 2 or 4 of them
  wire        s_ready, s_empty, s_valid, s_miss, s_hold;
  wire [23:0] s_cell;
  wire [3:0]  s_place;
  wire [8:0]  s_fu, s_fv;
  reg  [1:0]  corner;                        // {the lower ones, the right ones}
  wire        two_wide = s_cell[1:0] == 2'd3, two_high = s_cell[11:10] == 2'd3;
  wire        final_block = (corner[0] || !two_wide) && (corner[1] || !two_high);
  wire        s_look = smooth && !s_empty && !clearing && !hold_miss && !hold_l;
  wire        wants = in_fresh && !in_skip;
  wire        look = smooth ? s_look : in_valid && wants && !stall;
  assign in_ready = smooth ? s_ready && !hold_f : !stall && (!wants || final_image);
  wire [25:0] s_start;
  wire        s_squeezed;
  wire [3:0]  s_smaller;
  cell_pick #(.TW(31)) pick (
    .clk(clk), .reset(reset), 
    .in_on(!in_skip), .in_tag({in_squeezed, in_start, in_smaller}), .in_off_u(-21'd128), .in_off_v(-21'd128),
    .in_valid(smooth && in_valid && !hold_f), .in_ready(s_ready), .in_fresh(in_fresh), .in_block(in_block), .in_level(in_level), .in_u({in_u, 4'd0}), .in_v({in_v, 4'd0}),
    .out_valid(s_valid), .out_miss(s_miss), .out_place(s_place), .out_fu(s_fu), .out_fv(s_fv), .out_hold(s_hold),
    .want_empty(s_empty), .want(s_cell), .want_tag({s_squeezed, s_start, s_smaller}), .want_pop(s_look && final_block));

  // 1: the texel in that size of the texture
  reg         v1, v2, v3, v4, v5;
  reg  [9:0]  tu, tv;
  reg  [3:0]  level1;                        // counted from 1024x1024
  wire [9:0]  inside_it = 10'h3ff >> level1;
  reg  [1:0]  image1, image2;
  reg  [25:0] start1;
  reg         squeezed1, squeezed2;
  reg  [LINES_LOG-1:0] start2;
  reg  [2:0]  kind1, kind2, kind3, kind4, kind5;     // {the last one of its color, how many to average; smooth: corner}
  // 2: its block
  reg  [16:0] first1;                        // where this size starts, in blocks
  reg  [25:0] first2;
  reg         last2;
  reg  [15:0] near2;
  reg  [3:0]  inner1;                        // smooth: where the cell's first texel is in its block
  reg  [3:0]  level2, inner2, inner3, inner4, inner5;
  // 3: the block's address, and its place in the cache. Its number: {which eighth of what's there, whether it's squeezed, address}
  reg  [29:0] line3;
  reg  [LINES_LOG-1:0] place3, place4, place5;
  // 4: what is there now. 5: is it the same block?
  reg  [29:0] line4, line5;
  reg  [30:0] tag4;
  reg         miss5;
  reg  [30:0] tags [0:(1<<LINES_LOG)-1];     // {valid, line}
  reg  [LINES_LOG-1:0] clear_at;
  wire [LINES_LOG-1:0] near_place = near2[LINES_LOG-1:0];
  wire [LINES_LOG-1:0] mix_place  = {image2, {(LINES_LOG-2){1'b0}}} ^ {{(LINES_LOG-8){1'b0}}, level2, 4'd0}
                                    ^ start2;
  integer i;
  always @* case (level1)
    4'd0: first1 = 17'd0;     4'd1: first1 = 17'd65536; 4'd2: first1 = 17'd81920;
    4'd3: first1 = 17'd86016; 4'd4: first1 = 17'd87040; 4'd5: first1 = 17'd87296;
    4'd6: first1 = 17'd87360; 4'd7: first1 = 17'd87376; default: first1 = 17'd87380;
  endcase
  always @(posedge clk) begin
    v1 <= !reset && look; v2 <= !reset && v1; v3 <= !reset && v2; v4 <= !reset && v3; v5 <= !reset && v4;
    tu <= smooth ? s_cell[9:0] + {9'd0, corner[0]} : in_u[13:4] >> in_level;
    tv <= smooth ? s_cell[19:10] + {9'd0, corner[1]} : in_v[13:4] >> in_level;
    image1 <= smooth ? 2'd0 : image; level1 <= smooth ? s_cell[23:20] + s_smaller : in_level + in_smaller;
    start1 <= smooth ? s_start : in_start; squeezed1 <= smooth ? s_squeezed : in_squeezed; squeezed2 <= squeezed1; start2 <= start1[LINES_LOG-1:0];
    kind1 <= smooth ? {final_block, corner} : {final_image, in_count_log};
    kind2 <= kind1; kind3 <= kind2; kind4 <= kind3; kind5 <= kind4;
    for (i = 0; i < 8; i = i + 1) begin near2[2*i] <= tu[i+2] && inside_it[i+2]; near2[2*i+1] <= tv[i+2] && inside_it[i+2]; end
    // (the lowest bits of where a size starts are only used by the last one, which has just one block)
    first2 <= start1 + (squeezed1 ? {12'd0, first1[16:3]} : {7'd0, image1, first1}); last2 <= first1[2];
    inner1 <= {s_cell[11:10], s_cell[1:0]}; inner2 <= smooth ? inner1 : {tv[1:0], tu[1:0]}; level2 <= level1; image2 <= image1;
    line3 <= {squeezed2 ? {near2[2] | last2, near2[1:0]} : 3'd0, squeezed2, first2 + (squeezed2 ? {13'd0, near2[15:3]} : {10'd0, near2})}; place3 <= near_place ^ mix_place; inner3 <= inner2;
    line4 <= line3; place4 <= place3; inner4 <= inner3; tag4 <= tags[place3];
    line5 <= line4; place5 <= place4; inner5 <= inner4; miss5 <= tag4 != {1'b1, line4};
    if (clearing) tags[clear_at] <= 31'd0;
    else if (v3) tags[place3] <= {1'b1, line3};
    if (reset) begin
      image <= 2'd0; corner <= 2'd0; clearing <= 1'b1; clear_at <= 0;
    end else begin
      if (look && !smooth) image <= final_image ? 2'd0 : image + 2'd1;
      if (s_look) corner <= final_block ? 2'd0 : two_wide && !corner[0] ? {corner[1], 1'b1} : 2'b10;
      clear_at <= clear_at + 1'b1;
      if (&clear_at) clearing <= 1'b0;
    end
  end

  // --------------------------------------------------------------- the memory
  localparam BLOG = 7;                       // room for 32 blocks of 4 beats
  wire         ask_empty, r_empty, r_pop;
  wire [29:0]  ask_line;
  wire [127:0] r_data;
  wire         filled_block;
  reg  [5:0]   owed;                         // blocks asked for and not in the cache yet
  sync_fifo #(.DW(30), .LOG(5)) asks (
    .clk(clk), .reset(reset), .push(v5 && miss5), .pop(ask_valid && ask_ready), .din(line5),
    .head(ask_line), .empty(ask_empty), .quiet(), .nearly_full());
  assign ask_valid = !ask_empty;
  assign ask_addr  = {ask_line[25:0], ask_line[29:27], 2'd0, ask_line[26]};
  sync_fifo #(.DW(128), .LOG(BLOG)) answers (
    .clk(clk), .reset(reset), .push(rvalid), .pop(r_pop), .din(rdata),
    .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  always @(posedge clk) begin
    ev_miss <= !reset && v5 && miss5;
    hold_miss <= owed >= 6'd25;              // up to 6 more can already be on their way
    if (reset) owed <= 6'd0;
    else owed <= owed + {5'd0, v5 && miss5} - {5'd0, filled_block};
  end

  // -------------------------------------------- lookups, at the front of the queue
  wire         l_empty, l_quiet, l_pop, l_miss, t_hold, four_hold;
  wire [LINES_LOG-1:0] l_place;
  wire [3:0]   l_inner;
  wire [2:0]   l_kind;
  sync_fifo #(.DW(3+1+LINES_LOG+4), .LOG(6), .ROOM(8)) lookups (
    .clk(clk), .reset(reset), .push(v5), .pop(l_pop), .din({kind5, miss5, place5, inner5}),
    .head({l_kind, l_miss, l_place, l_inner}), .empty(l_empty), .quiet(l_quiet), .nearly_full(hold_l));
  // a row of a block in each word. Any two rows next to each other can be read at once.
`ifndef YOSYS                             // which doesn't know this for other chips
  (* ram_style = "ultra" *)              // AMD chips' largest memory blocks: the small ones run out first
`endif
  reg  [127:0] even [0:(2<<LINES_LOG)-1];
`ifndef YOSYS                             // which doesn't know this for other chips
  (* ram_style = "ultra" *)              // AMD chips' largest memory blocks
`endif
  reg  [127:0] odd [0:(2<<LINES_LOG)-1];
  reg  [1:0]   beat;
  reg          filled;
  assign r_pop        = !l_empty && l_miss && !filled && !r_empty;
  assign filled_block = r_pop && beat == 2'd3;
  assign l_pop        = !l_empty && (!l_miss || filled) && !(smooth ? four_hold : t_hold);

  reg          w1, w2, w3;
  reg  [127:0] even1, odd1;
  reg  [1:0]   x1, y1;
  wire [1:0]   x1_right = x1 + 2'd1;         // past the edge, it's the next block's first
  reg  [2:0]   lk1, lk2;
  reg  [1:0]   many3;
  reg          first;                        // of its color
  reg  [31:0]  four2 [0:3];                  // from here to the right and down
  reg  [3:0]   mine2;                        // smooth: which of them are in this block
  wire [31:0]  texel2 = four2[0];
  reg          hole3, glow3;                 // the first texture's marks
  reg  [29:0]  sum3;                         // three of 10 bits
  reg  [103:0] four3;                        // smooth: the cell, put together
  always @(posedge clk) begin
    if (r_pop && !beat[0]) even[{l_place, beat[1]}] <= r_data;
    if (r_pop && beat[0]) odd[{l_place, beat[1]}] <= r_data;
    even1 <= even[{l_place, l_inner[3] ^ l_inner[2]}]; odd1 <= odd[{l_place, l_inner[3]}]; x1 <= l_inner[1:0]; y1 <= l_inner[3:2]; lk1 <= l_kind; lk2 <= lk1; many3 <= lk2[1:0];
    for (i = 0; i < 4; i = i + 1) begin
      four2[i] <= y1[0] ^ i[1] ? odd1[{i[0] ? x1_right : x1, 5'd0} +: 32] : even1[{i[0] ? x1_right : x1, 5'd0} +: 32];
      mine2[i] <= (x1 != 2'd3 || i[0] == lk1[0]) && (y1 != 2'd3 || i[1] == lk1[1]);
    end
    if (w2 && first) begin hole3 <= !texel2[31]; glow3 <= !texel2[24]; end
    if (w2) for (i = 0; i < 3; i = i + 1)
      sum3[i*10 +: 10] <= (first ? 10'd0 : sum3[i*10 +: 10]) + {2'd0, texel2[i*8 +: 8]};
    for (i = 0; i < 4; i = i + 1) if (w2 && mine2[i]) four3[i*26 +: 26] <= {four2[i][31], four2[i][24], four2[i][23:0]};
    w1 <= !reset && l_pop; w2 <= !reset && w1; w3 <= !reset && w2 && lk2[2];
    if (reset) begin
      beat <= 2'd0; filled <= 1'b0; first <= 1'b1;
    end else begin
      if (r_pop) beat <= beat + 2'd1;
      if (filled_block) filled <= 1'b1; else if (l_pop) filled <= 1'b0;
      if (w2) first <= lk2[2];
    end
  end
  wire [23:0] average = many3[1] ? {sum3[29:22], sum3[19:12], sum3[9:2]}
                      : many3[0] ? {sum3[28:21], sum3[18:11], sum3[8:1]}
                      : {sum3[27:20], sum3[17:10], sum3[7:0]};

  wire         m_valid;
  wire [23:0]  m_texel;
  wire         m_solid, m_plain;             // the nearest texel's marks for see-through and glow
  cell_blend #(.EXTRA(2)) blend (
    .clk(clk), .reset(reset), .in_valid(s_valid), .in_miss(s_miss), .in_place(s_place), .in_fu(s_fu), .in_fv(s_fv), .in_hold(s_hold),
    .found_valid(w3 && smooth), .found(four3), .found_hold(four_hold),
    .out_valid(m_valid), .out_ready(f_pop && smooth), .out_color(m_texel), .out_extra({m_solid, m_plain}));

  // ------------------------------------------------- pixels, waiting for theirs
  wire         f_empty, f_quiet, f_pop, f_fresh, t_empty, o_empty, o_quiet, o_hold;
  wire         t_hole, t_glow, f_see, f_glows;
  wire [23:0]  f_rgb, t_texel;
  wire [PW-1:0] f_data;
  sync_fifo #(.DW(2+24+PW), .LOG(6), .ROOM(2)) pixels (
    .clk(clk), .reset(reset), .push(in_valid && in_ready), .pop(f_pop), .din({in_see_through, in_glows, in_rgb, in_data}),
    .head({f_see, f_glows, f_rgb, f_data}), .empty(f_empty), .quiet(f_quiet), .nearly_full(hold_f));
  // moves in step with pixels; on its own it fits in faster memory
  sync_fifo #(.DW(1), .LOG(6)) kinds (
    .clk(clk), .reset(reset), .push(in_valid && in_ready), .pop(f_pop), .din(wants),
    .head(f_fresh), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(26), .LOG(4), .ROOM(5)) texels (
    .clk(clk), .reset(reset), .push(w3 && !smooth), .pop(f_pop && f_fresh && !smooth), .din({glow3, hole3, average}),
    .head({t_glow, t_hole, t_texel}), .empty(t_empty), .quiet(), .nearly_full(t_hold));

  // multiply, then keep the result within 255
  reg          p1, p2, fresh1, fresh2, hole1, hole2, glow1, glow2;
  reg  [23:0]  rgb1, tex1;
  reg  [47:0]  lit2;                         // three of 16 bits
  reg  [PW-1:0] data1, data2;
  wire [29:0]  rgb2;
  genvar       g;
  generate
    for (g = 0; g < 3; g = g + 1) begin : g_lit
      assign rgb2[g*10 +: 10] = wide ? lit2[g*16+6 +: 10] : lit2[g*16+15] ? 10'd255 : {2'd0, lit2[g*16+7 +: 8]};
    end
  endgenerate
  assign f_pop = !f_empty && (smooth ? m_valid : !f_fresh || !t_empty) && !o_hold;
  wire   glow0 = f_glows && (smooth ? !m_plain : f_fresh && t_glow);
  always @(posedge clk) begin
    fresh1 <= f_fresh; data1 <= f_data;
    hole1 <= f_see && (smooth ? !m_solid : t_hole); hole2 <= hole1; glow1 <= glow0; glow2 <= glow1;
    rgb1 <= glow0 ? {3{8'd128}} : f_rgb; tex1 <= smooth ? m_texel : t_texel;
    fresh2 <= fresh1; data2 <= data1;
    for (i = 0; i < 3; i = i + 1) lit2[i*16 +: 16] <= {8'd0, rgb1[i*8 +: 8]} * {8'd0, tex1[i*8 +: 8]};
    p1 <= !reset && f_pop; p2 <= !reset && p1;
  end
  // the way out: two more can arrive after o_hold goes high
  sync_fifo #(.DW(3+30+PW), .LOG(3), .ROOM(4)) finished (
    .clk(clk), .reset(reset), .push(p2), .pop(out_valid && out_ready), .din({fresh2, glow2, hole2, rgb2, data2}),
    .head({out_fresh, out_glow, out_hole, out_rgb, out_data}), .empty(o_empty), .quiet(o_quiet), .nearly_full(o_hold));
  assign out_valid = !o_empty;
  // every lookup belongs to a pixel in the queue
  assign quiet     = f_quiet && !p1 && !p2 && o_quiet;
endmodule
