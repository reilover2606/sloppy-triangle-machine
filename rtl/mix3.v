// Blends three corner values by three shares that add up to 65536. The answer has
// 16 fraction bits, and comes 4 clocks later. The shares are used all over the chip, so each blender keeps its
// own copy, close by; "keep" stops the tools from sharing one again.
module mix3 #(parameter N = 16) (
  input                clk,
  input      [N-1:0]   a, b, c,
  input      [16:0]    wa, wb, wc,
  output reg [N+15:0]  value
);
  (* keep *) reg [16:0] wa1, wb1, wc1;
  reg [N+16:0] pa, pb, pc, ab, pc2;
  wire [N+16:0] sum = ab + pc2;
  always @(posedge clk) begin
    wa1 <= wa; wb1 <= wb; wc1 <= wc;
    pa <= {17'd0, a} * {{N{1'b0}}, wa1};
    pb <= {17'd0, b} * {{N{1'b0}}, wb1};
    pc <= {17'd0, c} * {{N{1'b0}}, wc1};
    ab <= pa + pb; pc2 <= pc;
    value <= sum[N+15:0];
  end
endmodule
