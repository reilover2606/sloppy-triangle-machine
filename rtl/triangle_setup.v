// Turns three corners into everything the pixel stages need. Triangles that face
// away or touch no pixel centre are dropped after three clocks; the rest wait for
// a one-bit-per-clock divider.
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
  localparam S_IDLE = 3'd0, S_AREA = 3'd1, S_CULL = 3'd2, S_WAIT = 3'd3,
             S_SQRT = 3'd4, S_DIV = 3'd5, S_OUT = 3'd6;
  reg [2:0] state;
  assign in_ready  = state == S_IDLE;
  assign idle      = state == S_IDLE;
  assign out_valid = state == S_OUT;

  reg signed [15:0] x [0:2];
  reg signed [15:0] y [0:2];
  reg [47:0] z;
  reg [71:0] rgb;
  reg signed [EW-1:0] area;

  // bounding box, in whole pixels
  function signed [15:0] min3(input signed [15:0] a, input signed [15:0] b, input signed [15:0] c);
    min3 = (a < b) ? ((a < c) ? a : c) : ((b < c) ? b : c);
  endfunction
  function signed [15:0] max3(input signed [15:0] a, input signed [15:0] b, input signed [15:0] c);
    max3 = (a > b) ? ((a > c) ? a : c) : ((b > c) ? b : c);
  endfunction
  reg signed [15:0] x_min, x_max, y_min, y_max;
  reg [9:0] x0, x1, y0, y1;
  reg       empty_box;
  wire      culled = area <= 0 || empty_box;
  localparam [31:0] XLAST = WIDTH-1, YLAST = HEIGHT-1;
  localparam signed [17:0] XMAX = XLAST[17:0], YMAX = YLAST[17:0];
  wire signed [17:0] pad  = soft_on ? $signed({11'd0, budget} + 18'd1) >>> 1 : 18'sd0;
  // ($signed matters: a bare {...} would make these shifts unsigned)
  wire signed [17:0] x_lo = ($signed({{2{x_min[15]}}, x_min}) - pad + 18'sd7) >>> 4;
  wire signed [17:0] y_lo = ($signed({{2{y_min[15]}}, y_min}) - pad + 18'sd7) >>> 4;
  wire signed [17:0] x_hi = ($signed({{2{x_max[15]}}, x_max}) + pad - 18'sd8) >>> 4;
  wire signed [17:0] y_hi = ($signed({{2{y_max[15]}}, y_max}) + pad - 18'sd8) >>> 4;
  // edge directions
  wire signed [16:0] ex [0:2];
  wire signed [16:0] ey [0:2];
  assign ex[0] = x[1] - x[0];  assign ey[0] = y[1] - y[0];
  assign ex[1] = x[2] - x[1];  assign ey[1] = y[2] - y[1];
  assign ex[2] = x[0] - x[2];  assign ey[2] = y[0] - y[2];
  wire signed [16:0] acx = x[2] - x[0];
  wire signed [16:0] acy = y[2] - y[0];

  // centre of the first pixel of the first tile
  wire signed [16:0] ox = {3'd0, x0[9:3], 7'd8};
  wire signed [16:0] oy = {3'd0, y0[9:3], 7'd8};

  wire [40:0] recip;
  wire        recip_busy;
  serial_recip #(.N(40), .DW(EW)) area_div (
    .clk(clk), .reset(reset), .start(state == S_CULL && !culled),
    .divisor(area), .busy(recip_busy), .quotient(recip));

  wire [2:0] sqrt_busy, div_busy;
  wire [3*EW-1:0] e_flat, bias_flat;
  wire [3*DW-1:0] dex_flat, dey_flat;
  wire [71:0] band_flat;
  wire [98:0] rband_flat;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      wire signed [16:0] rx = ox - x[k];
      wire signed [16:0] ry = oy - y[k];
      wire signed [EW-1:0] e = ex[k]*ry - ey[k]*rx;
      wire signed [DW-1:0] dey_k = {ex[k], 4'd0};
      wire signed [DW-1:0] dex_k = -{ey[k], 4'd0};
      // A pixel exactly on a shared edge belongs to only one triangle.
      wire owns = ey[k] < 0 || (ey[k] == 0 && ex[k] < 0);

      // Soft edges: band = edge length * budget, the width of the ramp measured
      // in edge-value units.
      wire [21:0] len;   // 1/256 pixel
      wire signed [35:0] len2 = ex[k]*ex[k] + ey[k]*ey[k];
      serial_sqrt #(.N(22)) measure (
        .clk(clk), .reset(reset), .start(state == S_CULL && !culled && soft_on),
        .value({len2, 8'd0}), .busy(sqrt_busy[k]), .root(len));
      wire [28:0] band_full = len * budget;
      wire [23:0] band = (band_full[28:4] == 0) ? 24'd1 : band_full[27:4];
      wire [32:0] rband;
      serial_recip #(.N(32), .DW(24)) band_div (
        .clk(clk), .reset(reset), .start(state == S_SQRT && sqrt_busy == 0),
        .divisor(band), .busy(div_busy[k]), .quotient(rband));

      wire [23:0] half = (band + 24'd1) >> 1;
      assign e_flat[k*EW +: EW]    = e;
      assign dex_flat[k*DW +: DW]  = dex_k;
      assign dey_flat[k*DW +: DW]  = dey_k;
      assign bias_flat[k*EW +: EW] = soft_on ? {{(EW-24){1'b0}}, half} : owns ? {EW{1'b0}} : {EW{1'b1}};
      assign band_flat[k*24 +: 24]  = band;
      assign rband_flat[k*33 +: 33] = rband;
    end
  endgenerate

  assign out_data = {x0, x1, y0, y1, e_flat, bias_flat, dex_flat, dey_flat,
                     area, recip, band_flat, rband_flat, z, rgb};

  integer n;
  always @(posedge clk)
    if (reset) state <= S_IDLE;
    else case (state)
      S_IDLE: if (in_valid) begin
        for (n = 0; n < 3; n = n + 1) begin
          x[n] <= in_x[n*16 +: 16]; y[n] <= in_y[n*16 +: 16];
        end
        z <= in_z; rgb <= in_rgb;
        x_min <= min3(in_x[15:0], in_x[31:16], in_x[47:32]);
        x_max <= max3(in_x[15:0], in_x[31:16], in_x[47:32]);
        y_min <= min3(in_y[15:0], in_y[31:16], in_y[47:32]);
        y_max <= max3(in_y[15:0], in_y[31:16], in_y[47:32]);
        state <= S_AREA;
      end
      S_AREA: begin
        area <= ex[0]*acy - ey[0]*acx;
        x0 <= x_lo < 0 ? 10'd0 : x_lo[9:0];
        y0 <= y_lo < 0 ? 10'd0 : y_lo[9:0];
        x1 <= x_hi > XMAX ? XMAX[9:0] : x_hi[9:0];
        y1 <= y_hi > YMAX ? YMAX[9:0] : y_hi[9:0];
        empty_box <= x_lo > x_hi || y_lo > y_hi || x_hi < 0 || y_hi < 0 || x_lo > XMAX || y_lo > YMAX;
        state <= S_CULL;
      end
      S_CULL: state <= culled ? S_IDLE : soft_on ? S_SQRT : S_WAIT;
      S_SQRT: if (sqrt_busy == 0) state <= S_DIV;
      S_DIV:  state <= S_WAIT;
      S_WAIT: if (!recip_busy && div_busy == 0) state <= S_OUT;
      S_OUT:  if (out_ready) state <= S_IDLE;
      default: state <= S_IDLE;
    endcase
endmodule
