// Lets two readers use one AXI4 read port. A goes first when both ask. Answers
// come back in the order of the requests, so a queue remembers whose they are.
module read_share (
  input              clk, reset,
  input              a_valid, b_valid,
  output             a_ready, b_ready,
  input      [31:0]  a_addr, b_addr,
  input      [7:0]   a_len, b_len,       // beats - 1
  output             a_rvalid, b_rvalid,
  // AXI4
  output reg         arvalid,
  input              arready,
  output reg [31:0]  araddr,
  output reg [7:0]   arlen,
  input              rvalid
);
  wire       full, o_b, o_empty;
  wire [7:0] o_len;
  wire       free = (!arvalid || arready) && !full;
  assign a_ready = free;
  assign b_ready = free && !a_valid;
  wire       take = free && (a_valid || b_valid);
  reg  [7:0] n;
  wire       final_beat = rvalid && n == o_len;
  sync_fifo #(.DW(9), .LOG(6), .ROOM(1)) owners (
    .clk(clk), .reset(reset), .push(take), .pop(final_beat), .din({!a_valid, a_valid ? a_len : b_len}),
    .head({o_b, o_len}), .empty(o_empty), .quiet(), .nearly_full(full));
  assign a_rvalid = rvalid && !o_b;
  assign b_rvalid = rvalid && o_b;
  always @(posedge clk) begin
    if (take) begin araddr <= a_valid ? a_addr : b_addr; arlen <= a_valid ? a_len : b_len; end
    if (reset) begin
      arvalid <= 1'b0; n <= 8'd0;
    end else begin
      if (take) arvalid <= 1'b1; else if (arready) arvalid <= 1'b0;
      if (rvalid) n <= final_beat ? 8'd0 : n + 8'd1;
    end
  end
endmodule
