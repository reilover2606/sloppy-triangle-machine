// The first half of triangle setup: takes a triangle every clock, works out which way it faces and which pixels its
// bounding box holds, and drops the ones that face away or touch no pixel's centre.
//
// Positions are pixels with 4 fraction bits, y down. A triangle faces the viewer when E(a,b,c) > 0. Edge 0 is a-b, edge 1 is b-c, edge 2 is c-a.
module triangle_front #(parameter EW = 36, parameter CW = 120) (
  input               clk, reset,
  input      [2:0]    wobbly,             // how far corners may be off, see corner_snap
  input      [9:0]    x_first, x_last, y_first, y_last,   // the pixels that count
  input               in_valid,
  output              in_ready,
  input      [47:0]   in_x, in_y,         // {c, b, a}, 16 bits each, signed
  input               in_stays,
  input      [CW-1:0] in_corners,         // depth, color and so on, passed along
  output              out_valid,
  input               out_ready,
  output     [47:0]   out_x, out_y,
  output     [CW-1:0] out_corners,
  output     [50:0]   out_ex, out_ey,     // edge directions, three of 17 bits
  output signed [EW-1:0] out_area,
  output     [39:0]   out_box,            // {x0, x1, y0, y1}
  output              idle
);
  // The stages never stop. The survivors go into a queue at the end, and when that is nearly full, nothing more comes in.
  wire full, empty, quiet;
  reg  vs, v0, v1, v2, v3, v4;
  reg  dead4;
  assign in_ready = !full;
  reg  [47:0] x_s, y_s;                // as they came
  reg         stays_s;
  wire [47:0] x0, y0;
  reg  [CW-1:0] corners_s, corners0;
  corner_snap snap (.clk(clk), .wobbly(wobbly), .stays(stays_s), .in({y_s, x_s}), .out({y0, x0}));
  wire [CW+95:0] corners4;
  delay #(.DW(CW+96), .N(4)) along (.clk(clk), .d({corners0, y0, x0}), .q(corners4));

  function signed [15:0] min3(input signed [15:0] a, input signed [15:0] b, input signed [15:0] c);
    min3 = (a < b) ? ((a < c) ? a : c) : ((b < c) ? b : c);
  endfunction
  function signed [15:0] max3(input signed [15:0] a, input signed [15:0] b, input signed [15:0] c);
    max3 = (a > b) ? ((a > c) ? a : c) : ((b > c) ? b : c);
  endfunction
  function signed [16:0] minus(input signed [15:0] a, input signed [15:0] b);
    minus = a - b;
  endfunction
  // 1: edge directions, bounding box in 1/16 pixels. 2: the two halves of the area, bounding box in whole pixels
  // 3: area, and the box trimmed to the pixels that count
  reg signed [15:0] x_min, x_max, y_min, y_max;
  reg [50:0] ex1, ey1, ex2, ey2, ex3, ey3, ex4, ey4;
  reg signed [33:0] area_p, area_q;
  reg signed [17:0] x_lo, x_hi, y_lo, y_hi;
  wire signed [17:0] xf = {8'd0, x_first}, xl = {8'd0, x_last}, yf = {8'd0, y_first}, yl = {8'd0, y_last};
  reg signed [EW-1:0] area3, area4;
  reg [39:0] box3, box4;
  reg        empty3;
  // the two edges that meet at corner a
  wire signed [16:0] cax = ex1[34 +: 17], cay = ey1[34 +: 17], abx = ex1[0 +: 17], aby = ey1[0 +: 17];
  wire signed [17:0] xmin_x = {{2{x_min[15]}}, x_min}, xmax_x = {{2{x_max[15]}}, x_max}, ymin_x = {{2{y_min[15]}}, y_min}, ymax_x = {{2{y_max[15]}}, y_max};
  integer n;
  always @(posedge clk) begin
    x_s <= in_x; y_s <= in_y; stays_s <= in_stays; corners_s <= in_corners; corners0 <= corners_s;
    x_min <= min3(x0[15:0], x0[31:16], x0[47:32]); x_max <= max3(x0[15:0], x0[31:16], x0[47:32]);
    y_min <= min3(y0[15:0], y0[31:16], y0[47:32]); y_max <= max3(y0[15:0], y0[31:16], y0[47:32]);
    for (n = 0; n < 3; n = n + 1) begin
      ex1[n*17 +: 17] <= minus(x0[((n+1)%3)*16 +: 16], x0[n*16 +: 16]);
      ey1[n*17 +: 17] <= minus(y0[((n+1)%3)*16 +: 16], y0[n*16 +: 16]);
    end
    area_p <= aby*cax; area_q <= abx*cay;
    x_lo <= (xmin_x + 18'sd7) >>> 4; x_hi <= (xmax_x - 18'sd8) >>> 4;
    y_lo <= (ymin_x + 18'sd7) >>> 4; y_hi <= (ymax_x - 18'sd8) >>> 4;
    ex2 <= ex1; ey2 <= ey1;
    area3 <= {{2{area_p[33]}}, area_p} - {{2{area_q[33]}}, area_q};
    box3  <= {x_lo < xf ? x_first : x_lo[9:0], x_hi > xl ? x_last : x_hi[9:0], y_lo < yf ? y_first : y_lo[9:0], y_hi > yl ? y_last : y_hi[9:0]};
    empty3 <= x_lo > x_hi || y_lo > y_hi || x_hi < xf || y_hi < yf || x_lo > xl || y_lo > yl;
    ex3 <= ex2; ey3 <= ey2;
    dead4 <= area3 <= 0 || empty3;
    area4 <= area3; box4 <= box3; ex4 <= ex3; ey4 <= ey3;
    {vs, v0, v1, v2, v3, v4} <= reset ? 6'd0 : {in_valid && in_ready, vs, v0, v1, v2, v3};
  end
  // up to 7 more can arrive after in_ready goes low
  sync_fifo #(.DW(CW+96+102+EW+40), .LOG(4), .ROOM(8)) way_out (
    .clk(clk), .reset(reset), .push(v4 && !dead4), .pop(out_valid && out_ready),
    .din({corners4, ex4, ey4, area4, box4}), .head({out_corners, out_y, out_x, out_ex, out_ey, out_area, out_box}),
    .empty(empty), .quiet(quiet), .nearly_full(full));
  assign out_valid = !empty;
  assign idle      = quiet && !(vs || v0 || v1 || v2 || v3 || v4);
endmodule
