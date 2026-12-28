// One of the numbers that belong to a triangle, for the 2^SL triangles that can be in a
// pixel pipe at once. Each stage of the pipe looks up the number for its own pixel's
// triangle, a clock before it's needed.
//
// It writes a clock after it's told to. Every table has its own copy of where to, close by: one for all of them had to cross the whole chip, and by Vivado
// that was the slowest path there was. "keep" stops the tools from sharing one again. It's the second clock on the way, see square_machine. A triangle's first tile takes at least seven to get to a pixel
// line, so nothing's read too early.
module tri_field #(parameter DW = 8, parameter SL = 5) (
  input               clk, we,
  input      [SL-1:0]    waddr,
  input      [DW-1:0] d,
  input      [SL-1:0]    raddr,
  output     [DW-1:0] now,          // right away
  output reg [DW-1:0] q             // a clock later
);
  reg [DW-1:0] mem [0:(1<<SL)-1];
  (* keep *) reg          we1;
  (* keep *) reg [SL-1:0] waddr1;
  reg [DW-1:0] d1;
  assign now = mem[raddr];
  always @(posedge clk) begin
    we1 <= we; waddr1 <= waddr; d1 <= d;
    if (we1) mem[waddr1] <= d1;
    q <= mem[raddr];
  end
endmodule
