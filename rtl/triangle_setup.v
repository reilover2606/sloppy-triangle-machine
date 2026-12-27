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
  input      [39:0]  in_tex,        // see texture_unit
  input      [67:0]  in_light,      // see light_unit
  input      [1:0]   rate_log,      // coarser colors read smaller textures
  output             out_valid,
  input              out_ready,
  output     [BW-1:0] out_data,
  output             idle
);
  wire        back_idle, front_valid, front_idle;
  wire [47:0]  fx, fy;
  wire [323:0] fc;
  wire [50:0]  fex, fey;
  wire signed [EW-1:0] farea;
  wire [39:0]  fbox;
  triangle_front #(.EW(EW), .CW(324)) front (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget),
    .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(in_valid), .in_ready(in_ready), .in_x(in_x), .in_y(in_y), .in_corners({in_light, in_tex, in_v, in_u, in_z, in_rgb}),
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
  reg [323:0] corners;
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

  // What the pixel stages need for textures. This is ready long before the dividers
  // are, so one multiplier and one logarithm take the corners in turn.
  //
  // Far from the viewer, equal steps on screen are larger steps on the texture. What
  // does change evenly on screen is u*z and z, so those are what's blended, and each
  // pixel divides one by the other. Triangles that don't ask for this blend u itself.
  function signed [16:0] apart(input [15:0] a, input [15:0] b);
    apart = $signed({1'b0, a}) - $signed({1'b0, b});
  endfunction
  wire [47:0] z = corners[119:72], u = corners[167:120], v = corners[215:168];
  wire        perspective = corners[248], fine = corners[250];
  reg  [5:0]  step;                          // clocks since this triangle came in
  reg  [47:0] left_z, left_u, left_v;        // corners still to multiply, next one lowest
  reg  [15:0] times_a, times_b;
  reg  [31:0] product1, product;             // the product gets a clock to travel
  reg  [95:0] pu, pv;
  always @(posedge clk) begin
    step <= back_idle ? 6'd0 : step == 6'd63 ? step : step + 6'd1;
    if (step == 6'd0) begin left_z <= z; left_u <= u; left_v <= v; end
    else begin
      left_z <= {left_z[15:0], left_z[47:16]};                 // round twice
      left_u <= {left_v[15:0], left_u[47:16]}; left_v <= {16'd0, left_v[47:16]};
    end
    times_a  <= left_u[15:0]; times_b <= perspective ? left_z[15:0] : 16'd1;
    product1 <= times_a * times_b;
    product  <= product1;
    if (step >= 6'd4 && step <= 6'd9) {pv, pu} <= {product, pv, pu[95:32]};
  end

  // How far to shrink the texture: half the difference between the logarithms of
  // the triangle's area in texels and in pixels. With perspective it differs from
  // pixel to pixel, by the cube of z: this adds up the parts that don't.
  reg signed [16:0] ub, uc, vb, vc;
  reg signed [33:0] tp1, tq1, tp, tq, twice;
  reg        [35:0] texels, measured;
  wire       [8:0]  log;
  log_steps #(.N(36)) logarithm (.clk(clk), .value(measured), .log(log));
  wire       [11:0] part = {3'd0, log[8:3], perspective ? log[2:0] : 3'd0};
  reg signed [11:0] lod;
  reg        [3:0]  level;                   // without perspective
  wire       [5:0]  wanted = (lod < 0 ? 6'd0 : lod[9:4]) + {4'd0, fine ? 2'd0 : rate_log};
  always @(posedge clk) begin
    ub <= apart(u[31:16], u[15:0]); uc <= apart(u[47:32], u[15:0]);
    vb <= apart(v[31:16], v[15:0]); vc <= apart(v[47:32], v[15:0]);
    tp1 <= ub*vc; tq1 <= vb*uc; tp <= tp1; tq <= tq1;
    twice <= tp - tq;
    texels <= twice < 0 ? -{{2{twice[33]}}, twice} : {2'd0, twice};
    case (step)
      6'd8:    measured <= texels;
      6'd9:    measured <= area;
      6'd10:   measured <= {20'd0, z[15:0]};
      6'd11:   measured <= {20'd0, z[31:16]};
      default: measured <= {20'd0, z[47:32]};
    endcase
    case (step)                              // each logarithm three clocks later
      6'd11:   lod <= $signed(part);
      6'd12:   lod <= lod - $signed(part);
      6'd13, 6'd14, 6'd15: if (perspective) lod <= lod + $signed(part);
      default: ;
    endcase
    level <= wanted > 6'd8 ? 4'd8 : wanted[3:0];
  end

  // from here on, pixels are counted from the first one being drawn
  reg [39:0] near_box;
  always @(posedge clk)
    near_box <= {box[39:30] - x_first, box[29:20] - x_first, box[19:10] - y_first, box[9:0] - y_first};
  assign out_data = {near_box, e_flat, bias_flat, dex_flat, dey_flat,
                     area, recip, band_flat, rband_flat, level, lod, corners[323:256], corners[255:216], pv, pu, corners[119:0]};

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
