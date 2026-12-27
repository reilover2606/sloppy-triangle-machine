// Darkens the finished solid pixels that something keeps the sun from, by the part of their light that comes from
// the sun. Pixels wait in a long queue while the map is read, so memory can be slow without stopping them.
//
//   pixel -> shadow_place -> shadow_lane, one for each lane -> shadow_blur -> darker or not
//        \-> queue ------------------------------------------------------->
//
// When a map itself is being drawn, the pixels' depths go out in place of their colors.
module shadows #(
  parameter PIPES = 1, parameter K = 2, parameter WIDTH = 64, parameter HEIGHT = 64, parameter STRIDE = 64,
  parameter MAP_W = 360, parameter MAP_H = 240, parameter AW = 1        // bits that just go along
) (
  input                    clk, reset,
  input                    fresh, start,         // a picture begins, a square begins
  input      [377:0]       sun,                  // see control
  input                    squares,              // light is added up in squares of colors, see pixel_blend
  input      [9:0]         x_first, y_first,
  output                   in_hold,              // stop soon: up to 26 more clocks of pixels may come
  input                    in_step,
  input      [9:0]         in_x, in_y,
  input      [AW-1:0]      in_along,
  input      [PIPES*53-1:0]   in_solid,          // {how much light is the sun's, is it ink, depth, rgb}
  input      [PIPES*K*56-1:0] in_layers,
  input                    hold,
  output reg               out_step,
  output     [AW-1:0]      out_along,
  output     [PIPES*47-1:0]   out_solid,         // {is it ink, depth, rgb}
  output     [PIPES*K*56-1:0] out_layers,
  // memory: 64 bytes at a time, answers in order and never refused
  output                   ask,
  input                    ask_ready,
  output     [31:0]        ask_addr,
  input                    rvalid,
  input      [127:0]       rdata
);
  localparam DW = AW + PIPES*(53 + K*56), PLACE = 26;
  wire         on = sun[20], map = sun[21];
  wire [31:0]  base = {sun[19:0], 12'd0};
  genvar g;
  integer i;

  // ------------------------------------------------------------------- waiting
  wire          b_empty, b_hold, w_empty, w_full, take;
  wire [DW-1:0] b_head;
  wire [AW-1:0] w_along;
  wire [PIPES*53-1:0] w_solid;
  wire [PIPES*K*56-1:0] w_layers;
  sync_fifo #(.DW(DW), .LOG(9), .ROOM(30)) queue (
    .clk(clk), .reset(reset), .push(in_step), .pop(!b_empty && !w_full), .din({in_along, in_solid, in_layers}),
    .head(b_head), .empty(b_empty), .quiet(), .nearly_full(b_hold));
  // as in record_reader: the large queue only has to fill this small one
  sync_fifo #(.DW(DW), .LOG(2), .ROOM(1)) way_out (
    .clk(clk), .reset(reset), .push(!b_empty && !w_full), .pop(take), .din(b_head),
    .head({w_along, w_solid, w_layers}), .empty(w_empty), .quiet(), .nearly_full(w_full));

  // --------------------------------------------------------------- the lookups
  wire [PIPES*16-1:0] z, p_line, p_depth;
  wire [PIPES-1:0]    known, p_known, p_look, l_hold, l_valid, l_ask, l_ask_ready, l_rvalid;
  wire [PIPES*8-1:0]  p_spot;
  wire [PIPES*4-1:0]  p_texel;
  wire [PIPES*2-1:0]  l_out;
  wire [PIPES*32-1:0] l_addr;
  wire                blur_ready, n_valid;
  wire [PIPES*3-1:0]  n;
  reg  [PLACE:1]      going;
  always @(posedge clk) going <= reset ? {PLACE{1'b0}} : {going[PLACE-1:1], in_step};
  shadow_place #(.PIPES(PIPES), .MAP_W(MAP_W), .MAP_H(MAP_H)) place (
    .clk(clk), .sun(sun), .in_x(in_x), .in_y(in_y), .in_z(z), .in_look(known),
    .out_look(p_look), .out_spot(p_spot), .out_line(p_line), .out_texel(p_texel), .out_depth(p_depth));
  clock_ring #(.DW(PIPES), .N(PLACE)) wait_known (.clk(clk), .d(known), .q(p_known));
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_lane
      assign z[g*16 +: 16] = in_solid[g*53+30 +: 16];
      assign known[g] = on && in_solid[g*53+47 +: 6] != 6'd0 && in_solid[g*53+30 +: 16] != 16'd0;
      shadow_lane lane (
        .clk(clk), .reset(reset), .fresh(fresh), .base(base), .in_valid(going[PLACE]), .in_known(p_known[g]), .in_look(p_look[g]),
        .in_spot(p_spot[g*8 +: 8]), .in_line(p_line[g*16 +: 16]), .in_texel(p_texel[g*4 +: 4]), .in_depth(p_depth[g*16 +: 16]),
        .hold(l_hold[g]), .out_valid(l_valid[g]), .out_ready(&l_valid && blur_ready), .out_known(l_out[g*2+1]), .out_dark(l_out[g*2]),
        .ask_valid(l_ask[g]), .ask_ready(l_ask_ready[g]), .ask_addr(l_addr[g*32 +: 32]), .rvalid(l_rvalid[g]), .rdata(rdata));
    end
    if (PIPES == 2) begin : g_share
      ask_share share (
        .clk(clk), .reset(reset), .a_ask(l_ask[0]), .b_ask(l_ask[1]), .a_ready(l_ask_ready[0]), .b_ready(l_ask_ready[1]),
        .a_addr(l_addr[31:0]), .b_addr(l_addr[63:32]), .a_rvalid(l_rvalid[0]), .b_rvalid(l_rvalid[1]),
        .ask(ask), .ask_ready(ask_ready), .addr(ask_addr), .rvalid(rvalid));
    end else begin : g_alone
      assign ask = l_ask[0]; assign ask_addr = l_addr; assign l_ask_ready = ask_ready; assign l_rvalid = rvalid;
    end
  endgenerate
  assign in_hold = b_hold || l_hold != 0;
  shadow_blur #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .STRIDE(STRIDE), .PIPES(PIPES)) blur (
    .clk(clk), .reset(reset), .start(start), .x_first(x_first), .y_first(y_first),
    .in_valid(&l_valid), .in_ready(blur_ready), .in(l_out), .out_valid(n_valid), .out_ready(take), .out(n));

  // ------------------------------------------------------------------- darker
  // Less light, by up to 252 of 256. With squares that's of the light, and the color goes by the square root of what's left.
  assign take = !w_empty && n_valid && !hold;
  reg  [8:0]   roots [0:255];                // of 256 * (256 - less)
  integer      j, t, bit_at;
  initial for (t = 0; t < 256; t = t + 1) begin
    roots[t] = 9'd0;
    for (bit_at = 256; bit_at > 0; bit_at = bit_at / 2)
      if (({23'd0, roots[t]} + bit_at) * ({23'd0, roots[t]} + bit_at) <= (256 - t) * 256) roots[t] = roots[t] + bit_at[8:0];
  end
  reg          v1, v2, v3;
  reg  [AW-1:0] along1, along2, along3, along4;
  reg  [PIPES*53-1:0] solid1;
  reg  [PIPES*47-1:0] solid2, solid3, solid4;
  reg  [PIPES*K*56-1:0] layers1, layers2, layers3, layers4;
  reg  [PIPES*8-1:0] less1;                  // of 256
  reg  [PIPES*9-1:0] keep2, root2;
  reg  [PIPES*57-1:0] lit3;                  // three of 19 bits
  always @(posedge clk) begin
    v1 <= !reset && take; v2 <= !reset && v1; v3 <= !reset && v2; out_step <= !reset && v3;
    along1 <= w_along; along2 <= along1; along3 <= along2; along4 <= along3;
    layers1 <= w_layers; layers2 <= layers1; layers3 <= layers2; layers4 <= layers3; solid1 <= w_solid;
    solid3 <= solid2;
    for (i = 0; i < PIPES; i = i + 1) begin
      less1[i*8 +: 8] <= w_solid[i*53+47 +: 6] * {5'd0, n[i*3 +: 3]};
      keep2[i*9 +: 9] <= 9'd256 - {1'b0, less1[i*8 +: 8]};
      root2[i*9 +: 9] <= roots[less1[i*8 +: 8]];
      solid2[i*47 +: 47] <= solid1[i*53 +: 47];
      solid4[i*47+30 +: 17] <= solid3[i*47+30 +: 17];
      for (j = 0; j < 3; j = j + 1)
        lit3[(i*3+j)*19 +: 19] <= {9'd0, solid2[i*47+j*10 +: 10]} * {10'd0, squares ? root2[i*9 +: 9] : keep2[i*9 +: 9]};
      solid4[i*47 +: 30] <= map ? {2'd0, solid3[i*47+38 +: 8], 2'd0, solid3[i*47+30 +: 8], 10'd0} : {lit3[(i*3+2)*19+8 +: 10], lit3[(i*3+1)*19+8 +: 10], lit3[i*57+8 +: 10]};
    end
  end
  assign out_along = along4;
  assign out_solid = solid4;
  assign out_layers = layers4;
endmodule
