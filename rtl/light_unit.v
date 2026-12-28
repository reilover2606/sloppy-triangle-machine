// Works out how much light falls on each pixel, from a light map kept apart from the
// texture. Every pixel gets an answer, in order; without a light map it means nothing.
//
// A light map is stored like the largest version of a texture, see texture_unit. Its
// texels are far apart: each covers 2^spacing of the triangle's own. A pixel gets a
// blend of the four around it. With coarser light, blocks share the choice of the four.
//
//   pixel -> cell_pick -> cell_blend -> light
//               |             ^
//               a lookup for each block its four texels are in, through a small cache
//
// It also does shine: a picture of what's around, which shiny things reflect. That is stored the same way, but
// every pixel has a place on it of its own, instead of one that comes from the texture's. The
// "spacing" is then how many times smaller than 1024x1024 the picture is.
//
// And it does bumps: a picture of which way a surface leans, for each of its texture's texels. It has
// the texture's size, smaller versions and places. Red is how far a texel leans to the right and green how far up, with 128
// for not at all, and blue is the light it gets if it doesn't matter which way, normally 128. In place of places on a
// picture, the corners have how much lighter it gets there by leaning right and up, from 0 to 1023: 512 is no lighter, and
// 128 more is twice as light for a texel that leans all the way. So
//
//   light = blue + ((red - 128) * (right - 512) + (green - 128) * (up - 512)) / 128, the same for all three colors
//
// Bumps can be squeezed as textures are, if bit 0 of the address is 1.
//
// The cache looks ahead as texture_unit's does: something new is put in place only when
// the lookup that asked for it gets to the front.
module light_unit #(parameter LINES_LOG = 8) (        // blocks in the cache: 256 is 16 KB
  input              clk, reset,
  input              in_valid,
  output             in_ready,       // doesn't depend on in_valid
  input      [67:0]  in_light,       // see below. All of it 0 when there is no light map
  input              in_fresh,       // first of its block
  input      [3:0]   in_block,
  input      [15:0]  in_u, in_v,     // texels, 4 fraction bits
  input      [3:0]   in_level,       // the texture's version that's used here, and how many times
  input      [3:0]   in_smaller,     // smaller than 1024x1024 its largest is. For bumps
  input      [35:0]  in_shine,       // {down, across} the picture, 10 bits each and 8 fraction bits
  output             out_valid,
  input              out_ready,
  output     [23:0]  out_light,
  output reg         ev_miss,
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,       // see texture_store
  input              rvalid,
  input      [127:0] rdata
);
  // the light map's address, whether it's shine (bit 4) or bumps (bits 4 and 3), spacing (the low bits), and where u and v are 0
  wire         bump = in_light[4] && in_light[3], shine = in_light[4] && !in_light[3];
  wire [25:0]  c_start;
  reg  [25:0]  start1;
  reg          squeezed1;
  wire         p_valid, p_miss, p_hold, c_empty, hold_l, hold_q;
  wire [3:0]   p_place, c_level, c_smaller;
  wire         c_bump, c_squeezed, p_ready, k_hold;
  assign       in_ready = p_ready && !k_hold;
  reg  [3:0]   level1;                       // counted from 1024x1024
  wire [8:0]   p_fu, p_fv;
  wire [19:0]  c_cell;
  reg          hold_miss, clearing;
  reg  [1:0]   corner;
  wire         look = !c_empty && !hold_l && !hold_miss && !clearing;
  cell_pick #(.TW(32)) pick (
    .clk(clk), .reset(reset),
    .in_on(in_light[31:0] != 0), .in_tag({bump && in_light[0], in_light[31:6], bump, bump ? in_smaller : 4'd0}),
    .in_off_u(bump ? -21'd128 : shine ? 21'd0 : {3'd0, in_light[49:32]}), .in_off_v(bump ? -21'd128 : shine ? 21'd0 : {3'd0, in_light[67:50]}),
    .in_valid(in_valid && !k_hold), .in_ready(p_ready), .in_fresh(in_fresh), .in_block(in_block), .in_level(bump ? in_level : in_light[3:0]), .in_u(shine ? {2'd0, in_shine[17:0]} : {in_u, 4'd0}), .in_v(shine ? {2'd0, in_shine[35:18]} : {in_v, 4'd0}),
    .out_valid(p_valid), .out_miss(p_miss), .out_place(p_place), .out_fu(p_fu), .out_fv(p_fv), .out_hold(p_hold),
    .want_empty(c_empty), .want({c_level, c_cell}), .want_tag({c_squeezed, c_start, c_bump, c_smaller}), .want_pop(look && final_block));

  // -------------------------- a lookup for each block that a new cell is in: 1, 2 or 4 of them
  wire         two_wide = c_cell[1:0] == 2'd3, two_high = c_cell[11:10] == 2'd3;
  wire         final_block = (corner[0] || !two_wide) && (corner[1] || !two_high);
  reg  [2:0]   kind1, kind2, kind3, kind4;   // {the cell's last block, corner}
  reg  [3:0]   inner1;                       // where the cell's first texel is in its block
  reg          a1, a2, a3, a4;
  reg  [9:0]   x1, y1;
  reg  [16:0]  near1;                        // the block, counted from the start of the largest version
  wire [9:0]   inside_it = 10'h3ff >> level1;
  reg  [29:0]  line2, line3, line4;          // {which eighth, whether it's squeezed, address}
  reg  [LINES_LOG-1:0] spot2, spot3, spot4;
  reg  [3:0]   inner2, inner3, inner4;
  reg  [30:0]  tags [0:(1<<LINES_LOG)-1];    // {valid, block}
  reg  [30:0]  tag3;
  reg          miss4;
  reg  [LINES_LOG-1:0] clear_at;
  integer i;
  // Smaller versions come after the larger ones. A block's number in its own never reaches the bits of where that starts.
  always @* begin
    case (level1)
      4'd0: near1 = 17'd0;     4'd1: near1 = 17'd65536; 4'd2: near1 = 17'd81920;
      4'd3: near1 = 17'd86016; 4'd4: near1 = 17'd87040; 4'd5: near1 = 17'd87296;
      4'd6: near1 = 17'd87360; 4'd7: near1 = 17'd87376; default: near1 = 17'd87380;
    endcase
    for (i = 0; i < 8; i = i + 1) begin
      if (x1[i+2] && inside_it[i+2]) near1[2*i] = 1'b1;
      if (y1[i+2] && inside_it[i+2]) near1[2*i+1] = 1'b1;
    end
  end
  always @(posedge clk) begin
    a1 <= !reset && look; a2 <= !reset && a1; a3 <= !reset && a2; a4 <= !reset && a3;
    x1 <= c_cell[9:0] + {9'd0, corner[0]}; y1 <= c_cell[19:10] + {9'd0, corner[1]};
    start1 <= c_start; squeezed1 <= c_squeezed; level1 <= c_bump ? c_level + c_smaller : 4'd0;
    line2 <= {squeezed1 ? near1[2:0] : 3'd0, squeezed1, start1 + (squeezed1 ? {12'd0, near1[16:3]} : {9'd0, near1})}; spot2 <= near1[LINES_LOG-1:0] ^ start1[LINES_LOG-1:0] ^ {{(LINES_LOG-8){1'b0}}, level1, 4'd0}; inner2 <= inner1;
    inner1 <= {c_cell[11:10], c_cell[1:0]}; kind1 <= {final_block, corner}; kind2 <= kind1; kind3 <= kind2; kind4 <= kind3;
    line3 <= line2; spot3 <= spot2; inner3 <= inner2; tag3 <= tags[spot2];
    line4 <= line3; spot4 <= spot3; inner4 <= inner3; miss4 <= tag3 != {1'b1, line3};
    if (clearing) tags[clear_at] <= 31'd0;
    else if (a2) tags[spot2] <= {1'b1, line2};
    if (reset) begin corner <= 2'd0; clearing <= 1'b1; clear_at <= 0; end
    else begin
      if (look) corner <= final_block ? 2'd0 : two_wide && !corner[0] ? {corner[1], 1'b1} : 2'b10;
      clear_at <= clear_at + 1'b1;
      if (&clear_at) clearing <= 1'b0;
    end
  end

  // --------------------------------------------------------------- the memory
  wire         ask_empty, r_empty, r_pop, block_in;
  wire [29:0]  ask_line;
  wire [127:0] r_data;
  reg  [5:0]   owed;                         // blocks asked for and not in the cache yet
  sync_fifo #(.DW(30), .LOG(5)) asks (
    .clk(clk), .reset(reset), .push(a4 && miss4), .pop(ask_valid && ask_ready), .din(line4),
    .head(ask_line), .empty(ask_empty), .quiet(), .nearly_full());
  assign ask_valid = !ask_empty;
  assign ask_addr  = {ask_line[25:0], ask_line[29:27], 2'd0, ask_line[26]};
  sync_fifo #(.DW(128), .LOG(7)) answers (    // room for 32 blocks
    .clk(clk), .reset(reset), .push(rvalid), .pop(r_pop), .din(rdata),
    .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  always @(posedge clk) begin
    ev_miss <= !reset && a4 && miss4;
    hold_miss <= owed >= 6'd25;              // up to 5 more can already be on their way
    if (reset) owed <= 6'd0;
    else owed <= owed + {5'd0, a4 && miss4} - {5'd0, block_in};
  end

  wire         l_empty, l_pop, l_miss;
  wire [LINES_LOG-1:0] l_spot;
  wire [3:0]   l_inner;
  wire [2:0]   l_kind;
  sync_fifo #(.DW(3+1+LINES_LOG+4), .LOG(6), .ROOM(6)) lookups (
    .clk(clk), .reset(reset), .push(a4), .pop(l_pop), .din({kind4, miss4, spot4, inner4}),
    .head({l_kind, l_miss, l_spot, l_inner}), .empty(l_empty), .quiet(), .nearly_full(hold_l));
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
  assign r_pop    = !l_empty && l_miss && !filled && !r_empty;
  assign block_in = r_pop && beat == 2'd3;
  assign l_pop    = !l_empty && (!l_miss || filled) && !hold_q;
  // the four texels, put together
  reg          w1, w2, w3;
  reg  [127:0] even1, odd1;
  reg  [1:0]   col1, row1;
  wire [1:0]   col1_right = col1 + 2'd1;     // past the edge, it's the next block's first
  reg  [2:0]   lk1;
  reg          final2;
  reg  [23:0]  four2 [0:3];                  // from here to the right and down
  reg  [3:0]   mine2;                        // which of them are in this block
  reg  [95:0]  four3;
  always @(posedge clk) begin
    if (r_pop && !beat[0]) even[{l_spot, beat[1]}] <= r_data;
    if (r_pop && beat[0]) odd[{l_spot, beat[1]}] <= r_data;
    even1 <= even[{l_spot, l_inner[3] ^ l_inner[2]}]; odd1 <= odd[{l_spot, l_inner[3]}];
    col1 <= l_inner[1:0]; row1 <= l_inner[3:2]; lk1 <= l_kind; final2 <= lk1[2];
    for (i = 0; i < 4; i = i + 1) begin
      four2[i] <= row1[0] ^ i[1] ? odd1[{i[0] ? col1_right : col1, 5'd0} +: 24] : even1[{i[0] ? col1_right : col1, 5'd0} +: 24];
      mine2[i] <= (col1 != 2'd3 || i[0] == lk1[0]) && (row1 != 2'd3 || i[1] == lk1[1]);
      if (w2 && mine2[i]) four3[i*24 +: 24] <= four2[i];
    end
    w1 <= !reset && l_pop; w2 <= !reset && w1; w3 <= !reset && w2 && final2;
    if (reset) begin beat <= 2'd0; filled <= 1'b0; end
    else begin
      if (r_pop) beat <= beat + 2'd1;
      if (block_in) filled <= 1'b1; else if (l_pop) filled <= 1'b0;
    end
  end

  wire         unused_extra, b_valid, b_pop, o_hold, o_empty;
  wire [23:0]  b_light;
  cell_blend blend (
    .clk(clk), .reset(reset), .in_valid(p_valid), .in_miss(p_miss), .in_place(p_place), .in_fu(p_fu), .in_fv(p_fv), .in_hold(p_hold),
    .found_valid(w3), .found(four3), .found_hold(hold_q),
    .out_valid(b_valid), .out_ready(b_pop), .out_color(b_light), .out_extra(unused_extra));

  // ------------------------------------------------------------------ bumps
  // which pixels have them, and how light leaning makes those, waiting for the texel
  wire         k_bump;
  wire [9:0]   k_right, k_up;
  sync_fifo #(.DW(21), .LOG(7), .ROOM(2)) kinds (
    .clk(clk), .reset(reset), .push(in_valid && in_ready), .pop(b_pop), .din({bump, in_shine[35:26], in_shine[17:8]}),
    .head({k_bump, k_up, k_right}), .empty(), .quiet(), .nearly_full(k_hold));
  assign       b_pop = b_valid && !o_hold;
  reg  [4:1]   go;
  reg          bump1, bump2, bump3, bump4;
  reg  [23:0]  light1, light2, light3, light4;
  reg  signed [7:0]  red1, green1;
  reg  signed [9:0]  right1, up1;
  reg  signed [17:0] right2, up2, right3, up3;
  reg  signed [18:0] lean4;
  wire signed [12:0] sum4 = $signed({5'd0, light4[7:0]}) + $signed({lean4[18], lean4[18:7]});
  wire [7:0]   lit4 = sum4[12] ? 8'd0 : sum4[11:8] != 0 ? 8'd255 : sum4[7:0];
  always @(posedge clk) begin
    go <= reset ? 4'd0 : {go[3:1], b_pop};
    // taking away half the range turns over the highest bit
    red1 <= {!b_light[23], b_light[22:16]}; green1 <= {!b_light[15], b_light[14:8]};
    right1 <= {!k_right[9], k_right[8:0]}; up1 <= {!k_up[9], k_up[8:0]};
    right2 <= red1 * right1; up2 <= green1 * up1; right3 <= right2; up3 <= up2;
    lean4 <= {right3[17], right3} + {up3[17], up3};
    bump1 <= k_bump; bump2 <= bump1; bump3 <= bump2; bump4 <= bump3;
    light1 <= b_light; light2 <= light1; light3 <= light2; light4 <= light3;
  end
  sync_fifo #(.DW(24), .LOG(4), .ROOM(6)) finished (
    .clk(clk), .reset(reset), .push(go[4]), .pop(out_valid && out_ready), .din(bump4 ? {3{lit4}} : light4),
    .head(out_light), .empty(o_empty), .quiet(), .nearly_full(o_hold));
  assign out_valid = !o_empty;
endmodule
