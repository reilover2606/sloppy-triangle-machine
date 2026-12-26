// Turns three corners into everything the pixel stages need.
//
// The front half is a pipeline that takes a triangle every clock and drops the
// ones that face away or touch no pixel centre. The back half works on one of
// the remaining triangles at a time, because its dividers make one bit per clock.
//
// Positions are pixels with 4 fraction bits, y down. A triangle faces the viewer
// when E(a,b,c) > 0. Edge 0 is a-b, edge 1 is b-c, edge 2 is c-a.
module triangle_setup #(
  parameter WIDTH = 360, parameter HEIGHT = 240,
  parameter EW = 36, parameter DW = 21,
  parameter BW = 1
) (
  input              clk, reset,
  input              soft_on,          // soft edges on
  input      [6:0]   budget,        // pixels, 4 fraction bits
  input              in_valid,
  output             in_ready,
  input      [47:0]  in_x, in_y,    // {c, b, a}, 16 bits each, signed
  input      [47:0]  in_z,          // {c, b, a}, larger is nearer, never 0
  input      [71:0]  in_rgb,        // {c, b, a}
  output             out_valid,
  input              out_ready,
  output     [BW-1:0] out_data,
  output             idle
);
  // ---------------------------------------------------------------- front half
  reg  v0, v1, v2, v3, v4;
  reg  dead4;                       // facing away, or touching nothing
  wire back_idle;
  wire go = !v4 || dead4 || back_idle;
  assign in_ready = go;

  // 0: the corners. Everything a later stage needs is carried along.
  reg [47:0]  fx0, fy0, fx1, fy1, fx2, fy2, fx3, fy3, fx4, fy4;
  reg [119:0] c0, c1, c2, c3, c4;   // {z, rgb}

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

  // 3: area, and the box trimmed to the picture
  localparam [31:0] XLAST = WIDTH-1, YLAST = HEIGHT-1;
  localparam signed [17:0] XMAX = XLAST[17:0], YMAX = YLAST[17:0];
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
      fx0 <= in_x; fy0 <= in_y; c0 <= {in_z, in_rgb};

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
      box3  <= {x_lo < 0 ? 10'd0 : x_lo[9:0], x_hi > XMAX ? XMAX[9:0] : x_hi[9:0],
                y_lo < 0 ? 10'd0 : y_lo[9:0], y_hi > YMAX ? YMAX[9:0] : y_hi[9:0]};
      empty3 <= x_lo > x_hi || y_lo > y_hi || x_hi < 0 || y_hi < 0 || x_lo > XMAX || y_lo > YMAX;
      fx3 <= fx2; fy3 <= fy2; c3 <= c2; ex3 <= ex2; ey3 <= ey2;

      dead4 <= area3 <= 0 || empty3;
      area4 <= area3; box4 <= box3;
      fx4 <= fx3; fy4 <= fy3; c4 <= c3; ex4 <= ex3; ey4 <= ey3;
    end
    if (reset) {v0, v1, v2, v3, v4} <= 5'd0;
    else if (go) {v0, v1, v2, v3, v4} <= {in_valid, v0, v1, v2, v3};
  end

  // ----------------------------------------------------------------- back half
  localparam S_IDLE = 4'd0, S_FROM = 4'd1, S_MUL = 4'd2, S_SUB = 4'd3, S_SQRT = 4'd4,
             S_LEN = 4'd5, S_BAND = 4'd6, S_DIV = 4'd7, S_WAIT = 4'd8, S_OUT = 4'd9;
  reg [3:0] state;
  assign back_idle = state == S_IDLE;
  assign out_valid = state == S_OUT;
  assign idle      = back_idle && !(v0 || v1 || v2 || v3 || v4);

  reg [47:0]  x, y;
  reg [119:0] corners;
  reg [50:0]  ex, ey;
  reg signed [EW-1:0] area;
  reg [39:0]  box;

  // centre of the first pixel of the first tile
  wire signed [16:0] ox = {3'd0, box[39:33], 7'd8};
  wire signed [16:0] oy = {3'd0, box[19:13], 7'd8};

  wire [40:0] recip;
  wire        recip_busy;
  serial_recip #(.N(40), .DW(EW)) area_div (
    .clk(clk), .reset(reset), .start(state == S_FROM),
    .divisor(area), .busy(recip_busy), .quotient(recip));

  wire [2:0] sqrt_busy, div_busy;
  wire [3*EW-1:0] e_flat, bias_flat;
  wire [3*DW-1:0] dex_flat, dey_flat;
  wire [71:0] band_flat;
  wire [98:0] rband_flat;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      wire signed [16:0] exk = ex[k*17 +: 17];
      wire signed [16:0] eyk = ey[k*17 +: 17];
      wire signed [15:0] xk  = x[k*16 +: 16];
      wire signed [15:0] yk  = y[k*16 +: 16];
      // the edge's value at that first pixel
      reg signed [16:0]   rx, ry;
      reg signed [33:0]   p, q;
      reg signed [EW-1:0] e;
      // A pixel exactly on a shared edge belongs to only one triangle.
      reg owns;

      // Soft edges: band = edge length * budget, the width of the ramp measured
      // in edge-value units.
      reg signed [33:0] xx, yy;
      reg        [35:0] len2;
      wire       [21:0] len;   // 1/256 pixel
      reg        [28:0] band_full;
      reg        [23:0] band, half;
      wire       [32:0] rband;
      always @(posedge clk) begin
        rx <= ox - xk;    ry <= oy - yk;          // S_FROM
        xx <= exk*exk;    yy <= eyk*eyk;
        owns <= eyk < 0 || (eyk == 0 && exk < 0);
        p  <= exk*ry;     q  <= eyk*rx;           // S_MUL
        len2 <= {2'd0, xx} + {2'd0, yy};
        e  <= {{2{p[33]}}, p} - {{2{q[33]}}, q};                              // S_SUB
        band_full <= len * budget;                // S_LEN
        band <= band_full[28:4] == 0 ? 24'd1 : band_full[27:4];   // S_BAND
        half <= (band + 24'd1) >> 1;              // S_DIV
      end
      serial_sqrt #(.N(22)) measure (
        .clk(clk), .reset(reset), .start(state == S_SUB && soft_on),
        .value({len2, 8'd0}), .busy(sqrt_busy[k]), .root(len));
      serial_recip #(.N(32), .DW(24)) band_div (
        .clk(clk), .reset(reset), .start(state == S_DIV),
        .divisor(band), .busy(div_busy[k]), .quotient(rband));

      assign e_flat[k*EW +: EW]    = e;
      assign dex_flat[k*DW +: DW]  = -{eyk, 4'd0};
      assign dey_flat[k*DW +: DW]  = {exk, 4'd0};
      assign bias_flat[k*EW +: EW] = soft_on ? {{(EW-24){1'b0}}, half} : owns ? {EW{1'b0}} : {EW{1'b1}};
      assign band_flat[k*24 +: 24]  = band;
      assign rband_flat[k*33 +: 33] = rband;
    end
  endgenerate

  assign out_data = {box, e_flat, bias_flat, dex_flat, dey_flat,
                     area, recip, band_flat, rband_flat, corners};

  always @(posedge clk) begin
    if (back_idle) begin
      x <= fx4; y <= fy4; corners <= c4; ex <= ex4; ey <= ey4; area <= area4; box <= box4;
    end
    if (reset) state <= S_IDLE;
    else case (state)
      S_IDLE: if (v4 && !dead4) state <= S_FROM;
      S_FROM: state <= S_MUL;
      S_MUL:  state <= S_SUB;
      S_SUB:  state <= soft_on ? S_SQRT : S_WAIT;
      S_SQRT: if (sqrt_busy == 0) state <= S_LEN;
      S_LEN:  state <= S_BAND;
      S_BAND: state <= S_DIV;
      S_DIV:  state <= S_WAIT;
      S_WAIT: if (!recip_busy && div_busy == 0) state <= S_OUT;
      S_OUT:  if (out_ready) state <= S_IDLE;
      default: state <= S_IDLE;
    endcase
  end
endmodule
