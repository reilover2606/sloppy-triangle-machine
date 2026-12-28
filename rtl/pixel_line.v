// One of two pixel lines. Blocks of 8x8 pixels come in, and it does a square of 2x2 pixels every clock:
//
//   hidden altogether? -> block_book -> squares -> where is its first pixel in the triangle -> depth, light -> the others' depths  --.
//                                          ^                                                                                         |
//                                          |                |`-> place on the texture -> the others' -> cell_reader -> square_colors -> a queue -> square_writer
//                                          |                 `-> place on the light map -> another cell_reader -> light_blend -'  |
//                                          `------------------------ pixels that need a color of their own <----------------'
//
// The first pixel speaks for the square: it's the only one that needs to know exactly where it is in the triangle, and so the only one that takes
// a division. The others' depths and places on the texture are a step to the side or down from its own. They take its color, unless their texel is too
// different. Then the corrector sends them back to the start, where each is a square with only one pixel.
module pixel_line #(parameter EW = 36, parameter DW = 21, parameter SL = 5, parameter LW = 10, parameter L = 49, parameter BITS = 12, parameter TL = 4) (
  input               clk, reset,
  input               single,          // each pixel by itself
  input               blend,           // textures are blended
  input      [7:0]    colors,          // the corrector's budget, see square_colors
  // blocks. Of the ones in a row, and in a column, this line has every second one
  input               tile_valid,
  output              tile_ready,
  input      [63:0]   tile_mask,
  input      [2:0]    tile_x, tile_y,
  input      [3*EW-1:0] tile_e,        // of the first pixel
  input      [SL-1:0] tile_slot,
  output reg [1:0]    gone,            // done with a block: hidden, or all its pixels have their colors
  output reg [2*SL-1:0] gone_slot,
  // the numbers of the triangle in each slot
  input               tri_we,
  input      [SL-1:0] tri_slot,
  input      [3*DW-1:0] dex, dey,
  input      [EW-1:0] area,
  input      [40:0]   recip,
  input      [41:0]   slopes,          // of its depth, {down, right}, in 1/16
  input      [31:0]   ends,            // {nearest, farthest} corner
  input      [47:0]   z,
  input      [71:0]   rgb,
  input      [LW-1:0] look,            // {it only adds light, it's a shadow, how much it hides, or 0 for solid}
  input      [35:0]   tex,             // {glows, fine, has holes, correct for distance, which texture}
  input      [191:0]  uv,              // {v, u} of {c, b, a}, times depth if it's correct for distance
  input      [99:0]   uv_slopes,       // see texel_steps
  input      [41:0]   uvz_slopes,
  input      [91:0]   light,           // {v, u: where the corners are, or where u and v are 0; which light map, shine or veil: see chip/sloppy.h, or 0}
  input      [19:0]   size,            // which version of the texture: {up, the same everywhere, or what goes on top of depth's part}. See triangle_setup
  // the pictures
  input               fresh,           // the next one starts
  input               front,
  input               out_wipe,
  input      [8:0]    out_waddr, out_raddr,
  output     [63:0]   out_depths,
  output     [95:0]   out_rgb,
  output     [8*L-1:0] out_layers,
  output              idle,
  // blocks of texels, see cell_reader: {light, textures}
  output     [1:0]    ask_valid,
  input      [1:0]    ask_ready,
  output     [63:0]   ask_addr,
  input      [1:0]    rvalid,
  input      [511:0]  rdata,
  output              ev_visit, ev_merge, ev_wait, ev_back, ev_clash,
  output     [1:0]    ev_miss,         // {light, textures}
  output reg          ev_skip
);
  integer i;
  genvar  k;
  // ------------------------------------------------ is all of the block hidden?
  wire            b_empty, b_full, b_quiet, g_ready;
  wire [63:0]     b_mask;
  wire [2:0]      b_x, b_y;
  wire [3*EW-1:0] b_e;
  wire [SL-1:0]   b_slot;
  reg             g_valid;
  reg  [63:0]     g_mask;
  reg  [2:0]      g_x, g_y;
  reg  [3*EW-1:0] g_e;
  reg  [SL-1:0]   g_slot;
  reg  [BITS-1:0] g_far;
  reg  [15:0]     g_high;
  wire [BITS-1:0] far;
  wire            g_hidden = g_high <= {g_far, {(16-BITS){1'b0}}};
  wire            g_next = !g_valid || g_hidden || g_ready;
  assign          tile_ready = !b_full;
  sync_fifo #(.DW(SL+64+6+3*EW), .LOG(3), .ROOM(1)) blocks (
    .clk(clk), .reset(reset), .push(tile_valid && tile_ready), .pop(!b_empty && g_next), .din({tile_slot, tile_mask, tile_x, tile_y, tile_e}),
    .head({b_slot, b_mask, b_x, b_y, b_e}), .empty(b_empty), .quiet(b_quiet), .nearly_full(b_full));
  wire            far_we;
  wire [8:0]      far_addr;
  wire [BITS-1:0] far_d;
  far_blocks #(.BITS(BITS)) judge (.clk(clk), .reset(reset), .fresh(fresh), .we(far_we), .waddr(far_addr), .far(far_d), .raddr({b_y, b_x[2:1]}), .rdata(far));
  // the block's own numbers are read along with it
  reg  [15:0]     high_of [0:(1<<SL)-1];
  always @(posedge clk) begin
    if (tri_we) high_of[tri_slot] <= ends[31:16];
    if (g_next) begin
      g_mask <= b_mask; g_x <= b_x; g_y <= b_y; g_e <= b_e; g_slot <= b_slot; g_far <= far; g_high <= high_of[b_slot];
    end
    if (reset) g_valid <= 1'b0; else if (g_next) g_valid <= !b_empty;
    ev_skip <= g_valid && g_hidden;
  end

  // ------------------------------------------------ does it have to wait for one before it?
  localparam W = SL + 6 + 3*EW;
  reg  [(1<<SL)-1:0] has_texture;
  always @(posedge clk) if (tri_we) has_texture[tri_slot] <= tex[31:0] != 32'd0;
  wire            k_valid, k_ready, k_gone, k_idle;
  wire [63:0]     k_mask;
  wire [W-1:0]    k_with, again_with;
  wire [TL-1:0]   k_ticket, again;
  wire [SL-1:0]   k_slot;
  wire            f_valid, f_last, done, again_end;
  wire [1:0]      done_back;
  wire [TL-1:0]   f_ticket, done_ticket;
  reg             q_valid;
  reg  [TL-1:0]   q_ticket;
  block_book #(.SL(SL), .EW(EW), .TL(TL)) book (
    .clk(clk), .reset(reset), .in_valid(g_valid && !g_hidden), .in_ready(g_ready), .in_mask(g_mask), .in_slot(g_slot), .in_x(g_x), .in_y(g_y), .in_e(g_e),
    .in_may(has_texture[g_slot] && !single), .out_valid(k_valid), .out_ready(k_ready), .out_mask(k_mask), .out_with(k_with), .out_ticket(k_ticket),
    .sent(f_valid), .sent_last(f_last), .sent_ticket(f_ticket), .done(done), .done_back(done_back), .done_ticket(done_ticket), .done_again(again_end), .resent(q_valid), .resent_ticket(q_ticket),
    .again(again), .again_with(again_with), .gone(k_gone), .gone_slot(k_slot), .idle(k_idle), .ev_wait(ev_clash));

  // ------------------------------------------------ 0: a square, or a pixel that was sent back. Those go first
  localparam LAST = 48;
  reg  [LAST:1]   v;
  wire            hold, f_idle;
  wire [3:0]      f_square, f_mask;
  wire [1:0]      f_first;
  wire [W-1:0]    f_with;
  reg             r_valid;                  // a square with pixels to visit again
  square_picker #(.W(TL+W)) picker (
    .clk(clk), .reset(reset), .single(single), .in_valid(k_valid), .in_ready(k_ready), .in_mask(k_mask), .in_with({k_ticket, k_with}), .hold(hold || r_valid),
    .out_valid(f_valid), .out_square(f_square), .out_mask(f_mask), .out_first(f_first), .out_last(f_last), .out_with({f_ticket, f_with}), .idle(f_idle));
  wire            back_valid, r_empty;
  wire [TL+7:0]   back_what;                // {ticket, square, pixels}
  wire [3:0]      r_square_in, r_mask_in;
  reg  [3:0]      r_square, r_mask;
  reg  [W-1:0]    r_with;
  reg  [TL-1:0]   r_ticket;
  wire [3:0]      r_more = r_mask & (r_mask - 4'd1);
  wire            r_free = !r_valid || (!hold && r_more == 4'd0);
  // there is room for every square that can be on its way
  sync_fifo #(.DW(TL+8), .LOG(8), .STYLE("distributed")) backs (      // a memory block's answer comes too late in the clock to look something up with it
    .clk(clk), .reset(reset), .push(back_valid), .pop(!r_empty && r_free), .din(back_what), .head({again, r_square_in, r_mask_in}), .empty(r_empty), .quiet(), .nearly_full());
  reg  [3:0]      q_square, q_mask;
  reg  [1:0]      q_first;
  reg  [W-1:0]    q_with;
  always @(posedge clk) begin
    if (r_free) begin r_square <= r_square_in; r_mask <= r_mask_in; r_with <= again_with; r_ticket <= again; end
    else if (!hold) r_mask <= r_more;
    r_valid <= !reset && (r_free ? !r_empty : 1'b1);
    q_valid <= !reset && r_valid && !hold; q_square <= r_square; q_mask <= r_mask & ~r_more; q_with <= r_with; q_ticket <= r_ticket;
    q_first <= r_mask[0] ? 2'd0 : r_mask[1] ? 2'd1 : r_mask[2] ? 2'd2 : 2'd3;
  end
  wire            p_valid = f_valid || q_valid;
  wire [3:0]      p_square = q_valid ? q_square : f_square, p_mask = q_valid ? q_mask : f_mask;
  wire [1:0]      p_first = q_valid ? q_first : f_first;
  wire [TL-1:0]   p_ticket = q_valid ? q_ticket : f_ticket;
  wire [2:0]      p_x, p_y;
  wire [3*EW-1:0] p_e;
  wire [SL-1:0]   p_slot;
  assign          {p_slot, p_x, p_y, p_e} = q_valid ? q_with : f_with;
  assign          ev_visit = p_valid;
  assign          ev_back = q_valid;
  wire [2:0]      p_col = {p_square[1:0], p_first[0]}, p_row = {p_square[3:2], p_first[1]};

  // Which triangle the square in each stage belongs to, and that triangle's numbers. The number after a name is the stage that uses it.
  // The slot is known a clock too late for the first stage, so p_e waits for it
  reg  [SL-1:0]   who [1:LAST];
  reg  [3*EW-1:0] e1;
  reg  [2:0]      col1, row1;
  always @(posedge clk) begin
    v <= reset ? {LAST{1'b0}} : {v[LAST-1:1], p_valid};
    who[1] <= p_slot;
    for (i = 2; i <= LAST; i = i + 1) who[i] <= who[i-1];
    e1 <= p_e; col1 <= p_col; row1 <= p_row;
  end
  wire [6*DW-1:0] step1;
  wire [EW-1:0]   area4;
  wire [40:0]     recip5;
  wire [119:0]    blend14;
  wire [73:0]     beside17;
  wire [LW-1:0]   look17;
  wire [3:0]      kind17;                   // {glows, fine, has holes, has a texture}
  tri_field #(.SL(SL), .DW(6*DW)) f_step  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({dey, dex}),     .raddr(p_slot),  .now(), .q(step1));
  tri_field #(.SL(SL), .DW(EW))   f_area  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(area),           .raddr(who[3]),  .now(), .q(area4));
  tri_field #(.SL(SL), .DW(41))   f_recip (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(recip),          .raddr(who[4]),  .now(), .q(recip5));
  tri_field #(.SL(SL), .DW(120))  f_blend (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({rgb, z}),       .raddr(who[13]), .now(), .q(blend14));
  tri_field #(.SL(SL), .DW(74))   f_side  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({ends, slopes}), .raddr(who[16]), .now(), .q(beside17));
  tri_field #(.SL(SL), .DW(4))    f_kind  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({tex[35:33], tex[31:0] != 32'd0}), .raddr(who[16]), .now(), .q(kind17));
  tri_field #(.SL(SL), .DW(LW))   f_look  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(look),           .raddr(who[16]), .now(), .q(look17));

  // 2 to 4: edge values, by adding up the wanted powers of two
  wire [3*EW-1:0] edge4;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      wire signed [EW-1:0] dx = {{(EW-DW){step1[k*DW+DW-1]}}, step1[k*DW +: DW]};
      wire signed [EW-1:0] dy = {{(EW-DW){step1[3*DW+k*DW+DW-1]}}, step1[3*DW+k*DW +: DW]};
      reg signed [EW-1:0] a2, b2, c2, d2, ab3, cd3, e;
      always @(posedge clk) begin
        a2 <= e1[k*EW +: EW] + (col1[0] ? dx : {EW{1'b0}});
        b2 <= (col1[1] ? dx <<< 1 : {EW{1'b0}}) + (col1[2] ? dx <<< 2 : {EW{1'b0}});
        c2 <= (row1[0] ? dy : {EW{1'b0}}) + (row1[1] ? dy <<< 1 : {EW{1'b0}});
        d2 <= row1[2] ? dy <<< 2 : {EW{1'b0}};
        ab3 <= a2 + b2; cd3 <= c2 + d2;
        e   <= ab3 + cd3;
      end
      assign edge4[k*EW +: EW] = e;
    end
  endgenerate

  // 5 to 10: two of the corners' shares. 11 to 13: the third, so they add up to 1
  wire [16:0] wa10, wb10;
  edge_share #(.EW(EW)) share_a (.clk(clk), .e(edge4[1*EW +: EW]), .whole(area4), .recip(recip5), .share(wa10));
  edge_share #(.EW(EW)) share_b (.clk(clk), .e(edge4[2*EW +: EW]), .whole(area4), .recip(recip5), .share(wb10));
  reg [16:0] wa11, wb11, left11, wa12, wb12, left12, wa13, wb13, wc13;
  always @(posedge clk) begin
    wa11 <= wa10; wb11 <= wb10; left11 <= 17'd65536 - wa10;
    wa12 <= wa11; wb12 <= wb11 > left11 ? left11 : wb11; left12 <= left11;
    wa13 <= wa12; wb13 <= wb12; wc13 <= left12 - wb12;
  end

  // 14 to 17: depth and color
  wire [15:0] z17, z_rest17;
  wire [23:0] rgb17;
  mix3 #(.N(16)) mix_z (.clk(clk), .a(blend14[15:0]), .b(blend14[31:16]), .c(blend14[47:32]), .wa(wa13), .wb(wb13), .wc(wc13), .value({z17, z_rest17}));
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_mix
      wire [15:0] fraction;
      mix3 #(.N(8)) mix_c (.clk(clk), .a(blend14[48+k*8 +: 8]), .b(blend14[72+k*8 +: 8]), .c(blend14[96+k*8 +: 8]),
        .wa(wa13), .wb(wb13), .wc(wc13), .value({rgb17[k*8 +: 8], fraction}));
    end
  endgenerate

  // 18 to 20: the others' depths, held between those of the corners
  wire [14:0] about17;                      // {first, mask, place}
  delay #(.DW(15), .N(17)) go_along (.clk(clk), .d({p_first, p_mask, p_y, p_x[2:1], p_square}), .q(about17));
  wire signed [24:0] right = {{4{beside17[20]}}, beside17[20:0]}, down = {{4{beside17[41]}}, beside17[41:21]};
  reg  signed [24:0] corner18, right18, down18, z19 [0:3];
  reg  [31:0] ends18, ends19;
  reg  [63:0] z20;
  always @(posedge clk) begin
    corner18 <= $signed({5'd0, z17, 4'd8}) - (about17[13] ? right : 25'sd0) - (about17[14] ? down : 25'sd0);
    right18 <= right; down18 <= down; ends18 <= beside17[73:42]; ends19 <= ends18;
    z19[0] <= corner18; z19[1] <= corner18 + right18; z19[2] <= corner18 + down18; z19[3] <= corner18 + right18 + down18;
    for (i = 0; i < 4; i = i + 1)
      z20[16*i +: 16] <= z19[i][24] || z19[i][23:4] < {4'd0, ends19[15:0]} ? ends19[15:0] : z19[i][23:4] > {4'd0, ends19[31:16]} ? ends19[31:16] : z19[i][19:4];
    gone <= reset ? 2'd0 : {k_gone, g_valid && g_hidden}; gone_slot <= {k_slot, g_slot};
  end
  // that waits here for the texture. {it was sent back, ticket, kind, look, color, mask, place} and depths
  localparam SW = 1 + TL + 4 + LW + 24 + 13;
  wire [SW-1:0]   some20, t_some;
  wire [63:0]     t_z;
  wire            take;
  wire [TL:0]     ticket17;                 // {it was sent back, ticket}
  delay #(.DW(TL+1), .N(17)) go_ticket (.clk(clk), .d({q_valid, p_ticket}), .q(ticket17));
  delay #(.DW(SW), .N(3)) go_on (.clk(clk), .d({ticket17, kind17, look17, rgb17, about17[12:0]}), .q(some20));
  sync_fifo #(.DW(SW+64), .LOG(7), .ROOM(26)) waiting (
    .clk(clk), .reset(reset), .push(v[20]), .pop(take), .din({some20, z20}), .head({t_some, t_z}), .empty(), .quiet(), .nearly_full(hold));

  // ------------------------------------------------ 14 to 34: where the first pixel is on the texture
  wire [191:0] uv14;
  wire [31:0]  ul17, uh17, vl17, vh17;
  tri_field #(.SL(SL), .DW(192)) f_uv (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(uv), .raddr(who[13]), .now(), .q(uv14));
  mix3 #(.N(16)) mix_ul (.clk(clk), .a(uv14[15:0]),    .b(uv14[47:32]),   .c(uv14[79:64]),   .wa(wa13), .wb(wb13), .wc(wc13), .value(ul17));
  mix3 #(.N(16)) mix_uh (.clk(clk), .a(uv14[31:16]),   .b(uv14[63:48]),   .c(uv14[95:80]),   .wa(wa13), .wb(wb13), .wc(wc13), .value(uh17));
  mix3 #(.N(16)) mix_vl (.clk(clk), .a(uv14[111:96]),  .b(uv14[143:128]), .c(uv14[175:160]), .wa(wa13), .wb(wb13), .wc(wc13), .value(vl17));
  mix3 #(.N(16)) mix_vh (.clk(clk), .a(uv14[127:112]), .b(uv14[159:144]), .c(uv14[191:176]), .wa(wa13), .wb(wb13), .wc(wc13), .value(vh17));
  reg  [47:0]  u18, v18;
  reg  [31:0]  d18;
  wire [15:0]  ud34, vd34, up34, vp34;
  always @(posedge clk) begin u18 <= {uh17, 16'd0} + {16'd0, ul17}; v18 <= {vh17, 16'd0} + {16'd0, vl17}; d18 <= {z17, z_rest17}; end
  perspective_divide divide (.clk(clk), .reset(reset), .in_valid(v[18]), .in_u(u18), .in_v(v18), .in_d(d18), .out_valid(), .out_u(ud34), .out_v(vd34));
  delay #(.DW(32), .N(16)) hold_plain (.clk(clk), .d({v18[31:16], u18[31:16]}), .q({vp34, up34}));

  // 18 to 24: which version of the texture. Its texels should be about as large as pixels, there
  wire [20:0]  size21;                      // {correct for distance, up, level, lod}
  wire [3:0]   smaller23;
  wire [8:0]   log20;
  reg  signed [11:0] three21, lod22;
  reg          far22;
  reg  [3:0]   level22, level23, shrink24, size24;
  wire [5:0]   wanted = lod22 < 0 ? 6'd0 : lod22[9:4];
  wire [3:0]   smallest = 4'd8 - smaller23, shrink = level23 > smallest ? smallest : level23;
  wire [3:0]   shrink43, size43, size48;
  tri_field #(.SL(SL), .DW(21)) f_size (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({tex[32], size}), .raddr(who[20]), .now(), .q(size21));
  tri_field #(.SL(SL), .DW(4))  f_smaller (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(tex[3:0]), .raddr(who[22]), .now(), .q(smaller23));
  log_steps #(.N(32)) logarithm (.clk(clk), .value(d18), .log(log20));
  always @(posedge clk) begin
    three21 <= {2'd0, log20, 1'b0} + {3'd0, log20};
    lod22 <= $signed(size21[11:0]) + 12'sd384 - three21; level22 <= size21[15:12]; far22 <= size21[20];
    level23 <= !far22 ? level22 : wanted > 6'd8 ? 4'd8 : wanted[3:0];
    shrink24 <= shrink; size24 <= shrink + smaller23;
  end
  delay #(.DW(8), .N(19)) hold_size (.clk(clk), .d({shrink24, size24}), .q({shrink43, size43}));
  delay #(.DW(4), .N(5)) hold_size_48 (.clk(clk), .d(size43), .q(size48));

  // 18 to 41: how it changes for a pixel to the right and for one down
  wire [5:0]   top19;
  wire [14:0]  rest20;
  wire [15:0]  one36;
  reg  [15:0]  one37;
  wire [4:0]   up19;                        // {correct for distance, up}
  reg  [4:0]   by20;
  wire [4:0]   by39;
  wire         far34;
  wire [41:0]  z_slopes34;
  wire [99:0]  slopes36;
  wire [71:0]  steps41;
  wire [15:0]  u34 = far34 ? ud34 : up34, v34 = far34 ? vd34 : vp34;
  leading_one #(.N(32), .F(15)) norm (.clk(clk), .value(d18), .top(top19), .rest(rest20));
  recip16 one_over (.clk(clk), .d({1'b1, rest20}), .q(one36));
  wire [5:0]   by19 = top19 + {2'd0, up19[3:0]} - 6'd12;           // 4 to 19
  always @(posedge clk) begin one37 <= one36; by20 <= up19[4] ? by19[4:0] : 5'd0; end
  delay #(.DW(5), .N(19)) hold_by (.clk(clk), .d(by20), .q(by39));
  tri_field #(.SL(SL), .DW(5))   f_up  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({tex[32], size[19:16]}),  .raddr(who[18]), .now(), .q(up19));
  tri_field #(.SL(SL), .DW(43))  f_uvz (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({tex[32], uvz_slopes}),   .raddr(who[33]), .now(), .q({far34, z_slopes34}));
  tri_field #(.SL(SL), .DW(100)) f_uvs (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(uv_slopes),               .raddr(who[35]), .now(), .q(slopes36));
  texel_steps change (.clk(clk), .far(far34), .u(u34), .v(v34), .z_slopes(z_slopes34), .slopes(slopes36), .one(one37), .by(by39), .steps(steps41));

  // 42 to 44: where each of the four is on the texture, in the size that's read. 45: from the middle of a texel, if they're blended.
  // 46: how far that is from the first one's texel. 47: how far between two, and four can be read, so which ones? 48: how far outside of those it is
  wire [13:0]  u41, v41;                    // it repeats after 1024 texels
  wire [5:0]   about41;                     // {first, mask}
  wire [1:0]   first45;
  wire [3:0]   mask46;
  delay #(.DW(28), .N(7)) hold_uv (.clk(clk), .d({v34[13:0], u34[13:0]}), .q({v41, u41}));
  delay #(.DW(6), .N(24)) hold_about (.clk(clk), .d(about17[14:9]), .q(about41));
  delay #(.DW(2), .N(4)) hold_first (.clk(clk), .d(about41[5:4]), .q(first45));
  delay #(.DW(4), .N(5)) hold_mask (.clk(clk), .d(about41[3:0]), .q(mask46));
  wire [3:0]   others46 = mask46 & (mask46 - 4'd1);
  reg  [3:0]   size44, shrink44;
  reg  [9:0]   side45, whole45, whole46;     // texels in this size of the texture; and in one of 1024, blended, which is what goes by the slopes
  always @(posedge clk) begin
    size44 <= size43; shrink44 <= shrink43; side45 <= 10'h3ff >> size44; whole45 <= 10'h3ff >> (blend ? shrink44 : size44); whole46 <= whole45;
  end
  wire [19:0]  base48;                      // {y, x}
  wire [3:0]   cell48;                      // {below, beside}, see cell_reader
  wire [7:0]   stray48;                     // {rows, columns}: not at hand
  wire [71:0]  between48;                   // how far between two texels, of 256
  wire [71:0]  over47;                      // how far outside, of 256
  generate
    for (k = 0; k < 2; k = k + 1) begin : g_axis
      wire [17:0] du = steps41[k*36 +: 18], dv = steps41[k*36+18 +: 18];           // to the right, down
      reg  [17:0] corner42, right42, down42;
      reg  [17:0] at43 [0:3];
      reg  [17:0] at44 [0:3];
      reg  [17:0] at45 [0:3];
      reg  [9:0]  base46, base47, base48r;
      reg  [9:0]  off [0:3];
      reg  [9:0]  off46 [0:3];
      reg  [7:0]  part46 [0:3];
      reg  [3:0]  under46, moved47, stray;       // that's before the first one's
      reg  [3:0]  under47;
      reg  [1:0]  beside47, beside;
      reg  [35:0] between47, between, over;
      wire [3:0]  other46 = {off46[3] != 10'd0, off46[2] != 10'd0, off46[1] != 10'd0, off46[0] != 10'd0};
      wire [3:0]  moved = other46 & others46;
      wire        side_under = moved[1] ? under46[1] : moved[2] ? under46[2] : under46[3];
      always @* for (i = 0; i < 4; i = i + 1) off[i] = (at45[i][17:8] - at45[first45][17:8]) & whole45;
      always @(posedge clk) begin
        corner42 <= {k == 0 ? u41 : v41, 4'd8} - (about41[4] ? du : 18'd0) - (about41[5] ? dv : 18'd0); right42 <= du; down42 <= dv;
        at43[0] <= corner42; at43[1] <= corner42 + right42; at43[2] <= corner42 + down42; at43[3] <= corner42 + right42 + down42;
        for (i = 0; i < 4; i = i + 1) begin
          at44[i] <= at43[i] >> shrink43;
          at45[i] <= at44[i] - {10'd0, blend, 7'd0};
          off46[i] <= off[i]; part46[i] <= at45[i][7:0]; under46[i] <= (off[i] & ~(whole45 >> 1)) != 10'd0;
          // blended, one that's outside is as if it were at the edge
          between47[i*9 +: 9] <= !blend ? {moved[i], 8'd0} : {1'b0, under46[i] ? 8'd0 : other46[i] ? 8'd255 : part46[i]};
          over[i*9 +: 9] <= !others46[i] || !other46[i] ? 9'd0 : under46[i] ? (off46[i] == whole46 ? 9'd256 - {1'b0, part46[i]} : 9'd256) : off46[i] == 10'd1 ? {1'b0, part46[i]} : 9'd256;
        end
        under47 <= under46; moved47 <= moved;
        for (i = 0; i < 4; i = i + 1) stray[i] <= !blend && moved47[i] && under47[i] != beside47[1];
        base46 <= at45[first45][17:8] & side45; base47 <= base46; base48r <= base47;
        beside47 <= blend ? 2'b01 : {side_under, moved != 4'd0}; beside <= beside47; between <= between47;
      end
      assign base48[k*10 +: 10] = base48r;
      assign cell48[k*2 +: 2] = beside;
      assign stray48[k*4 +: 4] = stray;
      assign between48[k*36 +: 36] = between;
      assign over47[k*36 +: 36] = over;
    end
  endgenerate
  reg  [35:0]  over48;                      // the farther of both ways
  always @(posedge clk) for (i = 0; i < 4; i = i + 1) over48[i*9 +: 9] <= over47[i*9 +: 9] > over47[36+i*9 +: 9] ? over47[i*9 +: 9] : over47[36+i*9 +: 9];

  // ------------------------------------------------ the texture
  wire [31:0]  tex48;                       // {which texture, has one}
  tri_field #(.SL(SL), .DW(28)) f_tex (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({tex[4], tex[31:6], tex[31:0] != 32'd0}), .raddr(who[LAST-1]), .now(), .q(tex48[27:0]));
  assign       tex48[31:28] = size48;
  // everything that's in here is also waiting above, so there is always room
  wire         c_empty, c_ready, t_hold;
  wire [55:0]  want;
  sync_fifo #(.DW(56), .LOG(7)) cells (
    .clk(clk), .reset(reset), .push(v[LAST]), .pop(!c_empty && c_ready), .din({cell48, base48, tex48}), .head(want), .empty(c_empty), .quiet(), .nearly_full());
  // what's only needed once the texels are here doesn't go through the reader
  wire [111:0] places0, places2;            // {how far between texels, how far outside, not at hand}
  sync_fifo #(.DW(112), .LOG(7)) places (
    .clk(clk), .reset(reset), .push(v[LAST]), .pop(take), .din({between48, over48, stray48[7:4] | stray48[3:0]}), .head(places0), .empty(), .quiet(), .nearly_full());
  delay #(.DW(112), .N(2)) hold_places (.clk(clk), .d(places0), .q(places2));
  // ------------------------------------------------ 35 to 37: where the first pixel is on its light map, in 1/256 texel. All of the square gets that light
  //   a light map:  where it is on the texture, a number of halvings smaller, and from somewhere else on
  //   a shine:      a place of its own, blended between the corners
  //   a veil:       where it is on the texture, in the size that's read of that
  wire [59:0]  places14;
  wire [25:0]  own_u17, own_v17;
  wire [35:0]  own34;
  wire [9:0]   part37;
  wire [3:0]   shrink34, size36;
  wire [6:0]   how34, how35;                // {a veil, a shine, how much smaller, there is one}
  wire [35:0]  from35;
  wire [29:0]  light37;                     // {a veil, added, squeezed, which, there is one}
  reg  [17:0]  lu35, lv35, lu36, lv36, lu37, lv37;
  wire [6:0]   how_in = {light[4:2] == 3'd7, light[4] && !light[3], light[4:2] == 3'd7 ? 4'd0 : light[3:0], light[31:0] != 32'd0};
  wire [3:0]   amount34 = how34[6] ? shrink34 : how34[4:1];
  wire [19:0]  far_u34 = (how34[5] ? {2'd0, own34[17:0]} : {u34, 4'd0}) >> amount34, far_v34 = (how34[5] ? {2'd0, own34[35:18]} : {v34, 4'd0}) >> amount34;
  reg          how36_veil;
  wire [9:0]   side36 = how36_veil ? 10'h3ff >> size36 : 10'h3ff;
  reg  [3:0]   size37;
  tri_field #(.SL(SL), .DW(60)) f_corners (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({light[91:62], light[61:32]}), .raddr(who[13]), .now(), .q(places14));
  tri_field #(.SL(SL), .DW(7))  f_how34 (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(how_in), .raddr(who[33]), .now(), .q(how34));
  tri_field #(.SL(SL), .DW(7))  f_how35 (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(how_in), .raddr(who[34]), .now(), .q(how35));
  tri_field #(.SL(SL), .DW(36)) f_from (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({light[79:62], light[49:32]}), .raddr(who[34]), .now(), .q(from35));
  tri_field #(.SL(SL), .DW(30)) f_light (.clk(clk), .we(tri_we), .waddr(tri_slot),
    .d({light[4:2] == 3'd7, light[5], light[4:2] == 3'd7 && light[0], light[31:6], light[31:0] != 32'd0}), .raddr(who[36]), .now(), .q(light37));
  mix3 #(.N(10)) mix_lu (.clk(clk), .a(places14[9:0]),   .b(places14[19:10]), .c(places14[29:20]), .wa(wa13), .wb(wb13), .wc(wc13), .value(own_u17));
  mix3 #(.N(10)) mix_lv (.clk(clk), .a(places14[39:30]), .b(places14[49:40]), .c(places14[59:50]), .wa(wa13), .wb(wb13), .wc(wc13), .value(own_v17));
  delay #(.DW(36), .N(17)) hold_own (.clk(clk), .d({own_v17[25:8], own_u17[25:8]}), .q(own34));
  delay #(.DW(10), .N(3)) hold_part (.clk(clk), .d(own34[17:8]), .q(part37));
  delay #(.DW(4), .N(10)) hold_shrink (.clk(clk), .d(shrink24), .q(shrink34));
  delay #(.DW(4), .N(12)) hold_size_36 (.clk(clk), .d(size24), .q(size36));
  always @(posedge clk) begin
    lu35 <= far_u34[17:0]; lv35 <= far_v34[17:0];
    lu36 <= lu35 + (how35[6] ? 18'h3ff80 : how35[5] ? 18'd0 : from35[17:0]); lv36 <= lv35 + (how35[6] ? 18'h3ff80 : how35[5] ? 18'd0 : from35[35:18]);
    how36_veil <= how35[6]; size37 <= how36_veil ? size36 : 4'd0;
    lu37 <= {lu36[17:8] & side36, lu36[7:0]}; lv37 <= {lv36[17:8] & side36, lv36[7:0]};
  end
  wire         lc_empty, lc_ready, l_take, l_hold, lights_empty;
  wire [79:0]  l_want;
  wire [28:0]  l_with, l_with2;
  wire [127:0] l_texels2;
  sync_fifo #(.DW(80), .LOG(7)) light_cells (   // these are waiting above too
    .clk(clk), .reset(reset), .push(v[37]), .pop(!lc_empty && lc_ready), .din({part37, lv37, lu37, size37, light37}), .head(l_want), .empty(lc_empty), .quiet(), .nearly_full());
  cell_reader #(.W(29), .SETS(5)) light_reader (
    .clk(clk), .reset(reset), .in_valid(!lc_empty), .in_ready(lc_ready), .in_skip(!l_want[0]), .in_start(l_want[26:1]), .in_squeezed(l_want[27]), .in_size(l_want[33:30]),
    .in_x(l_want[51:42]), .in_y(l_want[69:60]), .in_beside(2'b01), .in_below(2'b01), .in_with({l_want[0], l_want[28], l_want[29], l_want[41:34], l_want[59:52], l_want[79:70]}),
    .hold(l_hold), .take(l_take), .take_with(l_with), .texels(l_texels2), .quiet(), .ev_miss(ev_miss[1]),
    .ask_valid(ask_valid[1]), .ask_ready(ask_ready[1]), .ask_addr(ask_addr[63:32]), .rvalid(rvalid[1]), .rdata(rdata));
  delay #(.DW(29), .N(2)) hold_light_with (.clk(clk), .d(l_with), .q(l_with2));
  reg  [10:1]  l_go;
  always @(posedge clk) l_go <= reset ? 10'd0 : {l_go[9:1], l_take};
  wire [33:0]  l_light, lights_head, light2;    // {veiled, veil, added, light}
  light_blend light_mix (
    .clk(clk), .on(l_with2[28]), .adds(l_with2[27]), .veil(l_with2[26]), .fu(l_with2[25:18]), .fv(l_with2[17:10]), .part(l_with2[9:0]), .texels(l_texels2),
    .light(l_light[23:0]), .out_adds(l_light[24]), .out_veil(l_light[33]), .hides(l_light[32:25]));
  sync_fifo #(.DW(34), .LOG(5), .ROOM(13), .STYLE("distributed")) lights (
    .clk(clk), .reset(reset), .push(l_go[10]), .pop(take), .din(l_light), .head(lights_head), .empty(lights_empty), .quiet(), .nearly_full(l_hold));

  // ------------------------------------------------ and what color that makes
  wire [127:0] texels2;
  cell_reader #(.W(1)) reader (
    .clk(clk), .reset(reset), .in_valid(!c_empty), .in_ready(c_ready), .in_skip(!want[0]), .in_start(want[26:1]), .in_squeezed(want[27]), .in_size(want[31:28]),
    .in_x(want[41:32]), .in_y(want[51:42]), .in_beside(want[53:52]), .in_below(want[55:54]), .in_with(1'b0), .hold(t_hold || lights_empty), .take(take), .take_with(), .texels(texels2), .quiet(), .ev_miss(ev_miss[0]),
    .ask_valid(ask_valid[0]), .ask_ready(ask_ready[0]), .ask_addr(ask_addr[31:0]), .rvalid(rvalid[0]), .rdata(rdata));
  // counted from when it leaves there: 2, texels. END, colors
  localparam END = 21;
  reg  [END:1]    e;
  always @(posedge clk) e <= reset ? {END{1'b0}} : {e[END-1:1], take};
  wire [3:0]      kind2;
  wire [LW-1:0]   look2;
  wire [23:0]     rgb2;
  wire [95:0]     rgb_end;
  wire [3:0]      mask2, keep_end, back_end;
  wire [7:0]      hides_end;
  wire [TL-1:0]   ticket_end;
  wire [8:0]      at_end;
  wire [63:0]     z_end;
  wire            see_end, shadow_end;
  delay #(.DW(4+LW+24+4), .N(2)) hold_kind (.clk(clk), .d(t_some[SW-TL-2:9]), .q({kind2, look2, rgb2, mask2}));
  delay #(.DW(34), .N(2)) hold_light (.clk(clk), .d(lights_head), .q(light2));
  delay #(.DW(1+TL+2+9+64), .N(END)) hold_rest (.clk(clk), .d({t_some[SW-1 -: TL+1], t_some[37+8], t_some[37 +: 8] != 8'd0, t_some[8:0], t_z}), .q({again_end, ticket_end, shadow_end, see_end, at_end, z_end}));
  square_colors corrector (
    .clk(clk), .blend(blend), .textured(kind2[0]), .holes(kind2[1]), .fine(kind2[2]), .glows(kind2[3]), .colors(colors), .rgb(rgb2), .light(light2[23:0]), .adds(light2[24]), .veil(light2[32:25]), .veiled(light2[33]), .look(look2[9:0]), .mask(mask2),
    .stray(places2[3:0]), .over(places2[39:4]), .beside(places2[75:40]), .below(places2[111:76]), .texels(texels2), .keep(keep_end), .back(back_end), .out_rgb(rgb_end), .out_hides(hides_end));
  assign back_valid = e[END] && back_end != 4'd0;
  assign back_what = {ticket_end, at_end[3:0], back_end};
  assign done = e[END];
  assign done_ticket = ticket_end;
  assign done_back = {1'b0, back_end[1]} + {1'b0, back_end[2]} + {1'b0, back_end[3]};      // never the first one

  // ------------------------------------------------ the queue, and the end
  wire         q_empty, q_quiet, w_ready, w_idle, step;
  wire [182:0] q;
  sync_fifo #(.DW(183), .LOG(6), .ROOM(24), .STYLE("distributed")) queue (
    .clk(clk), .reset(reset), .push(e[END] && keep_end != 4'd0), .pop(!q_empty && w_ready), .din({see_end, shadow_end, hides_end, rgb_end, z_end, keep_end, at_end}),
    .head(q), .empty(q_empty), .quiet(q_quiet), .nearly_full(t_hold));
  assign idle = b_quiet && !g_valid && k_idle && f_idle && q_quiet && w_idle;
  wire [8:0]     raddr, solid_addr, layers_addr;
  wire [63:0]    depths, solid_z;
  wire [95:0]    solid_rgb;
  wire [8*L-1:0] layers, layers_d;
  wire [3:0]     solid_we, layers_we;
  square_writer #(.L(L), .BITS(BITS)) writer (
    .clk(clk), .reset(reset), .in_valid(!q_empty), .in_ready(w_ready),
    .in_see(q[182]), .in_shadow(q[181]), .in_hides(q[180:173]), .in_rgb(q[172:77]), .in_z(q[76:13]), .in_mask(q[12:9]), .in_at(q[8:0]),
    .fresh(fresh), .step(step), .raddr(raddr), .depths(depths), .layers(layers), .solid_we(solid_we), .solid_addr(solid_addr), .solid_z(solid_z), .solid_rgb(solid_rgb),
    .layers_we(layers_we), .layers_addr(layers_addr), .layers_d(layers_d), .far_we(far_we), .far_addr(far_addr), .far(far_d), .idle(w_idle), .ev_merge(ev_merge), .ev_wait(ev_wait));
  square_memory #(.L(L)) memory (
    .clk(clk), .front(front), .step(step), .raddr(raddr), .depths(depths), .layers(layers), .solid_we(solid_we), .solid_addr(solid_addr), .solid_z(solid_z), .solid_rgb(solid_rgb),
    .layers_we(layers_we), .layers_addr(layers_addr), .layers_d(layers_d),
    .out_wipe(out_wipe), .out_waddr(out_waddr), .out_raddr(out_raddr), .out_depths(out_depths), .out_rgb(out_rgb), .out_layers(out_layers));
endmodule
