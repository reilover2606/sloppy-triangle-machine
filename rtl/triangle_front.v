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
  input      [9:0]   x_first, x_last, y_first, y_last,   // the pixels that count
  input              in_valid,
  output             in_ready,
  input      [47:0]  in_x, in_y,    // {c, b, a}, 16 bits each, signed
  input      [CW-1:0] in_corners,    // depth, color and so on, passed along
  // dead triangles leave by themselves, the others when out_ready is high
  output             out_valid,
  input              out_ready,
  output     [47:0]  out_x, out_y,
  output     [CW-1:0] out_corners,
  output     [50:0]  out_ex, out_ey,     // edge directions, three of 17 bits
  output signed [EW-1:0] out_area,
  output     [39:0]  out_box,            // {x0, x1, y0, y1}
  output             idle
);
  reg  v1, v2, v3, v4;
  reg  dead4;                       // facing away, or touching nothing
  wire go = !v4 || dead4 || out_ready;

  // 0: the corners, in a short queue. When the pipeline stops, only the queue
  // notices; in_ready follows from its register, so the stop doesn't ripple back
  // through everything before this in the same clock.
  wire          full, empty0, quiet0;
  wire [47:0]   fx0, fy0;
  wire [CW-1:0] c0;
  wire          v0 = !empty0;
  assign in_ready = !full;
  sync_fifo #(.DW(CW+96), .LOG(2), .ROOM(1)) entrance (
    .clk(clk), .reset(reset), .push(in_valid && in_ready), .pop(v0 && go),
    .din({in_corners, in_y, in_x}), .head({c0, fy0, fx0}), .empty(empty0), .quiet(quiet0), .nearly_full(full));

  // Everything a later stage needs is carried along.
  reg [47:0]  fx1, fy1, fx2, fy2, fx3, fy3, fx4, fy4;
  reg [CW-1:0] c1, c2, c3, c4;   // {z, rgb}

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
    if (go) begin
      x_min <= min3(fx0[15:0], fx0[31:16], fx0[47:32]); x_max <= max3(fx0[15:0], fx0[31:16], fx0[47:32]);
      y_min <= min3(fy0[15:0], fy0[31:16], fy0[47:32]); y_max <= max3(fy0[15:0], fy0[31:16], fy0[47:32]);
      for (n = 0; n < 3; n = n + 1) begin
        ex1[n*17 +: 17] <= minus(fx0[((n+1)%3)*16 +: 16], fx0[n*16 +: 16]);
        ey1[n*17 +: 17] <= minus(fy0[((n+1)%3)*16 +: 16], fy0[n*16 +: 16]);
      end
      fx1 <= fx0; fy1 <= fy0; c1 <= c0;

      area_p <= aby*cax; area_q <= abx*cay;
      x_lo <= (xmin_x + grow_lo) >>> 4; x_hi <= (xmax_x + grow_hi) >>> 4;
      y_lo <= (ymin_x + grow_lo) >>> 4; y_hi <= (ymax_x + grow_hi) >>> 4;
      fx2 <= fx1; fy2 <= fy1; c2 <= c1; ex2 <= ex1; ey2 <= ey1;

      area3 <= {{2{area_p[33]}}, area_p} - {{2{area_q[33]}}, area_q};
      box3  <= {x_lo < xf ? x_first : x_lo[9:0], x_hi > xl ? x_last : x_hi[9:0],
                y_lo < yf ? y_first : y_lo[9:0], y_hi > yl ? y_last : y_hi[9:0]};
      empty3 <= x_lo > x_hi || y_lo > y_hi || x_hi < xf || y_hi < yf || x_lo > xl || y_lo > yl;
      fx3 <= fx2; fy3 <= fy2; c3 <= c2; ex3 <= ex2; ey3 <= ey2;

      dead4 <= area3 <= 0 || empty3;
      area4 <= area3; box4 <= box3;
      fx4 <= fx3; fy4 <= fy3; c4 <= c3; ex4 <= ex3; ey4 <= ey3;
    end
    if (reset) {v1, v2, v3, v4} <= 4'd0;
    else if (go) {v1, v2, v3, v4} <= {v0, v1, v2, v3};
  end

  assign out_valid   = v4 && !dead4;
  assign out_x       = fx4;
  assign out_y       = fy4;
  assign out_corners = c4;
  assign out_ex      = ex4;
  assign out_ey      = ey4;
  assign out_area    = area4;
  assign out_box     = box4;
  assign idle        = !(!quiet0 || v1 || v2 || v3 || v4);
endmodule
