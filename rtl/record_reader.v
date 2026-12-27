// Fetches records of BEATS*16 bytes from memory over the read half of an AXI4
// port, 16 bytes per clock. Ask for up to 16 records in a row, all within the same
// aligned group of 16. Records come out in the order they were asked for.
//
// With brief, only the first 16 bytes of each record are read, with a request of their own, and the rest of rec means
// nothing. That may only change when it's quiet.
//
// It only asks for what it has room for, so rready can always be high.
module record_reader #(parameter BEATS = 2) (       // 2 or 4
  input              clk, reset,
  input              ask_valid,
  output             ask_ready,
  input      [31:0]  ask_addr,
  input      [4:0]   ask_count,      // 1 to 16
  input              brief,
  output             rec_valid,
  input              rec_ready,
  output     [BEATS*128-1:0] rec,
  output     [31:0]  rec_addr,       // where it came from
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
  reg  [4:0]  just;                  // asked for in the last clock, not in owed yet
  reg         room;
  reg  [3:0]  more;                  // brief: requests after this one
  wire        ask = ask_valid && ask_ready;
  assign ask_ready = room && (!arvalid || (arready && more == 4'd0));
  assign rready    = 1'b1;
  assign quiet     = owed == 0 && just == 0;

  // the first beat ends up lowest
  reg  [1:0]             beat;
  reg  [BEATS*128-129:0] early;
  localparam [31:0] LAST = BEATS - 1;
  localparam [1:0] FINAL = LAST[1:0];
  wire         whole = rvalid && (brief || beat == FINAL);
  wire         take = rec_valid && rec_ready;
  reg          taken;                // a clock later; until then it still counts as owed
  wire         empty, big_empty, full;
  wire         move = !big_empty && !full;
  wire [BEATS*128-1:0] big_head;
  assign rec_valid = !empty;
  sync_fifo #(.DW(BEATS*128), .LOG(LOG)) queue (
    .clk(clk), .reset(reset), .push(whole), .pop(move), .din(brief ? {{(BEATS*128-128){1'b0}}, rdata} : {rdata, early}),
    .head(big_head), .empty(big_empty), .quiet(), .nearly_full());

  // The large queue is spread over many memory blocks, so it only ever has to fill
  // this small one, which answers to whoever takes the records.
  sync_fifo #(.DW(BEATS*128), .LOG(2), .ROOM(1)) way_out (
    .clk(clk), .reset(reset), .push(move), .pop(take), .din(big_head),
    .head(rec), .empty(empty), .quiet(), .nearly_full(full));

  // the requests that these records belong to
  localparam SIZE_LOG = BEATS == 4 ? 6 : 5;
  wire [31-SIZE_LOG:0] first;
  wire [4:0]           count;
  reg  [4:0]           n;
  wire                 final_rec = n + 5'd1 == count;
  sync_fifo #(.DW(37-SIZE_LOG), .LOG(LOG)) asks (
    .clk(clk), .reset(reset), .push(ask), .pop(take && final_rec), .din({ask_addr[31:SIZE_LOG], ask_count}),
    .head({first, count}), .empty(), .quiet(), .nearly_full());
  assign rec_addr = {first + {{(27-SIZE_LOG){1'b0}}, n}, {SIZE_LOG{1'b0}}};

  always @(posedge clk) begin
    if (reset) n <= 5'd0; else if (take) n <= final_rec ? 5'd0 : n + 5'd1;
    taken <= !reset && take;
    if (rvalid && !whole) early[beat*128 +: 128] <= rdata;
    if (ask) begin
      araddr <= ask_addr; arlen <= brief ? 8'd0 : {3'd0, ask_count} * BEATS[7:0] - 8'd1;
      more <= brief ? ask_count[3:0] - 4'd1 : 4'd0;
    end else if (arvalid && arready && more != 4'd0) begin
      araddr <= araddr + BEATS*16; more <= more - 4'd1;
    end
    if (reset) begin
      arvalid <= 1'b0; owed <= 0; just <= 5'd0; room <= 1'b0; beat <= 2'd0;
    end else begin
      if (ask) arvalid <= 1'b1; else if (arready && more == 4'd0) arvalid <= 1'b0;
      just <= ask ? ask_count : 5'd0;
      owed <= owed + {2'd0, just} - {{LOG{1'b0}}, taken};
      room <= !ask && just == 0 && owed <= 7'd48;   // wait until the last request is counted
      if (rvalid) beat <= whole ? 2'd0 : beat + 2'd1;
    end
  end
endmodule
