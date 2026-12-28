// The write half of an AXI4 port, 16 bytes per clock, behind two queues. Push an
// address for every burst and data for every beat, in the same order; which comes
// first doesn't matter. When hold is high, finish the burst and then wait.
module burst_writer (
  input              clk, reset,
  input              addr_push,
  input      [31:0]  addr,
  input      [7:0]   len,             // beats - 1
  input              data_push,
  input      [127:0] data,
  input              data_last,
  output             hold,
  output             quiet,           // everything has arrived in memory
  // AXI4
  output             awvalid,
  input              awready,
  output     [31:0]  awaddr,
  output     [7:0]   awlen,
  output             wvalid,
  input              wready,
  output     [127:0] wdata,
  output             wlast,
  input              bvalid,
  output             bready
);
  wire a_empty, d_empty, a_full, d_full;
  sync_fifo #(.DW(40), .LOG(5), .ROOM(4)) addrs (
    .clk(clk), .reset(reset), .push(addr_push), .pop(awvalid && awready), .din({addr, len}),
    .head({awaddr, awlen}), .empty(a_empty), .quiet(), .nearly_full(a_full));
  sync_fifo #(.DW(129), .LOG(6), .ROOM(32)) beats (
    .clk(clk), .reset(reset), .push(data_push), .pop(wvalid && wready), .din({data_last, data}),
    .head({wlast, wdata}), .empty(d_empty), .quiet(), .nearly_full(d_full));
  assign awvalid = !a_empty;
  assign wvalid  = !d_empty;
  assign bready  = 1'b1;
  assign hold    = a_full || d_full;

  reg [15:0] owed;                    // bursts not confirmed yet
  assign quiet = owed == 0;
  always @(posedge clk)
    if (reset) owed <= 0;
    else owed <= owed + {15'd0, addr_push} - {15'd0, bvalid};
endmodule
