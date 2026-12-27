// Sorts triangles by where they are on screen. Every triangle that faces the
// viewer is written into the list of each square its bounding box touches, so
// that later the picture can be drawn a square at a time.
//
// A list is a chain of chunks of 16 records. Square n's list starts in
// chunk n. The next chunk is chosen when a chunk's last record is written, and
// that record says which it is. How long each list is, and where it ends, is in
// a small table on the chip, {length[21:0], chunk[17:0]}; all zeros is an empty list.
module sorter #(
  parameter EW = 36,
  parameter COLS = 6, parameter ROWS = 4,  // squares, 64 pixels each way
  parameter SLOG = 8,                      // bits for a square's number
  parameter SIZE_LOG = 5,                  // a record is 2^SIZE_LOG bytes, 32 or 64
  parameter CHUNKS = 65536                 // room for this many, at most 2^18
) (
  input              clk, reset,
  input              start,            // forget the last frame's lists
  input              soft_on,
  input      [6:0]   budget,
  input      [11:0]  sway,          // see wobble
  input      [9:0]   x_last, y_last,
  input      [31:0]  base,             // where the chunks go, a multiple of 4096
  // records: {texture, v, u, 40 unused bits, z, rgb, y, x}, without v and u if they are 32 bytes
  input              rec_valid,
  output             rec_ready,
  input      [(8<<SIZE_LOG)-1:0] rec,
  output             idle,
  output reg         out_of_room,      // some triangles were lost
  output reg         ev_copy,          // a record was written
  // the table
  output     [SLOG-1:0] tab_raddr,
  input      [39:0]  tab_q,            // one clock later
  output             tab_we,
  output     [SLOG-1:0] tab_waddr,
  output     [39:0]  tab_d,
  // memory
  output reg         addr_push,
  output reg [31:0]  addr,
  output reg         data_push,
  output reg [127:0] data,
  output reg         data_last,
  input              hold
);
  wire         f_valid, f_ready, f_idle;
  wire [47:0]  fx, fy;
  localparam BEATS = 1 << (SIZE_LOG - 4), UW = SIZE_LOG == 6 ? 213 : 0, RW = 216 + UW;
  localparam [31:0] LAST = BEATS - 1;
  localparam [1:0] FINAL = LAST[1:0];
  wire [RW-97:0] fc;
  wire [RW-97:0] corners;
  generate
    if (SIZE_LOG == 6) begin : g_uv
      assign corners = {rec[497:480], rec[465:448], rec[447:416], rec[400:256], rec[215:96]};
    end else begin : g_no_uv
      assign corners = rec[215:96];
    end
  endgenerate
  wire [39:0]  fbox;
  triangle_front #(.EW(EW), .CW(RW-96)) front (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget), .sway(sway),
    .x_first(10'd0), .x_last(x_last), .y_first(10'd0), .y_last(y_last),
    .in_valid(rec_valid), .in_ready(rec_ready),
    .in_x(rec[47:0]), .in_y(rec[95:48]), .in_corners(corners),
    .out_valid(f_valid), .out_ready(f_ready), .out_x(fx), .out_y(fy), .out_corners(fc),
    .out_ex(), .out_ey(), .out_area(), .out_box(fbox), .idle(f_idle));

  // the next triangle, and its first square
  reg            n_valid;
  reg [RW-1:0]   n_rec;
  reg [3:0]      n_x0, n_x1, n_y0, n_y1;
  reg [SLOG-1:0] n_square;
  wire [31:0]    square_of = {28'd0, fbox[19:16]} * COLS + {28'd0, fbox[39:36]};

  // the one being written, a beat per clock
  reg            c_valid;
  reg [1:0]      beat;
  reg [RW-1:0]   c_rec;
  wire           more = beat != 2'd0;     // the record has been started
  reg [3:0]      x, x0, x1, y, y1;
  reg [SLOG-1:0] square, row_square;
  wire last_x = x == x1, last_y = y == y1;
  wire step   = c_valid && beat == FINAL;
  wire n_take = !c_valid || (step && last_x && last_y);
  assign f_ready = !n_valid || n_take;

  // Its square's table entry takes four clocks, a new one at least every second:
  // 0 read it, 1 keep it, 2 find the record's place, 3 write the entry back.
  // An entry changed by the record just before is too new to be read, so it is
  // passed along instead.
  wire        begin_rec = c_valid && !more && !hold && !out_of_room;
  reg         v1, v2, v3;
  reg         newest_valid, same;      // the last entry changed is this square's
  reg  [SLOG-1:0] newest_square, square2;
  reg  [39:0] entry2, entry3;          // entry3 stays until the next one replaces it
  reg  [17:0] chunk3, link3;           // where the record goes, and the chunk to name in it
  reg  [3:0]  slot3;
  reg  [18:0] free;                    // the next unused chunk
  wire [39:0] entry  = same ? entry3 : entry2;
  wire [21:0] length = entry[39:18];
  wire [17:0] chunk  = length == 0 ? {{(18-SLOG){1'b0}}, square2} : entry[17:0];
  wire [3:0]  slot   = length[3:0];
  assign tab_raddr = square;
  assign tab_we    = v3;
  assign tab_waddr = newest_square;
  assign tab_d     = entry3;
  // the data waits until the entry is ready
  reg         d1_valid, d2_valid, d1_last, d2_last, d1_link, d2_link;
  reg [127:0] d1, d2;
  assign idle      = f_idle && !n_valid && !c_valid && !v1 && !v2 && !v3 && !d1_valid && !d2_valid
                     && !addr_push && !data_push;

  wire [127:0] uv, how;
  generate
    if (SIZE_LOG == 6) begin : g_uv_beat
      assign uv  = c_rec[216 +: 128];
      assign how = {14'd0, c_rec[411 +: 18], 14'd0, c_rec[393 +: 18], c_rec[361 +: 32], 15'd0, c_rec[344 +: 17]};
    end else begin : g_no_uv_beat
      assign uv  = 128'd0;
      assign how = 128'd0;
    end
  endgenerate

  localparam [31:0] SQUARES = COLS*ROWS, LIMIT = CHUNKS - 1;
  always @(posedge clk) begin
    if (f_ready) begin
      n_rec <= {fc, fy, fx}; n_square <= square_of[SLOG-1:0];
      n_x0 <= fbox[39:36]; n_x1 <= fbox[29:26]; n_y0 <= fbox[19:16]; n_y1 <= fbox[9:6];
    end
    if (n_take) begin
      c_rec <= n_rec; x <= n_x0; x0 <= n_x0; x1 <= n_x1; y <= n_y0; y1 <= n_y1;
      square <= n_square; row_square <= n_square;
    end else if (step) begin
      if (!last_x) begin
        x <= x + 4'd1; square <= square + 1'b1;
      end else begin
        x <= x0; y <= y + 4'd1;
        square <= row_square + COLS[SLOG-1:0]; row_square <= row_square + COLS[SLOG-1:0];
      end
    end
    if (begin_rec) begin
      square2 <= square; same <= newest_valid && square == square2;
    end
    if (v1) entry2 <= tab_q;
    if (v2) begin
      entry3 <= {length + 22'd1, slot == 4'd15 ? free[17:0] : chunk};
      chunk3 <= chunk; slot3 <= slot; link3 <= free[17:0]; newest_square <= square2;
    end
    addr_push <= !reset && v3;
    addr      <= base + ({10'd0, chunk3, slot3} << SIZE_LOG);
    ev_copy   <= !reset && v3;
    d1_valid  <= !reset && (begin_rec || (c_valid && more));
    d1        <= beat == 2'd0 ? c_rec[127:0] : beat == 2'd1 ? {40'd0, c_rec[215:128]} : beat == 2'd2 ? uv : how;
    d1_last   <= beat == FINAL; d1_link <= beat == 2'd1;
    d2_valid  <= !reset && d1_valid; d2 <= d1; d2_last <= d1_last; d2_link <= d1_link;
    data_push <= !reset && d2_valid;
    data      <= {d2[127:106], d2_link ? link3 : d2[105:88], d2[87:0]};
    data_last <= d2_last;
    if (reset) begin
      n_valid <= 1'b0; c_valid <= 1'b0; beat <= 2'd0; free <= 0; out_of_room <= 1'b0;
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; newest_valid <= 1'b0;
    end else begin
      v1 <= begin_rec; v2 <= v1; v3 <= v2;
      if (f_ready) n_valid <= f_valid;
      if (n_take) c_valid <= n_valid;
      // with no room left, let the rest go by unwritten
      if (c_valid && !more && out_of_room) c_valid <= 1'b0;
      else if (begin_rec || (c_valid && more)) beat <= step ? 2'd0 : beat + 2'd1;
      if (start) newest_valid <= 1'b0; else if (begin_rec) newest_valid <= 1'b1;
      if (start) begin
        free <= SQUARES[18:0]; out_of_room <= 1'b0;
      end else if (v2 && slot == 4'd15) begin
        free <= free + 19'd1;
        if (free == LIMIT[18:0]) out_of_room <= 1'b1;
      end
    end
  end
endmodule
