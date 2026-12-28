// Turns three corners into everything the pixel lines need, one triangle every four clocks: about as fast as memory hands them over.
// In those four clocks the three edges take turns with one set of multipliers, and so do the slopes of its depth, and those of its place on the texture.
//
//   clock  1  the triangle's numbers are in registers, for four clocks
//        2-9  an edge at a time: its value at the first pixel
//       2-13  how much nearer it gets for a pixel to the right, and for one down
//         10  1 / area
//       2-13  how much smaller a version of its texture to read
//       2-23  how its place on the texture changes for a pixel to the right, and for one down
//
// What's ready goes straight into a queue. Each queue holds the same triangles, and the last one to get a triangle's numbers decides when it can leave.
module triangle_setup #(parameter EW = 36, parameter DW = 21, parameter LW = 10, parameter BW = 1) (
  input              clk, reset,
  input      [2:0]   wobbly,                              // see corner_snap
  input      [9:0]   x_first, x_last, y_first, y_last,    // the part of the picture being drawn. The firsts are multiples of 8
  input              in_valid,
  output             in_ready,
  input      [47:0]  in_x, in_y,    // {c, b, a}, 16 bits each, signed
  input      [47:0]  in_z,          // {c, b, a}, larger is nearer, never 0
  input      [71:0]  in_rgb,        // {c, b, a}
  input      [LW-1:0] in_look,      // passed along
  input      [47:0]  in_u, in_v,    // {c, b, a}, texels, 4 fraction bits
  input      [35:0]  in_tex,        // {glows, fine, has holes, correct for distance, which texture}
  input      [91:0]  in_light,      // passed along
  // a queue: out_data is valid a clock after out_empty goes low, and changes two clocks after out_pop
  output             out_empty,
  input              out_pop,
  output     [BW-1:0] out_data,
  output             idle           // nothing in here, also not in the queue
);
  reg  [1:0]  phase;                // which of the four clocks. 0: the next triangle may come in
  wire        full, front_valid, front_idle;
  wire        take = front_valid && phase == 2'd0 && !full;
  wire [47:0]  fx, fy;
  localparam CW = 92 + 132 + LW + 120;
  wire [CW-1:0] fc;
  wire [50:0]  fex, fey;
  wire signed [EW-1:0] farea;
  wire [39:0]  fbox;
  triangle_front #(.EW(EW), .CW(CW)) front (
    .clk(clk), .reset(reset), .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(in_valid), .in_ready(in_ready), .wobbly(wobbly), .in_stays(in_rgb[0]), .in_x(in_x), .in_y(in_y), .in_corners({in_light, in_tex, in_v, in_u, in_look, in_z, in_rgb}),
    .out_valid(front_valid), .out_ready(phase == 2'd0 && !full), .out_x(fx), .out_y(fy), .out_corners(fc),
    .out_ex(fex), .out_ey(fey), .out_area(farea), .out_box(fbox), .idle(front_idle));

  // The number after a name is the clock in which it's first valid, counted from when a triangle came in.
  reg  [23:1]  here;                         // there is a triangle that came in this long ago
  reg  [47:0]  x, y;
  reg  [CW-1:0] corners;
  reg  [50:0]  ex, ey;
  reg  signed [EW-1:0] area;
  reg  [39:0]  box;
  always @(posedge clk) begin
    phase <= reset ? 2'd0 : phase + 2'd1;
    here  <= reset ? 23'd0 : {here[22:1], take};
    if (phase == 2'd0) begin x <= fx; y <= fy; corners <= fc; ex <= fex; ey <= fey; area <= farea; box <= fbox; end
  end
  wire [1:0]  turn = phase - 2'd1;           // the edge whose turn it is

  // ------------------------------------------------------------------ the edges, at the centre of the first pixel of the first tile
  wire signed [16:0] ox = {3'd0, box[39:33], 7'd8}, oy = {3'd0, box[19:13], 7'd8};
  reg  signed [15:0] x2, y2;
  reg  signed [16:0] ex2, ey2, ex3, ey3, rx3, ry3;
  reg  signed [33:0] p4, q4, p5, q5;         // the products get a clock to travel
  reg  signed [EW-1:0] e6;
  reg             owns4, owns5, owns6;       // a pixel exactly on a shared edge belongs to only one triangle
  reg  [3*EW-1:0] e9;
  reg  [2:0]      owns9;
  always @(posedge clk) begin
    x2 <= x[turn*16 +: 16]; y2 <= y[turn*16 +: 16]; ex2 <= ex[turn*17 +: 17]; ey2 <= ey[turn*17 +: 17];
    rx3 <= ox - x2; ry3 <= oy - y2; ex3 <= ex2; ey3 <= ey2;
    p4 <= ex3*ry3; q4 <= ey3*rx3; owns4 <= ey3 < 0 || (ey3 == 0 && ex3 < 0);
    p5 <= p4; q5 <= q4; owns5 <= owns4;
    e6 <= {{2{p5[33]}}, p5} - {{2{q5[33]}}, q5}; owns6 <= owns5;
    e9 <= {e6, e9[3*EW-1:EW]}; owns9 <= {owns6, owns9[2:1]};
  end

  // ------------------------------------------------------------------ the slopes of its depth: right, down, and both again for textures
  //   n = (zb - za) * edge 2 + (zc - za) * edge 0, of y for right and of x for down. See slope_unit
  // The first two are for the depths of pixels right next to one whose depth is known exactly. The others are 2^up times as large, where that's the most that
  // lets the nearest corner fit 16 bits: far things have a small depth, and would lose what matters
  wire [47:0] z = corners[119:72];
  wire        far1 = corners[LW+248];        // correct for distance
  wire [15:0] z01 = z[15:0] > z[31:16] ? z[15:0] : z[31:16], z01_low = z[15:0] > z[31:16] ? z[31:16] : z[15:0];
  reg  [15:0] high2, low2;                   // the nearest corner, and the farthest
  reg  signed [16:0] zb2, zc2, sa2, sb2;
  reg  signed [33:0] sp3, sq3, sp4, sq4;
  reg  signed [34:0] n5;
  reg                down2, down3, down4, far2, far3;
  reg  [3:0]  up3;
  wire [3:0]  up8, up14;
  wire        far15;
  wire [3:0]  up15;
  wire [5:0]  area_top2, area_top8, area_top15;
  wire [2:0]  after3;
  wire [21:0] part8;                         // valid from 8 to 11
  wire [17:0] part15;
  wire signed [20:0] slope12;
  reg  [83:0] slopes16;                      // {down, right for textures, down, right}
  wire [40:0] recip;                         // valid from 10 to 13
  integer     i;
  reg  [3:0]  high_top;
  always @* begin
    high_top = 4'd0;
    for (i = 0; i < 16; i = i + 1) if (high2[i]) high_top = i[3:0];
  end
  delay #(.DW(6), .N(6)) hold_top (.clk(clk), .d(area_top2), .q(area_top8));
  delay #(.DW(6+18), .N(7)) hold_area (.clk(clk), .d({area_top8, part8[21:4]}), .q({area_top15, part15}));
  delay #(.DW(4), .N(5)) hold_up (.clk(clk), .d(up3), .q(up8));
  delay #(.DW(4), .N(6)) hold_up_14 (.clk(clk), .d(up8), .q(up14));
  delay #(.DW(5), .N(12)) hold_up_15 (.clk(clk), .d({far3, up3}), .q({far15, up15}));
  quick_recip divide (.clk(clk), .d(area), .top(area_top2), .after(after3), .part(part8), .q(recip));
  slope_unit #(.N(35), .M(20)) depth_slopes (.clk(clk), .n(n5), .area_top(area_top8), .part(part8[21:4]), .less(phase[1] ? -$signed({2'd0, up8}) : 6'sd0), .slope(slope12));
  always @(posedge clk) begin
    high2 <= z[47:32] > z01 ? z[47:32] : z01; low2 <= z[47:32] < z01_low ? z[47:32] : z01_low;
    far2 <= far1; far3 <= far2; up3 <= far2 ? 4'd15 - high_top : 4'd0;
    zb2 <= {1'b0, z[31:16]} - {1'b0, z[15:0]}; zc2 <= {1'b0, z[47:32]} - {1'b0, z[15:0]};
    sa2 <= turn[0] ? ex[50:34] : ey[50:34]; sb2 <= turn[0] ? ex[16:0] : ey[16:0]; down2 <= turn[0];
    sp3 <= zb2*sa2; sq3 <= zc2*sb2; down3 <= down2;
    sp4 <= sp3; sq4 <= sq3; down4 <= down3;
    n5 <= down4 ? {sp4[33], sp4} + {sq4[33], sq4} : -{sp4[33], sp4} - {sq4[33], sq4};
    slopes16 <= {slope12, slopes16[83:21]};
  end

  // ------------------------------------------------------------------ textures
  // Correct for distance, equal steps on the screen are larger steps on the texture where it's far away. What does change evenly is u*z and z, so those are
  // blended, and each square divides one by the other. Triangles that don't ask for this blend u itself.
  function signed [16:0] apart(input [15:0] a, input [15:0] b);
    apart = $signed({1'b0, a}) - $signed({1'b0, b});
  endfunction
  wire [47:0] u = corners[LW+120 +: 48], v = corners[LW+168 +: 48];
  reg  [15:0] u2, v2, times2;
  reg  [31:0] u3, v3, u4, v4;                // the products get a clock to travel
  reg  [95:0] pu7, pv7;
  // how they change: u to the right, u down, v to the right, v down
  reg  signed [32:0] ub8, uc8, vb8, vc8, b9, c9;
  reg  [50:0] ex5, ey5, ex8, ey8;
  reg  signed [16:0] ta9, tb9;
  reg  signed [49:0] rp10, rq10, rp11, rq11;
  reg  signed [50:0] n12;
  reg                down9, down10, down11;
  wire signed [24:0] slope19;
  reg  [99:0] slopes23;
  slope_unit #(.N(51), .M(24)) texture_slopes (.clk(clk), .n(n12), .area_top(area_top15), .part(part15), .less(far15 ? 6'sd12 - $signed({2'd0, up15}) : 6'sd0), .slope(slope19));
  always @(posedge clk) begin
    u2 <= u[turn*16 +: 16]; v2 <= v[turn*16 +: 16]; times2 <= far1 ? z[turn*16 +: 16] : 16'd1;
    u3 <= u2 * times2; v3 <= v2 * times2; u4 <= u3; v4 <= v3;
    if (phase != 2'd3) begin pu7 <= {u4, pu7[95:32]}; pv7 <= {v4, pv7[95:32]}; end
    if (phase == 2'd0) begin ex5 <= ex; ey5 <= ey; end
    if (phase == 2'd3) begin
      ub8 <= {1'b0, pu7[63:32]} - {1'b0, pu7[31:0]}; uc8 <= {1'b0, pu7[95:64]} - {1'b0, pu7[31:0]};
      vb8 <= {1'b0, pv7[63:32]} - {1'b0, pv7[31:0]}; vc8 <= {1'b0, pv7[95:64]} - {1'b0, pv7[31:0]};
      ex8 <= ex5; ey8 <= ey5;
    end
    b9 <= phase[1] ? vb8 : ub8; c9 <= phase[1] ? vc8 : uc8;
    ta9 <= phase[0] ? ex8[50:34] : ey8[50:34]; tb9 <= phase[0] ? ex8[16:0] : ey8[16:0]; down9 <= phase[0];
    rp10 <= b9*ta9; rq10 <= c9*tb9; down10 <= down9;
    rp11 <= rp10; rq11 <= rq10; down11 <= down10;
    n12 <= down11 ? {rp11[49], rp11} + {rq11[49], rq11} : -{rp11[49], rp11} - {rq11[49], rq11};
    slopes23 <= {slope19, slopes23[99:25]};
  end

  // How much smaller a version of the texture to read: half the difference between the logarithms of the triangle's area in texels and in pixels. Correct for
  // distance it differs from pixel to pixel, by the cube of z: this adds up the parts that don't.
  reg signed [16:0] ub, uc, vb, vc;
  reg signed [33:0] tp1, tq1, tp, tq, twice;
  reg        [35:0] texels6, measured;
  wire       [8:0]  log;                     // the depths' from 4 to 6, the texels' at 11
  log_steps #(.N(36)) logarithm (.clk(clk), .value(measured), .log(log));
  reg        [8:0]  area4;
  reg signed [11:0] depths7, rest8, lod12;
  reg               far5, far9;
  reg        [3:0]  level13;                 // the same for the whole triangle
  wire       [5:0]  wanted = lod12 < 0 ? 6'd0 : lod12[9:4];
  always @(posedge clk) begin
    ub <= apart(u[31:16], u[15:0]); uc <= apart(u[47:32], u[15:0]);
    vb <= apart(v[31:16], v[15:0]); vc <= apart(v[47:32], v[15:0]);
    tp1 <= ub*vc; tq1 <= vb*uc; tp <= tp1; tq <= tq1;
    twice <= tp - tq;
    texels6 <= twice < 0 ? -{{2{twice[33]}}, twice} : {2'd0, twice};
    measured <= phase == 2'd0 ? texels6 : {20'd0, z[turn*16 +: 16]};
    if (phase == 2'd3) area4 <= {area_top2, after3};
    if (phase == 2'd0) begin far5 <= far1; far9 <= far5; end
    if (phase != 2'd3) depths7 <= phase == 2'd0 ? {3'd0, log} : depths7 + $signed({3'd0, log});
    if (phase == 2'd3) begin
      rest8 <= far5 ? depths7 - $signed({3'd0, area4}) : -$signed({3'd0, area4[8:3], 3'd0});
      lod12 <= rest8 + $signed({3'd0, log[8:3], far9 ? log[2:0] : 3'd0});
    end
    level13 <= wanted > 6'd8 ? 4'd8 : wanted[3:0];
  end

  // ----------------------------------------------------------------- the queues. From here on, pixels are counted from the first one being drawn
  reg  [39:0] near_box;                      // at 2
  always @(posedge clk) near_box <= {box[39:30] - x_first, box[29:20] - x_first, box[19:10] - y_first, box[9:0] - y_first};
  wire [39:0]     o_box;
  wire [50:0]     o_ex, o_ey;
  wire [EW-1:0]   o_area;
  wire [LW+247:0] o_corners;
  wire [191:0]    o_uv;
  wire [99:0]     o_places;
  wire [31:0]     o_ends;
  wire [2:0]      o_owns;
  wire [3*EW-1:0] o_e, o_bias;
  wire [60:0]     o_late;
  wire [83:0]     o_slopes;
  wire [3*DW-1:0] o_dex, o_dey;
  wire            corners_quiet;
  reg  [40:0]     recip14;
  always @(posedge clk) recip14 <= recip;
  sync_fifo #(.DW(40+102+EW+LW+248+32), .LOG(4), .ROOM(2), .LATE(1)) q_corners (
    .clk(clk), .reset(reset), .push(here[2]), .pop(out_pop), .din({near_box, ex, ey, area, corners[LW+216 +: 128], corners[LW+119:0], high2, low2}),
    .head({o_box, o_ex, o_ey, o_area, o_corners, o_ends}), .empty(), .quiet(corners_quiet), .nearly_full(full));
  sync_fifo #(.DW(3+3*EW), .LOG(4), .LATE(1)) q_edges (
    .clk(clk), .reset(reset), .push(here[9]), .pop(out_pop), .din({owns9, e9}), .head({o_owns, o_e}), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(192), .LOG(4), .LATE(1)) q_uv (
    .clk(clk), .reset(reset), .push(here[7]), .pop(out_pop), .din({pv7, pu7}), .head(o_uv), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(61), .LOG(4), .LATE(1)) q_late (
    .clk(clk), .reset(reset), .push(here[14]), .pop(out_pop), .din({up14, level13, lod12, recip14}), .head(o_late), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(84), .LOG(4), .LATE(1)) q_slopes (
    .clk(clk), .reset(reset), .push(here[16]), .pop(out_pop), .din(slopes16), .head(o_slopes), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(100), .LOG(4), .LATE(1)) q_places (
    .clk(clk), .reset(reset), .push(here[23]), .pop(out_pop), .din(slopes23), .head(o_places), .empty(out_empty), .quiet(), .nearly_full());
  assign idle = front_idle && here[2:1] == 2'd0 && corners_quiet;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      assign o_dex[k*DW +: DW]  = -{o_ey[k*17 +: 17], 4'd0};
      assign o_dey[k*DW +: DW]  = {o_ex[k*17 +: 17], 4'd0};
      assign o_bias[k*EW +: EW] = o_owns[k] ? {EW{1'b0}} : {EW{1'b1}};
    end
  endgenerate
  // see square_machine for what this is
  assign out_data = {o_box, o_e, o_bias, o_dex, o_dey, o_area, o_late, o_slopes, o_places, o_uv, o_ends, o_corners};
endmodule
