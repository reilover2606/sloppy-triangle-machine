// Holds a value back until 8 more have come. The one from 8 pushes ago is in q a clock
// after each push.
module pixel_ring #(parameter DW = 8) (
  input               clk, push,
  input      [DW-1:0] d,
  output reg [DW-1:0] q
);
  reg [DW-1:0] mem [0:7];
  reg [2:0]    at;
  initial at = 3'd0;               // where it starts makes no difference
  always @(posedge clk) if (push) begin
    q <= mem[at]; mem[at] <= d; at <= at + 3'd1;
  end
endmodule
