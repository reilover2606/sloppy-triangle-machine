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
  // the highest group of four bits with a 1 in it, and the highest 1 in each group
  wire [63:0] all = {{(64-N){1'b0}}, value};
  reg  [31:0] low;
  reg  [3:0]  group;
  integer i;
  always @* begin
    group = 4'd0;
    for (i = 0; i < 16; i = i + 1) begin
      if (all[i*4 +: 4] != 0) group = i[3:0];
      low[i*2 +: 2] = all[i*4+3] ? 2'd3 : all[i*4+2] ? 2'd2 : {1'b0, all[i*4+1]};
    end
  end
  always @(posedge clk) begin
    top <= {group, low[group*2 +: 2]};
    value1 <= value;
    log <= {top, shifted[2:0]};
  end
endmodule
