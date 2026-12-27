// Lets the light and the textures ask memory for blocks through one port. Light goes
// first. Answers, four beats each, come back in the order of the requests.
module ask_share (
  input              clk, reset,
  input              a_ask, b_ask,
  output             a_ready, b_ready,
  input      [31:0]  a_addr, b_addr,
  output             a_rvalid, b_rvalid,
  output             ask,
  input              ask_ready,
  output     [31:0]  addr,
  input              rvalid
);
  wire full, owner;
  reg  [1:0] beat;
  assign ask     = (a_ask || b_ask) && !full;
  assign addr    = a_ask ? a_addr : b_addr;
  assign a_ready = ask_ready && !full;
  assign b_ready = ask_ready && !full && !a_ask;
  sync_fifo #(.DW(1), .LOG(6), .ROOM(2)) owners (
    .clk(clk), .reset(reset), .push(ask && ask_ready), .pop(rvalid && beat == 2'd3), .din(!a_ask),
    .head(owner), .empty(), .quiet(), .nearly_full(full));
  assign a_rvalid = rvalid && !owner;
  assign b_rvalid = rvalid && owner;
  always @(posedge clk) if (reset) beat <= 2'd0; else if (rvalid) beat <= beat + 2'd1;
endmodule
