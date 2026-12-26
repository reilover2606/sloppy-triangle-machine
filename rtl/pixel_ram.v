// One write port, one read port, one clock of read delay. The machine never
// reads a word in the clock it is written: a triangle touches each pixel once,
// and the next triangle waits until the pixel pipe is empty.
module pixel_ram #(parameter DW = 40, parameter AW = 17, parameter DEPTH = 86400) (
  input                clk,
  input                we,
  input  [AW-1:0]      waddr,
  input  [DW-1:0]      wdata,
  input                re,
  input  [AW-1:0]      raddr,
  output reg [DW-1:0]  rdata
);
  reg [DW-1:0] mem [0:DEPTH-1];
  always @(posedge clk) begin
    if (we) mem[waddr] <= wdata;
    if (re) rdata <= mem[raddr];
  end
endmodule
