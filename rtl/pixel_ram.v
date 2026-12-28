// One write port, one read port. A read answers DELAY clocks later (at least 2);
// the spare clocks let a large memory be spread over many blocks. The machine
// never reads a word that is about to be written: a triangle touches each pixel
// once, and the next triangle waits until the pixel pipe is empty.
module pixel_ram #(parameter DW = 40, parameter AW = 17, parameter DEPTH = 86400, parameter DELAY = 3) (
  input                clk,
  input                we,
  input  [AW-1:0]      waddr,
  input  [DW-1:0]      wdata,
  input  [AW-1:0]      raddr,
  output [DW-1:0]      rdata
);
`ifndef YOSYS                      // which doesn't know this for other chips
  (* ram_style = "ultra" *)       // AMD chips' largest memory blocks
`endif
  reg [DW-1:0] mem [0:DEPTH-1];
  reg [DW-1:0] q [0:DELAY-1];
  integer i;
  always @(posedge clk) begin
    if (we) mem[waddr] <= wdata;
    q[0] <= mem[raddr];
    for (i = 1; i < DELAY; i = i + 1) q[i] <= q[i-1];
  end
  assign rdata = q[DELAY-1];
endmodule
