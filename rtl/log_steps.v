// The logarithm of a whole number in steps of 1/8: the place of its highest bit,
// then the three bits after that. 0 counts as 1. Answers 2 clocks later.
module log_steps #(parameter N = 32) (
  input              clk,
  input      [N-1:0] value,
  output reg [8:0]   log
);
  reg  [5:0]   top;
  reg  [N-1:0] value1;
  wire [N+2:0] shifted = {value1, 3'd0} >> top;
  integer i;
  always @(posedge clk) begin
    top <= 6'd0;
    for (i = 0; i < N; i = i + 1) if (value[i]) top <= i[5:0];
    value1 <= value;
    log <= {top, shifted[2:0]};
  end
endmodule
