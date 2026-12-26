// Two 16-bit quotients with the same divisor, one pair per clock, 16 clocks later.
// Both quotients are known to fit.
module perspective_divide (
  input              clk, reset,
  input              in_valid,
  input      [47:0]  in_u, in_v,
  input      [31:0]  in_d,
  output             out_valid,
  output     [15:0]  out_u, out_v
);
  // One bit of the answer per stage, like long division on paper. The numerator's
  // low bits leave at the top as the answer's bits come in at the bottom.
  reg [15:0] v;
  reg [31:0] d  [0:15];
  reg [31:0] ru [0:15], rv [0:15];
  reg [15:0] qu [0:15], qv [0:15];
  always @(posedge clk) v <= reset ? 16'd0 : {v[14:0], in_valid};
  genvar g;
  generate
    for (g = 0; g < 16; g = g + 1) begin : g_bit
      wire [31:0] d0, ru0, rv0;
      wire [15:0] qu0, qv0;
      if (g == 0) begin : g_first
        assign d0 = in_d; assign {ru0, qu0} = in_u; assign {rv0, qv0} = in_v;
      end else begin : g_next
        assign d0 = d[g-1]; assign ru0 = ru[g-1]; assign rv0 = rv[g-1]; assign qu0 = qu[g-1]; assign qv0 = qv[g-1];
      end
      wire [32:0] wide_u = {ru0, qu0[15]}, wide_v = {rv0, qv0[15]};
      wire [33:0] less_u = {1'b0, wide_u} - {2'd0, d0}, less_v = {1'b0, wide_v} - {2'd0, d0};
      always @(posedge clk) begin
        d[g]  <= d0;
        ru[g] <= less_u[33] ? wide_u[31:0] : less_u[31:0]; qu[g] <= {qu0[14:0], !less_u[33]};
        rv[g] <= less_v[33] ? wide_v[31:0] : less_v[31:0]; qv[g] <= {qv0[14:0], !less_v[33]};
      end
    end
  endgenerate
  assign out_valid = v[15];
  assign out_u = qu[15];
  assign out_v = qv[15];
endmodule
