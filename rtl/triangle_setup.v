// Turns three corners into everything the pixel stages need.
//
// triangle_front takes a triangle every clock and drops the ones that face away
// or touch no pixel centre. The rest are worked on here one at a time, because
// the dividers make one bit per clock.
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
  // the part of the picture being drawn. x_first and y_first are multiples of 8.
  input      [9:0]   x_first, x_last, y_first, y_last,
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
  wire        back_idle, front_valid, front_idle;
  wire [47:0]  fx, fy;
  wire [119:0] fc;
  wire [50:0]  fex, fey;
  wire signed [EW-1:0] farea;
  wire [39:0]  fbox;
  triangle_front #(.EW(EW)) front (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget),
    .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(in_valid), .in_ready(in_ready), .in_x(in_x), .in_y(in_y), .in_corners({in_z, in_rgb}),
    .out_valid(front_valid), .out_ready(back_idle), .out_x(fx), .out_y(fy), .out_corners(fc),
    .out_ex(fex), .out_ey(fey), .out_area(farea), .out_box(fbox), .idle(front_idle));

  localparam S_IDLE = 4'd0, S_FROM = 4'd1, S_MUL = 4'd2, S_SUB = 4'd3, S_SQRT = 4'd4,
             S_LEN = 4'd5, S_BAND = 4'd6, S_DIV = 4'd7, S_WAIT = 4'd8, S_OUT = 4'd9;
  reg [3:0] state;
  assign back_idle = state == S_IDLE;
  assign out_valid = state == S_OUT;
  assign idle      = back_idle && front_idle;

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

  // from here on, pixels are counted from the first one being drawn
  reg [39:0] near_box;
  always @(posedge clk)
    near_box <= {box[39:30] - x_first, box[29:20] - x_first, box[19:10] - y_first, box[9:0] - y_first};
  assign out_data = {near_box, e_flat, bias_flat, dex_flat, dey_flat,
                     area, recip, band_flat, rband_flat, corners};

  always @(posedge clk) begin
    if (back_idle) begin
      x <= fx; y <= fy; corners <= fc; ex <= fex; ey <= fey; area <= farea; box <= fbox;
    end
    if (reset) state <= S_IDLE;
    else case (state)
      S_IDLE: if (front_valid) state <= S_FROM;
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
