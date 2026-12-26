// Tests one pixel against three edges, then steps to the next one.
// This is the starter circuit from the write-up. Its output was called
// "inside", which is a reserved word in SystemVerilog, so it is "covered" here.
module pixel_tester #(parameter W = 36) (
  input                 clk, load, step,
  input  signed [W-1:0] e0_in, e1_in, e2_in, // starting edge values
  input  signed [W-1:0] dx0, dx1, dx2,       // change per step
  output                covered
);
  reg signed [W-1:0] e0, e1, e2;
  always @(posedge clk)
    if (load) begin
      e0 <= e0_in; e1 <= e1_in; e2 <= e2_in;
    end else if (step) begin
      e0 <= e0 + dx0; e1 <= e1 + dx1; e2 <= e2 + dx2;
    end
  // the top bit is the sign: all three must be non-negative
  assign covered = ~(e0[W-1] | e1[W-1] | e2[W-1]);
endmodule
