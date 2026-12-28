// Finds a number's highest 1, and the F bits after it: value = 2^top * 1.rest, with what's past those bits
// dropped. 0 counts as 1. Answers 2 clocks later.
module leading_one #(parameter N = 36, parameter F = 21) (
  input              clk,
  input      [N-1:0] value,
  output reg [5:0]   top,          // already a clock earlier
  output reg [F-1:0] rest
);
  localparam [31:0] MOST = N - 1;
  reg  [N-1:0] value1;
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
  wire [N-1:0] up = value1 << (MOST[5:0] - top);
  always @(posedge clk) begin
    top <= {group, low[group*2 +: 2]};
    value1 <= value;
    rest <= up[N-2 -: F];
  end
endmodule
