// Reads the sorted lists back, square after square, and empties the table. It
// works ahead: while one square is being drawn, the next one's triangles are on
// their way.
//
//   table -> chunks of addresses, from memory or the last few from the chip -> addresses -> triangles
module square_reader #(
  parameter SQUARES = 24, parameter SLOG = 8, parameter SIZE_LOG = 5   // see sorter
) (
  input              clk, reset, start,
  input      [31:0]  base,
  // the table, and the addresses that are still on the chip: see sorter
  output     [SLOG-1:0] tab_raddr,
  input      [39:0]  tab_q,
  output             tab_we,
  output     [SLOG+1:0] look_at,
  input      [127:0] look_q,           // two clocks later
  // chunks of addresses: 64 bytes at a time, answers in order
  output             chunk_ask,
  input              chunk_ready,
  output     [31:0]  chunk_addr,
  input              chunk_rvalid,
  input      [127:0] rdata,
  // triangles, see record_reader
  output reg         ask_valid,
  input              ask_ready,
  output reg [31:0]  ask_addr,
  input              rec_valid,
  output             rec_ready,
  // Every square ends with last, on its own if the square is empty.
  output             out_valid,
  input              out_ready,
  output             out_triangle,     // there is a triangle
  output             out_last
);
  localparam AW = 32 - SIZE_LOG;
  // ------------------------------------------------------------- which chunks
  localparam S_IDLE = 3'd0, S_LOOK = 3'd1, S_LENGTH = 3'd2, S_NEXT = 3'd3, S_ASK = 3'd4, S_LINK = 3'd5;
  localparam [31:0] FINAL = SQUARES - 1;
  reg [2:0]      state;
  reg [SLOG-1:0] square;
  reg [21:0]     left;
  reg [17:0]     chunk;
  reg [2:0]      owed;                 // chunks that the queue below has kept a place for
  reg [2:0]      due;                  // chunks that memory still has to send, also for the squares before
  reg [1:0]      beat_in;
  wire           w_full, w_empty, w_pop, chunk_out;
  wire           whole = left[21:4] != 0;             // there's a chunk in memory
  assign tab_raddr = square;
  assign tab_we    = state == S_LENGTH;
  assign chunk_ask  = state == S_ASK && owed != 3'd4;
  assign chunk_addr = base + {8'd0, chunk, 6'd0};
  wire   asked = chunk_ask && chunk_ready;
  wire   more  = left != 22'd16;                      // after a whole chunk
  // {from memory, how many, the square's last, square}
  wire   w_push = (state == S_NEXT && !whole && !w_full) || asked;
  wire         w_memory, w_last;
  wire [4:0]   w_count;
  wire [SLOG-1:0] w_square;
  sync_fifo #(.DW(7+SLOG), .LOG(3), .ROOM(1)) work (
    .clk(clk), .reset(reset), .push(w_push), .pop(w_pop),
    .din({whole, whole ? 5'd16 : left[4:0], !whole || !more, square}),
    .head({w_memory, w_count, w_last, w_square}), .empty(w_empty), .quiet(), .nearly_full(w_full));
  always @(posedge clk) begin
    if (state == S_LENGTH) begin left <= tab_q[39:18]; chunk <= {{(18-SLOG){1'b0}}, square}; end
    if (asked) left <= left - 22'd16;
    // the first four addresses say which chunk is next
    if (state == S_LINK && chunk_rvalid && beat_in == 2'd0 && due == 3'd1) chunk <= {rdata[125:123], rdata[95:91], rdata[63:59], rdata[31:27]};
    if (reset) begin
      state <= S_IDLE; square <= 0; owed <= 3'd0; due <= 3'd0; beat_in <= 2'd0;
    end else begin
      owed <= owed + {2'd0, asked} - {2'd0, chunk_out};
      due  <= due + {2'd0, asked} - {2'd0, chunk_rvalid && beat_in == 2'd3};
      if (chunk_rvalid) beat_in <= beat_in + 2'd1;
      case (state)
        S_IDLE:   if (start) begin state <= S_LOOK; square <= 0; end
        S_LOOK:   state <= S_LENGTH;
        S_LENGTH: state <= S_NEXT;
        S_NEXT:   if (!w_full) state <= whole ? S_ASK : square == FINAL[SLOG-1:0] ? S_IDLE : S_LOOK;
        S_ASK:    if (asked) state <= more ? S_LINK : square == FINAL[SLOG-1:0] ? S_IDLE : S_LOOK;
        default:  if (chunk_rvalid && beat_in == 2'd3 && due == 3'd1) state <= S_NEXT;
      endcase
      if ((state == S_NEXT && !w_full && !whole) || (asked && !more)) square <= square + 1'b1;
    end
  end

  // ------------------------------------------------------------ their addresses
  wire         c_empty, c_pop;
  wire [127:0] c_head;
  sync_fifo #(.DW(128), .LOG(4)) chunks (
    .clk(clk), .reset(reset), .push(chunk_rvalid), .pop(c_pop), .din(rdata), .head(c_head), .empty(c_empty), .quiet(), .nearly_full());
  reg  [3:0]   n;                      // addresses of this chunk already passed on
  reg  [2:0]   waited;                 // for the memory on the chip
  reg          have;                   // four has something
  reg  [127:0] four;
  wire         p_full;
  wire         none  = w_count == 5'd0;
  wire         final_one = none || {1'b0, n} + 5'd1 == w_count;
  wire         give  = !w_empty && (none || have) && !p_full && (!ask_valid || ask_ready);
  wire         load  = !w_empty && !none && !have && (w_memory ? !c_empty : waited[2]);
  assign       look_at = {w_square, n[3:2]};
  assign       c_pop = load && w_memory;
  assign       w_pop = give && final_one;
  assign       chunk_out = w_pop && w_memory;
  always @(posedge clk) begin
    if (load) four <= w_memory ? c_head : look_q;
    else if (give) four <= {32'd0, four[127:32]};
    if (give) ask_addr <= {four[AW-1:0], {SIZE_LOG{1'b0}}};
    waited <= reset || have || w_empty || w_pop ? 3'd0 : {waited[1:0], 1'b1};
    if (reset) begin n <= 4'd0; have <= 1'b0; ask_valid <= 1'b0; end
    else begin
      if (load) have <= 1'b1; else if (give && (final_one || n[1:0] == 2'd3)) have <= 1'b0;
      if (give) n <= final_one ? 4'd0 : n + 4'd1;
      if (give) ask_valid <= !none; else if (ask_ready) ask_valid <= 1'b0;
    end
  end

  // ------------------------------------------------- the triangles, coming back
  wire       p_empty, p_pop;
  sync_fifo #(.DW(2), .LOG(7), .ROOM(1)) plan (
    .clk(clk), .reset(reset), .push(give), .pop(p_pop), .din({!none, w_last && final_one}),
    .head({out_triangle, out_last}), .empty(p_empty), .quiet(), .nearly_full(p_full));
  assign out_valid = !p_empty && (rec_valid || !out_triangle);
  assign p_pop     = out_valid && out_ready;
  assign rec_ready = !p_empty && out_triangle && out_ready;
endmodule
