// (2^31 - 1) / d, rounded down, 16 clocks later. The highest bit of d is set, so it fits 16 bits.
// One bit of the answer per clock, like long division on paper.
module recip16 (input clk, input [15:0] d, output [15:0] q);
  reg [15:0] dv [0:15], rest [0:15], quotient [0:15];
  genvar g;
  generate
    for (g = 0; g < 16; g = g + 1) begin : g_bit
      wire [15:0] d0, r0, q0;
      if (g == 0) begin : g_first
        assign d0 = d; assign r0 = 16'h7fff; assign q0 = 16'd0;
      end else begin : g_next
        assign d0 = dv[g-1]; assign r0 = rest[g-1]; assign q0 = quotient[g-1];
      end
      wire [16:0] wide = {r0, 1'b1};             // every bit still to come is a one
      wire [17:0] less = {1'b0, wide} - {2'd0, d0};
      always @(posedge clk) begin
        dv[g] <= d0; rest[g] <= less[17] ? wide[15:0] : less[15:0]; quotient[g] <= {q0[14:0], !less[17]};
      end
    end
  endgenerate
  assign q = quotient[15];
endmodule
