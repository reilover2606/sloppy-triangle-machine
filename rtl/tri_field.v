// One of the numbers that belong to a triangle, for the 2^SL triangles that can be in a
// pixel pipe at once. Each stage of the pipe looks up the number for its own pixel's
// triangle, a clock before it's needed.
module tri_field #(parameter DW = 8, parameter SL = 5) (
  input               clk, we,
  input      [SL-1:0]    waddr,
  input      [DW-1:0] d,
  input      [SL-1:0]    raddr,
  output     [DW-1:0] now,          // right away
  output reg [DW-1:0] q             // a clock later
);
  reg [DW-1:0] mem [0:(1<<SL)-1];
  assign now = mem[raddr];
  always @(posedge clk) begin
    if (we) mem[waddr] <= d;
    q <= mem[raddr];
  end
endmodule
