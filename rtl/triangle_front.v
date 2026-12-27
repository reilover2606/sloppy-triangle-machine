// The first half of triangle setup: a pipeline that takes a triangle every clock,
// works out which way it faces and which pixels its bounding box holds, and
// marks the ones that face away or touch no pixel centre as dead.
//
// Positions are pixels with 4 fraction bits, y down. A triangle faces the viewer
// when E(a,b,c) > 0. Edge 0 is a-b, edge 1 is b-c, edge 2 is c-a.
module triangle_front #(parameter EW = 36, parameter CW = 120) (
  input              clk, reset,
  input              soft_on,       // soft edges on
  input      [6:0]   budget,        // pixels, 4 fraction bits
  input      [11:0]  sway,          // see wobble
  input      [9:0]   x_first, x_last, y_first, y_last,   // the pixels that count
  input              in_valid,
  output             in_ready,
  input      [47:0]  in_x, in_y,    // {c, b, a}, 16 bits each, signed
  input      [CW-1:0] in_corners,    // depth, color and so on, passed along
  output             out_valid,
  input              out_ready,
  output     [47:0]  out_x, out_y,
  output     [CW-1:0] out_corners,
  output     [50:0]  out_ex, out_ey,     // edge directions, three of 17 bits
  output signed [EW-1:0] out_area,
  output     [39:0]  out_box,            // {x0, x1, y0, y1}
  output             idle
);
  // The stages never stop. The survivors go into a queue at the end, and when that is
  // nearly full, nothing more comes in. So no signal has to stop all of them at once.
  reg  v1, v2, v3, v4;
  reg  dead4;                       // facing away, or touching nothing
  wire full, empty, quiet;
  wire enter = in_valid && in_ready;
  reg  v0;
  reg  [4:0] coming;                // on the way to v0
  assign in_ready = !full;

  // The corners wait in a small memory. The positions are read two clocks later, by
  // which time new settings have arrived too, and wobble. All of it is read for the last stage.
  // Triangles stay in order, so counting is enough to find them.
  reg  [CW-1:0]  kept [0:15];
  reg  [95:0]    places [0:15], moved [0:15];
  reg  [3:0]     n_in, n_from, n_moved, n_out;
  reg  [CW+95:0] corners4;          // {corners, y, x}
  reg  [47:0]    fx, fy;
  wire [47:0]    fx0, fy0;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_corner
      wobble shift (.clk(clk), .how(sway), .x(fx[k*16 +: 16]), .y(fy[k*16 +: 16]), .out_x(fx0[k*16 +: 16]), .out_y(fy0[k*16 +: 16]));
    end
  endgenerate

  // 1: edge directions, bounding box in 1/16 pixels
  function signed [15:0] min3(input signed [15:0] a, input signed [15:0] b, input signed [15:0] c);
    min3 = (a < b) ? ((a < c) ? a : c) : ((b < c) ? b : c);
  endfunction
  function signed [15:0] max3(input signed [15:0] a, input signed [15:0] b, input signed [15:0] c);
    max3 = (a > b) ? ((a > c) ? a : c) : ((b > c) ? b : c);
  endfunction
  function signed [16:0] minus(input signed [15:0] a, input signed [15:0] b);
    minus = a - b;
  endfunction
  reg signed [15:0] x_min, x_max, y_min, y_max;
  reg [50:0] ex1, ey1, ex2, ey2, ex3, ey3, ex4, ey4;   // three of 17 bits

  // 2: the two halves of the area, bounding box in whole pixels
  reg signed [17:0] grow_lo, grow_hi;                  // soft edges reach further out
  reg signed [33:0] area_p, area_q;
  reg signed [17:0] x_lo, x_hi, y_lo, y_hi;
  wire signed [17:0] pad = soft_on ? $signed({11'd0, budget} + 18'd1) >>> 1 : 18'sd0;

  // 3: area, and the box trimmed to the pixels that count
  wire signed [17:0] xf = {8'd0, x_first}, xl = {8'd0, x_last};
  wire signed [17:0] yf = {8'd0, y_first}, yl = {8'd0, y_last};
  reg signed [EW-1:0] area3, area4;
  reg [39:0] box3, box4;                               // {x0, x1, y0, y1}
  reg        empty3;

  // the two edges that meet at corner a, for the area
  wire signed [16:0] cax = ex1[34 +: 17];
  wire signed [16:0] cay = ey1[34 +: 17];
  wire signed [16:0] abx = ex1[0 +: 17];
  wire signed [16:0] aby = ey1[0 +: 17];
  wire signed [17:0] xmin_x = {{2{x_min[15]}}, x_min}, xmax_x = {{2{x_max[15]}}, x_max};
  wire signed [17:0] ymin_x = {{2{y_min[15]}}, y_min}, ymax_x = {{2{y_max[15]}}, y_max};

  integer n;
  always @(posedge clk) begin
    grow_lo <= 18'sd7 - pad; grow_hi <= pad - 18'sd8;
    x_min <= min3(fx0[15:0], fx0[31:16], fx0[47:32]); x_max <= max3(fx0[15:0], fx0[31:16], fx0[47:32]);
    y_min <= min3(fy0[15:0], fy0[31:16], fy0[47:32]); y_max <= max3(fy0[15:0], fy0[31:16], fy0[47:32]);
    for (n = 0; n < 3; n = n + 1) begin
      ex1[n*17 +: 17] <= minus(fx0[((n+1)%3)*16 +: 16], fx0[n*16 +: 16]);
      ey1[n*17 +: 17] <= minus(fy0[((n+1)%3)*16 +: 16], fy0[n*16 +: 16]);
    end

    area_p <= aby*cax; area_q <= abx*cay;
    x_lo <= (xmin_x + grow_lo) >>> 4; x_hi <= (xmax_x + grow_hi) >>> 4;
    y_lo <= (ymin_x + grow_lo) >>> 4; y_hi <= (ymax_x + grow_hi) >>> 4;
    ex2 <= ex1; ey2 <= ey1;

    area3 <= {{2{area_p[33]}}, area_p} - {{2{area_q[33]}}, area_q};
    box3  <= {x_lo < xf ? x_first : x_lo[9:0], x_hi > xl ? x_last : x_hi[9:0],
              y_lo < yf ? y_first : y_lo[9:0], y_hi > yl ? y_last : y_hi[9:0]};
    empty3 <= x_lo > x_hi || y_lo > y_hi || x_hi < xf || y_hi < yf || x_lo > xl || y_lo > yl;
    ex3 <= ex2; ey3 <= ey2;

    dead4 <= area3 <= 0 || empty3;
    area4 <= area3; box4 <= box3;
    ex4 <= ex3; ey4 <= ey3;

    if (enter) begin kept[n_in] <= in_corners; places[n_in] <= {in_y, in_x}; end
    {fy, fx} <= places[n_from];
    if (v0) moved[n_moved] <= {fy0, fx0};
    corners4 <= {kept[n_out], moved[n_out]};
    if (reset) begin
      {coming, v0, v1, v2, v3, v4} <= 10'd0; n_in <= 4'd0; n_from <= 4'd0; n_moved <= 4'd0; n_out <= 4'd0;
    end else begin
      {coming, v0, v1, v2, v3, v4} <= {enter, coming, v0, v1, v2, v3};
      if (enter)     n_in    <= n_in + 4'd1;
      if (coming[4]) n_from  <= n_from + 4'd1;
      if (v0)        n_moved <= n_moved + 4'd1;
      if (v3)        n_out   <= n_out + 4'd1;
    end
  end

  // up to 12 more can arrive after in_ready goes low
  sync_fifo #(.DW(CW+96+102+EW+40), .LOG(4), .ROOM(13)) way_out (
    .clk(clk), .reset(reset), .push(v4 && !dead4), .pop(out_valid && out_ready),
    .din({corners4, ex4, ey4, area4, box4}), .head({out_corners, out_y, out_x, out_ex, out_ey, out_area, out_box}),
    .empty(empty), .quiet(quiet), .nearly_full(full));
  assign out_valid = !empty;
  assign idle      = quiet && !(coming != 0 || v0 || v1 || v2 || v3 || v4);
endmodule
