// Turns three corners into everything the pixel lines need, one triangle every four clocks: about as fast as memory hands them over.
// In those four clocks the three edges take turns with one set of multipliers, and so do the two slopes of its depth.
//
//   clock  1  the triangle's numbers are in registers, for four clocks
//        2-9  an edge at a time: its value at the first pixel
//       2-13  how much nearer it gets for a pixel to the right, and for one down
//         10  1 / area
//
// What's ready goes straight into a queue. Each queue holds the same triangles, and the last one to get a triangle's numbers decides when it can leave.
module triangle_setup #(parameter EW = 36, parameter DW = 21, parameter LW = 10, parameter BW = 1) (
  input              clk, reset,
  input      [9:0]   x_first, x_last, y_first, y_last,    // the part of the picture being drawn. The firsts are multiples of 8
  input              in_valid,
  output             in_ready,
  input      [47:0]  in_x, in_y,    // {c, b, a}, 16 bits each, signed
  input      [47:0]  in_z,          // {c, b, a}, larger is nearer, never 0
  input      [71:0]  in_rgb,        // {c, b, a}
  input      [LW-1:0] in_look,      // passed along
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
  wire [LW+119:0] fc;
  wire [50:0]  fex, fey;
  wire signed [EW-1:0] farea;
  wire [39:0]  fbox;
  triangle_front #(.EW(EW), .CW(LW+120)) front (
    .clk(clk), .reset(reset), .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(in_valid), .in_ready(in_ready), .in_x(in_x), .in_y(in_y), .in_corners({in_look, in_z, in_rgb}),
    .out_valid(front_valid), .out_ready(phase == 2'd0 && !full), .out_x(fx), .out_y(fy), .out_corners(fc),
    .out_ex(fex), .out_ey(fey), .out_area(farea), .out_box(fbox), .idle(front_idle));

  // The number after a name is the clock in which it's first valid, counted from when a triangle came in.
  reg  [14:1]  here;                         // there is a triangle that came in this long ago
  reg  [47:0]  x, y;
  reg  [LW+119:0] corners;
  reg  [50:0]  ex, ey;
  reg  signed [EW-1:0] area;
  reg  [39:0]  box;
  always @(posedge clk) begin
    phase <= reset ? 2'd0 : phase + 2'd1;
    here  <= reset ? 14'd0 : {here[13:1], take};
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

  // ------------------------------------------------------------------ the slopes: right, then down
  //   256 * n / area, where n = (zb - za) * edge 2 + (zc - za) * edge 0, of y for right and of x for down
  // with 18 bits of both n and 1 / area, so that one multiplier will do. It's for the pixels right next to one whose depth is known exactly
  wire [47:0] z = corners[119:72];
  wire [15:0] z01 = z[15:0] > z[31:16] ? z[15:0] : z[31:16], z01_low = z[15:0] > z[31:16] ? z[31:16] : z[15:0];
  reg  [15:0] high2, low2;                   // the nearest corner, and the farthest
  wire        down_turn = turn != 2'd0;
  reg  signed [16:0] zb2, zc2, sa2, sb2;
  reg  signed [33:0] sp3, sq3, sp4, sq4;
  reg  signed [34:0] n5;
  reg         [35:0] n6;
  reg                down2, down3, down4, minus6, minus7, none7;
  wire [5:0]  n_top7, area_top2, area_top8;
  reg  [5:0]  n_top8;
  wire [16:0] n_rest8;
  wire [21:0] part8;                         // valid from 8 to 11
  reg  [35:0] product9, product10;
  reg  signed [7:0] by9, by10;
  reg  [35:0] shifted11;
  reg         more11;
  wire        minus11, none11;
  reg  [19:0] most12;
  reg         minus12;
  reg  signed [20:0] slope12;
  reg  [41:0] slopes14;                      // {down, right}
  leading_one #(.N(36), .F(17)) size (.clk(clk), .value(n6), .top(n_top7), .rest(n_rest8));
  delay #(.DW(6), .N(6)) hold_top (.clk(clk), .d(area_top2), .q(area_top8));
  delay #(.DW(2), .N(4)) hold_sign (.clk(clk), .d({minus7, none7}), .q({minus11, none11}));
  wire [40:0] recip;                         // valid from 10 to 13
  quick_recip divide (.clk(clk), .d(area), .top(area_top2), .part(part8), .q(recip));
  always @* begin
    most12 = more11 || shifted11[35:20] != 0 ? 20'hfffff : shifted11[19:0];
    minus12 = minus11;
  end
  always @(posedge clk) begin
    high2 <= z[47:32] > z01 ? z[47:32] : z01; low2 <= z[47:32] < z01_low ? z[47:32] : z01_low;
    zb2 <= {1'b0, z[31:16]} - {1'b0, z[15:0]}; zc2 <= {1'b0, z[47:32]} - {1'b0, z[15:0]};
    sa2 <= down_turn ? ex[50:34] : ey[50:34]; sb2 <= down_turn ? ex[16:0] : ey[16:0]; down2 <= down_turn;
    sp3 <= zb2*sa2; sq3 <= zc2*sb2; down3 <= down2;
    sp4 <= sp3; sq4 <= sq3; down4 <= down3;
    n5 <= down4 ? {sp4[33], sp4} + {sq4[33], sq4} : -{sp4[33], sp4} - {sq4[33], sq4};
    n6 <= {1'b0, n5[34] ? -n5 : n5}; minus6 <= n5[34];
    minus7 <= minus6; none7 <= n6 == 0;
    n_top8 <= n_top7;
    product9 <= {18'd0, 1'b1, n_rest8} * {18'd0, part8[21:4]}; by9 <= $signed({2'd0, area_top8}) - $signed({2'd0, n_top8}) + 8'sd26;
    product10 <= product9; by10 <= by9;
    shifted11 <= product10 >> by10[5:0]; more11 <= by10 <= 0;
    slope12 <= none11 ? 21'sd0 : minus12 ? -$signed({1'b0, most12}) : $signed({1'b0, most12});
    slopes14 <= {slope12, slopes14[41:21]};
  end

  // ----------------------------------------------------------------- the queues. From here on, pixels are counted from the first one being drawn
  reg  [39:0] near_box;                      // at 2
  always @(posedge clk) near_box <= {box[39:30] - x_first, box[29:20] - x_first, box[19:10] - y_first, box[9:0] - y_first};
  wire [39:0]     o_box;
  wire [50:0]     o_ex, o_ey;
  wire [EW-1:0]   o_area;
  wire [LW+119:0] o_corners;
  wire [31:0]     o_ends;
  wire [2:0]      o_owns;
  wire [3*EW-1:0] o_e, o_bias;
  wire [82:0]     o_late;
  wire [3*DW-1:0] o_dex, o_dey;
  wire            corners_quiet;
  reg  [40:0]     recip14;
  always @(posedge clk) recip14 <= recip;
  sync_fifo #(.DW(40+102+EW+LW+120+32), .LOG(4), .ROOM(2), .LATE(1)) q_corners (
    .clk(clk), .reset(reset), .push(here[2]), .pop(out_pop), .din({near_box, ex, ey, area, corners, high2, low2}),
    .head({o_box, o_ex, o_ey, o_area, o_corners, o_ends}), .empty(), .quiet(corners_quiet), .nearly_full(full));
  sync_fifo #(.DW(3+3*EW), .LOG(4), .LATE(1)) q_edges (
    .clk(clk), .reset(reset), .push(here[9]), .pop(out_pop), .din({owns9, e9}), .head({o_owns, o_e}), .empty(), .quiet(), .nearly_full());
  sync_fifo #(.DW(83), .LOG(4), .LATE(1)) q_late (
    .clk(clk), .reset(reset), .push(here[14]), .pop(out_pop), .din({recip14, slopes14}), .head(o_late), .empty(out_empty), .quiet(), .nearly_full());
  assign idle = front_idle && here[2:1] == 2'd0 && corners_quiet;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      assign o_dex[k*DW +: DW]  = -{o_ey[k*17 +: 17], 4'd0};
      assign o_dey[k*DW +: DW]  = {o_ex[k*17 +: 17], 4'd0};
      assign o_bias[k*EW +: EW] = o_owns[k] ? {EW{1'b0}} : {EW{1'b1}};
    end
  endgenerate
  assign out_data = {o_box, o_e, o_bias, o_dex, o_dey, o_area, o_late, o_ends, o_corners};
endmodule
