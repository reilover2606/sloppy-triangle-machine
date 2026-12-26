// Fetches 32-byte records from memory over the read half of an AXI4 port, 16
// bytes per clock. Ask for up to 16 records in a row; they must not cross a
// 512-byte line. Records come out in the order they were asked for.
//
// It only asks for what it has room for, so rready can always be high.
module record_reader (
  input              clk, reset,
  input              ask_valid,
  output             ask_ready,
  input      [31:0]  ask_addr,
  input      [4:0]   ask_count,      // 1 to 16
  output             rec_valid,
  input              rec_ready,
  output     [255:0] rec,
  output             quiet,          // nothing asked for that hasn't been handed over
  // AXI4
  output reg         arvalid,
  input              arready,
  output reg [31:0]  araddr,
  output reg [7:0]   arlen,
  input              rvalid,
  output             rready,
  input      [127:0] rdata
);
  localparam LOG = 6;                // room for 64 records
  reg [LOG:0] owed;                  // asked for and not handed over yet
  reg         room;
  wire        ask = ask_valid && ask_ready;
  assign ask_ready = room && (!arvalid || arready);
  assign rready    = 1'b1;
  assign quiet     = owed == 0;

  // two beats make a record, low half first
  reg          half;
  reg  [127:0] low;
  wire         take = rec_valid && rec_ready;
  wire         empty;
  assign rec_valid = !empty;
  sync_fifo #(.DW(256), .LOG(LOG)) queue (
    .clk(clk), .reset(reset), .push(rvalid && half), .pop(take), .din({rdata, low}),
    .head(rec), .empty(empty), .quiet(), .nearly_full());

  wire [LOG:0] next = owed + (ask ? {2'd0, ask_count} : 7'd0) - {{LOG{1'b0}}, take};
  always @(posedge clk) begin
    if (rvalid && !half) low <= rdata;
    if (ask) begin
      araddr <= ask_addr; arlen <= {2'd0, ask_count, 1'b0} - 8'd1;
    end
    if (reset) begin
      arvalid <= 1'b0; owed <= 0; room <= 1'b0; half <= 1'b0;
    end else begin
      if (ask) arvalid <= 1'b1; else if (arready) arvalid <= 1'b0;
      owed <= next;
      room <= next <= 7'd48;
      if (rvalid) half <= !half;
    end
  end
endmodule
