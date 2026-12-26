// Blends three corner values by three shares that add up to 65536. Answers 3
// clocks later.
module mix3 #(parameter N = 16) (
  input                clk,
  input      [N-1:0]   a, b, c,
  input      [16:0]    wa, wb, wc,
  output reg [N-1:0]   value
);
  reg [N+16:0] pa, pb, pc, ab, pc2;
  wire [N+16:0] sum = ab + pc2;
  always @(posedge clk) begin
    pa <= {17'd0, a} * {{N{1'b0}}, wa};
    pb <= {17'd0, b} * {{N{1'b0}}, wb};
    pc <= {17'd0, c} * {{N{1'b0}}, wc};
    ab <= pa + pb; pc2 <= pc;
    value <= sum[16 +: N];
  end
endmodule
