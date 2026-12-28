// Lets four ask the texture store. They take turns; answers come back in the order of the asks.
module store_share (
  input              clk, reset,
  input      [3:0]   asks,
  output     [3:0]   ready,
  input      [127:0] addrs,
  output reg [3:0]   valid,
  output reg [511:0] data,
  output             ask,
  input              ask_ready,
  output     [31:0]  addr,
  input              s_valid,
  input      [511:0] s_data
);
  reg  [1:0]  last;
  wire [1:0]  next1 = last + 2'd1, next2 = last + 2'd2, next3 = last + 2'd3;
  wire [1:0]  turn = asks[next1] ? next1 : asks[next2] ? next2 : asks[next3] ? next3 : last;
  wire        full;
  wire [1:0]  owner;
  assign      ask = asks != 4'd0 && !full;
  assign      addr = addrs[{turn, 5'd0} +: 32];
  assign      ready = {3'd0, ask && ask_ready} << turn;
  sync_fifo #(.DW(2), .LOG(7), .ROOM(2)) owners (       // each has at most 32 on their way
    .clk(clk), .reset(reset), .push(ask && ask_ready), .pop(s_valid), .din(turn), .head(owner), .empty(), .quiet(), .nearly_full(full));
  always @(posedge clk) begin
    if (reset) last <= 2'd0; else if (ask && ask_ready) last <= turn;
    valid <= reset ? 4'd0 : {3'd0, s_valid} << owner; data <= s_data;
  end
endmodule
