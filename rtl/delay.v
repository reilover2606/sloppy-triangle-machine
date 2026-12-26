// Holds a value back by N clocks.
module delay #(parameter DW = 1, parameter N = 1) (
  input clk, input [DW-1:0] d, output [DW-1:0] q
);
  reg [DW-1:0] line [0:N-1];
  integer i;
  always @(posedge clk) begin
    line[0] <= d;
    for (i = 1; i < N; i = i + 1) line[i] <= line[i-1];
  end
  assign q = line[N-1];
endmodule
