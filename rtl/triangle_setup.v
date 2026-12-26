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
  input      [47:0]  in_u, in_v,    // {c, b, a}, texels, 4 fraction bits
  input      [1:0]   rate_log,      // coarser colors read smaller textures
  output             out_valid,
  input              out_ready,
  output     [BW-1:0] out_data,
  output             idle
);
  wire        back_idle, front_valid, front_idle;
  wire [47:0]  fx, fy;
  wire [215:0] fc;
  wire [50:0]  fex, fey;
  wire signed [EW-1:0] farea;
  wire [39:0]  fbox;
  triangle_front #(.EW(EW), .CW(216)) front (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget),
    .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(in_valid), .in_ready(in_ready), .in_x(in_x), .in_y(in_y), .in_corners({in_v, in_u, in_z, in_rgb}),
    .out_valid(front_valid), .out_ready(back_idle), .out_x(fx), .out_y(fy), .out_corners(fc),
    .out_ex(fex), .out_ey(fey), .out_area(farea), .out_box(fbox), .idle(front_idle));

  localparam S_IDLE = 4'd0, S_FROM = 4'd1, S_MUL = 4'd2, S_SUB = 4'd3, S_SQRT = 4'd4,
             S_LEN = 4'd5, S_BAND = 4'd6, S_DIV = 4'd7, S_WAIT = 4'd8, S_OUT = 4'd9, S_MOVE = 4'd10,
             S_ADD = 4'd11;
  reg [3:0] state;
  assign back_idle = state == S_IDLE;
  assign out_valid = state == S_OUT;
  assign idle      = back_idle && front_idle;

  reg [47:0]  x, y;
  reg [215:0] corners;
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
      reg signed [33:0]   p1, q1, p, q;           // the products get a clock to travel
      reg signed [EW-1:0] e;
      // A pixel exactly on a shared edge belongs to only one triangle.
      reg owns;

      // Soft edges: band = edge length * budget, the width of the ramp measured
      // in edge-value units.
      reg signed [33:0] xx1, yy1, xx, yy;
      reg        [35:0] len2;
      wire       [21:0] len;   // 1/256 pixel
      reg        [17:0] band_lo, band_hi;
      reg        [28:0] band_full;
      reg        [23:0] band, half;
      wire       [32:0] rband;
      always @(posedge clk) begin
        rx <= ox - xk;    ry <= oy - yk;          // S_FROM
        xx1 <= exk*exk;   yy1 <= eyk*eyk;
        xx <= xx1;        yy <= yy1;              // S_MUL
        owns <= eyk < 0 || (eyk == 0 && exk < 0);
        p1 <= exk*ry;     q1 <= eyk*rx;
        p  <= p1;         q  <= q1;               // S_MOVE
        len2 <= {2'd0, xx} + {2'd0, yy};
        e  <= {{2{p[33]}}, p} - {{2{q[33]}}, q};                              // S_SUB
        band_lo <= len[10:0] * budget; band_hi <= len[21:11] * budget;        // S_LEN
        band_full <= {11'd0, band_lo} + {band_hi, 11'd0};                     // S_ADD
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

  // How far to shrink the texture: half the difference between the bit lengths of
  // the triangle's area in texels and in pixels. This is ready long before the
  // dividers are.
  function [5:0] length(input [35:0] value);
    integer i;
    begin
      length = 6'd0;
      for (i = 0; i < 36; i = i + 1) if (value[i]) length = i[5:0] + 6'd1;
    end
  endfunction
  function signed [16:0] apart(input [15:0] a, input [15:0] b);
    apart = $signed({1'b0, a}) - $signed({1'b0, b});
  endfunction
  wire [47:0] u = corners[167:120], v = corners[215:168];
  reg signed [16:0] ub, uc, vb, vc;
  reg signed [33:0] tp1, tq1, tp, tq, twice;
  reg        [35:0] texels;
  reg        [5:0]  t_length, p_length;
  reg signed [6:0]  shrink;
  reg        [3:0]  level;
  wire       [5:0]  wanted = (shrink < 0 ? 6'd0 : {1'b0, shrink[5:1]}) + {4'd0, rate_log};
  always @(posedge clk) begin
    ub <= apart(u[31:16], u[15:0]); uc <= apart(u[47:32], u[15:0]);
    vb <= apart(v[31:16], v[15:0]); vc <= apart(v[47:32], v[15:0]);
    tp1 <= ub*vc; tq1 <= vb*uc; tp <= tp1; tq <= tq1;
    twice <= tp - tq;
    texels <= twice < 0 ? -{{2{twice[33]}}, twice} : {2'd0, twice};
    t_length <= length(texels); p_length <= length(area);
    shrink <= $signed({1'b0, t_length}) - $signed({1'b0, p_length});
    level <= wanted > 6'd8 ? 4'd8 : wanted[3:0];
  end

  // from here on, pixels are counted from the first one being drawn
  reg [39:0] near_box;
  always @(posedge clk)
    near_box <= {box[39:30] - x_first, box[29:20] - x_first, box[19:10] - y_first, box[9:0] - y_first};
  assign out_data = {near_box, e_flat, bias_flat, dex_flat, dey_flat,
                     area, recip, band_flat, rband_flat, level, corners};


  always @(posedge clk) begin
    if (back_idle) begin
      x <= fx; y <= fy; corners <= fc; ex <= fex; ey <= fey; area <= farea; box <= fbox;
    end
    if (reset) state <= S_IDLE;
    else case (state)
      S_IDLE: if (front_valid) state <= S_FROM;
      S_FROM: state <= S_MUL;
      S_MUL:  state <= S_MOVE;
      S_MOVE: state <= S_SUB;
      S_SUB:  state <= soft_on ? S_SQRT : S_WAIT;
      S_SQRT: if (sqrt_busy == 0) state <= S_LEN;
      S_LEN:  state <= S_ADD;
      S_ADD:  state <= S_BAND;
      S_BAND: state <= S_DIV;
      S_DIV:  state <= S_WAIT;
      S_WAIT: if (!recip_busy && div_busy == 0) state <= S_OUT;
      S_OUT:  if (out_ready) state <= S_IDLE;
      default: state <= S_IDLE;
    endcase
  end
endmodule
