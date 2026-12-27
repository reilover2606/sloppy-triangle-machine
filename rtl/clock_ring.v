// Like delay, for wide values and long waits: N clocks, at least 3, in a small memory
// instead of a register for every bit and clock.
module clock_ring #(parameter DW = 8, parameter N = 8) (
  input               clk,
  input      [DW-1:0] d,
  output reg [DW-1:0] q
);
  localparam [31:0] LAST = N - 2;
  localparam LOG = $clog2(N - 1);
  reg [DW-1:0]  mem [0:N-2];
  reg [LOG-1:0] at;
  initial at = 0;                  // where it starts makes no difference
  always @(posedge clk) begin
    q <= mem[at]; mem[at] <= d; at <= at == LAST[LOG-1:0] ? {LOG{1'b0}} : at + 1'b1;
  end
endmodule
