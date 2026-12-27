// Turns three corners into everything the pixel stages need.
//
// triangle_front takes a triangle every clock and drops the ones that face away
// or touch no pixel centre. The rest go through a pipeline here, one every four clocks, which is
// also about how fast memory hands them over. In those four clocks, the three edges take turns with one set
// of multipliers, and the area and the widths of the three edges' ramps with one divider.
//
//   clock  1  the triangle's numbers are in registers, for four clocks
//        2-4  an edge at a time: from the corner to the first pixel
//        6-8  the edge's value there, and its length squared -> root, 14-16
//          4  the area -> divider, 13
//      17-19  the ramps' widths -> divider, 26-28
//
// What's ready goes straight into a queue. Each queue holds the same triangles, and the last one
// to get a triangle's numbers decides when it can leave.
//
// Positions are pixels with 4 fraction bits, y down. A triangle faces the viewer
// when E(a,b,c) > 0. Edge 0 is a-b, edge 1 is b-c, edge 2 is c-a.
module triangle_setup #(
  parameter EW = 36, parameter DW = 21,
  parameter BW = 1
) (
  input              clk, reset,
  input              soft_on,          // soft edges on
  input      [6:0]   budget,        // pixels, 4 fraction bits
  input      [11:0]  sway,          // see wobble
  // the part of the picture being drawn. x_first and y_first are multiples of 8.
  input      [9:0]   x_first, x_last, y_first, y_last,
  input              in_valid,
  output             in_ready,
  input      [47:0]  in_x, in_y,    // {c, b, a}, 16 bits each, signed
  input      [47:0]  in_z,          // {c, b, a}, larger is nearer, never 0
  input      [71:0]  in_rgb,        // {c, b, a}
  input      [47:0]  in_u, in_v,    // {c, b, a}, texels, 4 fraction bits
  input      [63:0]  in_tex,        // see texture_unit
  input      [91:0]  in_light,      // see texture_unit
  // a queue: out_data is valid a clock after out_empty goes low, and changes two clocks after out_pop
  output             out_empty,
  input              out_pop,
  output     [BW-1:0] out_data,
  output             idle           // nothing in here, also not in the queue
);
  // Which of the four clocks it is. 0: the next triangle may come in.
  reg  [1:0]  phase;
  wire        full, front_valid, front_idle;
  wire        take = front_valid && phase == 2'd0 && !full;
  wire [47:0]  fx, fy;
  wire [371:0] fc;
  wire [50:0]  fex, fey;
  wire signed [EW-1:0] farea;
  wire [39:0]  fbox;
  triangle_front #(.EW(EW), .CW(372)) front (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget), .sway(sway),
    .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(in_valid), .in_ready(in_ready), .in_x(in_x), .in_y(in_y), .in_corners({in_light, in_tex, in_v, in_u, in_z, in_rgb}),
    .out_valid(front_valid), .out_ready(phase == 2'd0 && !full), .out_x(fx), .out_y(fy), .out_corners(fc),
    .out_ex(fex), .out_ey(fey), .out_area(farea), .out_box(fbox), .idle(front_idle));

  // The number after a name is the clock in which it's first valid, counted from when a triangle came in.
  reg  [29:1] here;                          // there is a triangle that came in this long ago
  reg  [47:0]  x, y;
  reg  [371:0] corners;
  reg  [50:0]  ex, ey;
  reg  signed [EW-1:0] area;
  reg  [39:0]  box;
  always @(posedge clk) begin
    phase <= reset ? 2'd0 : phase + 2'd1;
    here  <= reset ? 29'd0 : {here[28:1], take};
    if (phase == 2'd0) begin
      x <= fx; y <= fy; corners <= fc; ex <= fex; ey <= fey; area <= farea; box <= fbox;
    end
  end
  wire [1:0]  turn = phase - 2'd1;           // the edge or corner whose turn it is

  // ------------------------------------------------------------------ the edges
  // centre of the first pixel of the first tile
  wire signed [16:0] ox = {3'd0, box[39:33], 7'd8};
  wire signed [16:0] oy = {3'd0, box[19:13], 7'd8};
  reg  signed [15:0] x2, y2;
  reg  signed [16:0] ex2, ey2, ex3, ey3, rx3, ry3;
  reg  signed [33:0] p4, q4, xx4, yy4, p5, q5, xx5, yy5;      // the products get a clock to travel
  reg  signed [EW-1:0] e6;
  reg  [35:0]     len6;
  // A pixel exactly on a shared edge belongs to only one triangle.
  reg             owns4, owns5, owns6;
  reg  [3*EW-1:0] e9;
  reg  [2:0]      owns9;
  always @(posedge clk) begin
    x2 <= x[turn*16 +: 16]; y2 <= y[turn*16 +: 16]; ex2 <= ex[turn*17 +: 17]; ey2 <= ey[turn*17 +: 17];
    rx3 <= ox - x2; ry3 <= oy - y2; ex3 <= ex2; ey3 <= ey2;
    p4 <= ex3*ry3; q4 <= ey3*rx3; xx4 <= ex3*ex3; yy4 <= ey3*ey3;
    owns4 <= ey3 < 0 || (ey3 == 0 && ex3 < 0);
    p5 <= p4; q5 <= q4; xx5 <= xx4; yy5 <= yy4; owns5 <= owns4;
    e6 <= {{2{p5[33]}}, p5} - {{2{q5[33]}}, q5};
    len6 <= {2'd0, xx5} + {2'd0, yy5}; owns6 <= owns5;
    e9 <= {e6, e9[3*EW-1:EW]}; owns9 <= {owns6, owns9[2:1]};
  end

  // Soft edges: band = edge length * budget, the width of the ramp measured
  // in edge-value units.
  wire [21:0] len14;                         // 1/256 pixel
  quick_root measure (.clk(clk), .value(len6), .root(len14));
  reg  [17:0] band_lo15, band_hi15;
  reg  [28:0] band16;
  reg  [23:0] band17, half18;
  reg  [71:0] band20, half21;
  reg  [98:0] rband29;
  wire [40:0] recip;                         // the area's at 13, the ramps' from 26 on
  always @(posedge clk) begin
    band_lo15 <= len14[10:0] * budget; band_hi15 <= len14[21:11] * budget;
    band16 <= {11'd0, band_lo15} + {band_hi15, 11'd0};
    band17 <= band16[28:4] == 0 ? 24'd1 : band16[27:4];
    half18 <= (band17 + 24'd1) >> 1;
    if (phase != 2'd0) band20 <= {band17, band20[71:24]};
    if (phase != 2'd1) begin half21 <= {half18, half21[71:24]}; rband29 <= {recip[32:0], rband29[98:33]}; end
  end

  // The area comes in at 4, when no ramp's width does.
  wire [5:0]  d_top;
  wire [2:0]  d_after;
  quick_recip divide (.clk(clk), .d(phase == 2'd0 ? area : {{(EW-24){1'b0}}, band17}), .n(phase == 2'd0 ? 6'd40 : 6'd32),
    .top(d_top), .after(d_after), .q(recip));

  // --------------------------------------------------------------- for textures
  // Far from the viewer, equal steps on screen are larger steps on the texture. What
  // does change evenly on screen is u*z and z, so those are what's blended, and each
  // pixel divides one by the other. Triangles that don't ask for this blend u itself.
  function signed [16:0] apart(input [15:0] a, input [15:0] b);
    apart = $signed({1'b0, a}) - $signed({1'b0, b});
  endfunction
  wire [47:0] z = corners[119:72], u = corners[167:120], v = corners[215:168];
  wire        perspective = corners[248];
  reg  [15:0] u2, v2, times2;
  reg  [31:0] u3, v3, u4, v4;                // the products get a clock to travel
  reg  [95:0] pu7, pv7;
  always @(posedge clk) begin
    u2 <= u[turn*16 +: 16]; v2 <= v[turn*16 +: 16]; times2 <= perspective ? z[turn*16 +: 16] : 16'd1;
    u3 <= u2 * times2; v3 <= v2 * times2; u4 <= u3; v4 <= v3;
    if (phase != 2'd3) begin pu7 <= {u4, pu7[95:32]}; pv7 <= {v4, pv7[95:32]}; end
  end

  // How far to shrink the texture: half the difference between the logarithms of
  // the triangle's area in texels and in pixels. With perspective it differs from
  // pixel to pixel, by the cube of z: this adds up the parts that don't.
  reg signed [16:0] ub, uc, vb, vc;
  reg signed [33:0] tp1, tq1, tp, tq, twice;
  reg        [35:0] texels6, measured;
  wire       [8:0]  log;                     // the depths' from 4 to 6, the texels' at 11
  log_steps #(.N(36)) logarithm (.clk(clk), .value(measured), .log(log));
  reg        [5:0]  top6;
  reg        [8:0]  area7;
  reg signed [11:0] depths7, rest8, lod12;
  reg               far5, far9;              // perspective, for as long as it's needed
  reg        [3:0]  level13;                 // without perspective, a color for every pixel
  wire       [5:0]  wanted = lod12 < 0 ? 6'd0 : lod12[9:4];
  always @(posedge clk) begin
    ub <= apart(u[31:16], u[15:0]); uc <= apart(u[47:32], u[15:0]);
    vb <= apart(v[31:16], v[15:0]); vc <= apart(v[47:32], v[15:0]);
    tp1 <= ub*vc; tq1 <= vb*uc; tp <= tp1; tq <= tq1;
    twice <= tp - tq;
    texels6 <= twice < 0 ? -{{2{twice[33]}}, twice} : {2'd0, twice};
    measured <= phase == 2'd0 ? texels6 : {20'd0, z[turn*16 +: 16]};
    top6 <= d_top;
    if (phase == 2'd0) begin far5 <= perspective; far9 <= far5; end
    if (phase == 2'd2) area7 <= {top6, d_after};
    if (phase != 2'd3) depths7 <= phase == 2'd0 ? {3'd0, log} : depths7 + $signed({3'd0, log});
    if (phase == 2'd3) begin
      rest8 <= far5 ? depths7 - $signed({3'd0, area7}) : -$signed({3'd0, area7[8:3], 3'd0});
      lod12 <= rest8 + $signed({3'd0, log[8:3], far9 ? log[2:0] : 3'd0});
    end
    level13 <= wanted > 6'd8 ? 4'd8 : wanted[3:0];
  end

  // ----------------------------------------------------------------- the queues
  // from here on, pixels are counted from the first one being drawn
  reg  [39:0] near_box;                      // at 2
  always @(posedge clk)
    near_box <= {box[39:30] - x_first, box[29:20] - x_first, box[19:10] - y_first, box[9:0] - y_first};
  wire [39:0]     o_box;
  wire [50:0]     o_ex, o_ey;
  wire [EW-1:0]   o_area;
  wire [275:0]    o_corners;
  wire [191:0]    o_uv;
  wire [2:0]      o_owns;
  wire [3*EW-1:0] o_e, o_bias;
  wire [40:0]     o_recip;
  wire [3:0]      o_level;
  wire [11:0]     o_lod;
  wire [71:0]     o_band, o_half;
  wire [98:0]     o_rband;
  wire [3*DW-1:0] o_dex, o_dey;
  wire            corners_quiet;
  sync_fifo #(.DW(40+102+EW+276), .LOG(4), .ROOM(2), .LATE(1)) q_corners (
    .clk(clk), .reset(reset), .push(here[2]), .pop(out_pop), .din({near_box, ex, ey, area, corners[371:216], corners[119:0]}),
    .head({o_box, o_ex, o_ey, o_area, o_corners}), .empty(), .quiet(corners_quiet), .nearly_full(full));
  sync_fifo #(.DW(192), .LOG(4), .LATE(1)) q_uv (
    .clk(clk), .reset(reset), .push(here[7]), .pop(out_pop), .din({pv7, pu7}), .head(o_uv), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(3+3*EW), .LOG(4), .LATE(1)) q_edges (
    .clk(clk), .reset(reset), .push(here[9]), .pop(out_pop), .din({owns9, e9}), .head({o_owns, o_e}), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(41+4+12), .LOG(4), .LATE(1)) q_area (
    .clk(clk), .reset(reset), .push(here[13]), .pop(out_pop), .din({recip, level13, lod12}), .head({o_recip, o_level, o_lod}),
    .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(144), .LOG(4), .LATE(1)) q_ramps (
    .clk(clk), .reset(reset), .push(here[21]), .pop(out_pop), .din({band20, half21}), .head({o_band, o_half}), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(99), .LOG(4), .LATE(1)) q_last (
    .clk(clk), .reset(reset), .push(here[29]), .pop(out_pop), .din(rband29), .head(o_rband), .empty(out_empty), .quiet(), .nearly_full());
  assign idle = front_idle && here[2:1] == 2'd0 && corners_quiet;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      assign o_dex[k*DW +: DW]  = -{o_ey[k*17 +: 17], 4'd0};
      assign o_dey[k*DW +: DW]  = {o_ex[k*17 +: 17], 4'd0};
      assign o_bias[k*EW +: EW] = soft_on ? {{(EW-24){1'b0}}, o_half[k*24 +: 24]} : o_owns[k] ? {EW{1'b0}} : {EW{1'b1}};
    end
  endgenerate
  assign out_data = {o_box, o_e, o_bias, o_dex, o_dey, o_area, o_recip, o_band, o_rband, o_level, o_lod,
                     o_corners[275:184], o_corners[183:120], o_uv, o_corners[119:0]};
endmodule
