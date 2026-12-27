// Sorts triangles by where they are on screen. Every triangle that faces the
// viewer goes into the list of each square its bounding box touches, so
// that later the picture can be drawn a square at a time. The triangle itself stays where it is:
// a list has just addresses, 4 bytes each.
//
// The last few of each list are kept on the chip, and leave for memory when there are 16. So most squares with few
// triangles never touch memory. There a list is a chain of chunks of 16 addresses. Square n's list starts in
// chunk n. The next chunk is chosen when one is written, and it says which it is, in bits that the
// addresses leave free. How long each list is, and where it ends, is in
// a small table on the chip, {length[21:0], chunk[17:0]}; all zeros is an empty list.
module sorter #(
  parameter EW = 36,
  parameter COLS = 6, parameter ROWS = 4,  // squares, 64 pixels each way
  parameter SLOG = 8,                      // bits for a square's number
  parameter SIZE_LOG = 5,                  // a triangle is 2^SIZE_LOG bytes, 32 or 64
  parameter CHUNKS = 65536                 // room for this many, at most 2^18
) (
  input              clk, reset,
  input              start,            // forget the last frame's lists
  input              soft_on,
  input      [6:0]   budget,
  input      [11:0]  sway,          // see wobble
  input      [9:0]   x_last, y_last,
  input      [31:0]  base,             // where the chunks go, a multiple of 4096
  // triangles: only where their corners are, and where they are in memory
  input              rec_valid,
  output             rec_ready,
  input      [47:0]  rec_x, rec_y,
  input      [31:0]  rec_addr,
  output             idle,
  output reg         out_of_room,      // some triangles were lost
  output reg         ev_copy,          // a triangle went into a list
  // the table
  output     [SLOG-1:0] tab_raddr,
  input      [39:0]  tab_q,            // one clock later
  output             tab_we,
  output     [SLOG-1:0] tab_waddr,
  output     [39:0]  tab_d,
  // the last addresses of each list, four to a word: later they are read from outside
  input              look,
  input      [SLOG+1:0] look_at,       // {square, which four}
  output     [127:0] look_q,           // two clocks later, like square_reader's entries
  // memory
  output reg         addr_push,
  output reg [31:0]  addr,
  output reg         data_push,
  output reg [127:0] data,
  output reg         data_last,
  input              hold
);
  localparam AW = 32 - SIZE_LOG;           // an address without its zeros
  wire           f_valid, f_ready, f_idle;
  wire [AW-1:0]  f_at;
  wire [39:0]    fbox;
  triangle_front #(.EW(EW), .CW(AW)) front (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget), .sway(sway),
    .x_first(10'd0), .x_last(x_last), .y_first(10'd0), .y_last(y_last),
    .in_valid(rec_valid), .in_ready(rec_ready),
    .in_x(rec_x), .in_y(rec_y), .in_corners(rec_addr[31:SIZE_LOG]),
    .out_valid(f_valid), .out_ready(f_ready), .out_x(), .out_y(), .out_corners(f_at),
    .out_ex(), .out_ey(), .out_area(), .out_box(fbox), .idle(f_idle));

  // the next triangle, and its first square
  reg            n_valid;
  reg [AW-1:0]   n_at;
  reg [3:0]      n_x0, n_x1, n_y0, n_y1;
  reg [SLOG-1:0] n_square;
  wire [31:0]    square_of = {28'd0, fbox[19:16]} * COLS + {28'd0, fbox[39:36]};

  // the one being sorted, a square every second clock
  reg            c_valid, second;
  reg [AW-1:0]   c_at;
  reg [3:0]      x, x0, x1, y, y1;
  reg [SLOG-1:0] square, row_square;
  wire last_x = x == x1, last_y = y == y1;
  wire step   = c_valid && second;
  wire n_take = !c_valid || (step && last_x && last_y);
  assign f_ready = !n_valid || n_take;

  // Its square's table entry takes four clocks, a new one at least every second:
  // 0 read it, 1 keep it, 2 find the address's place, 3 write the entry back.
  // An entry changed by the triangle just before is too new to be read, so it is
  // passed along instead.
  wire        leaving;                 // 16 addresses are on their way to memory
  wire        begin_rec = c_valid && !second && !hold && !out_of_room && !leaving;
  reg         v1, v2, v3;
  reg         newest_valid, same;      // the last entry changed is this square's
  reg  [SLOG-1:0] newest_square, square2;
  reg  [AW-1:0] at1, at2, at3;
  reg  [39:0] entry2, entry3;          // entry3 stays until the next one replaces it
  reg  [17:0] chunk3, link3;           // the chunk that is full now, and the one to name in it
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

  // The addresses kept here. When a list has 16, they leave, four at a time. One more can come in for another list
  // before the sorting stops for that, and it may have to leave as well.
  reg         go, wait_go;
  reg  [1:0]  word;
  reg  [SLOG-1:0] go_square, wait_square;
  reg  [17:0] go_chunk, wait_chunk, go_link, wait_link;
  wire        fills = v3 && slot3 == 4'd15;
  assign      leaving = go || wait_go;
  reg         r1, r2;
  reg  [1:0]  word1, word2;
  reg  [17:0] link1, link2;
  wire [SLOG+1:0] raddr = look ? look_at : {go_square, word};
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_kept
      reg [AW-1:0] mem [0:(4<<SLOG)-1];
      reg [AW-1:0] q1, q2;
      always @(posedge clk) begin
        if (v3 && slot3[1:0] == g[1:0]) mem[{newest_square, slot3[3:2]}] <= at3;
        q1 <= mem[raddr]; q2 <= q1;
      end
      assign look_q[g*32 +: 32] = {{(32-AW){1'b0}}, q2};
    end
  endgenerate
  assign idle = f_idle && !n_valid && !c_valid && !v1 && !v2 && !v3 && !leaving && !r1 && !r2 && !addr_push && !data_push;

  localparam [31:0] SQUARES = COLS*ROWS, LIMIT = CHUNKS - 1;
  integer i;
  always @(posedge clk) begin
    if (f_ready) begin
      n_at <= f_at; n_square <= square_of[SLOG-1:0];
      n_x0 <= fbox[39:36]; n_x1 <= fbox[29:26]; n_y0 <= fbox[19:16]; n_y1 <= fbox[9:6];
    end
    if (n_take) begin
      c_at <= n_at; x <= n_x0; x0 <= n_x0; x1 <= n_x1; y <= n_y0; y1 <= n_y1;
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
      square2 <= square; same <= newest_valid && square == square2; at1 <= c_at;
    end
    if (v1) begin entry2 <= tab_q; at2 <= at1; end
    if (v2) begin
      entry3 <= {length + 22'd1, slot == 4'd15 ? free[17:0] : chunk}; at3 <= at2;
      chunk3 <= chunk; slot3 <= slot; link3 <= free[17:0]; newest_square <= square2;
    end
    ev_copy <= !reset && v3;

    // the next 16 to leave
    if (!go || word == 2'd3) begin
      go_square <= wait_go ? wait_square : newest_square; go_chunk <= wait_go ? wait_chunk : chunk3; go_link <= wait_go ? wait_link : link3;
    end
    if (fills) begin wait_square <= newest_square; wait_chunk <= chunk3; wait_link <= link3; end
    addr_push <= !reset && go && word == 2'd0;
    addr      <= base + {8'd0, go_chunk, 6'd0};
    r1 <= !reset && go; r2 <= !reset && r1; word1 <= word; word2 <= word1; link1 <= go_link; link2 <= link1;
    data_push <= !reset && r2; data_last <= word2 == 2'd3;
    data <= look_q;
    for (i = 0; i < 4; i = i + 1) data[i*32+27 +: 5] <= i == 3 ? {2'd0, link2[17:15]} : link2[i*5 +: 5];

    if (reset) begin
      n_valid <= 1'b0; c_valid <= 1'b0; second <= 1'b0; free <= 0; out_of_room <= 1'b0;
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; newest_valid <= 1'b0; go <= 1'b0; wait_go <= 1'b0; word <= 2'd0;
    end else begin
      v1 <= begin_rec; v2 <= v1; v3 <= v2;
      if (go) word <= word + 2'd1;
      if (!go || word == 2'd3) begin go <= wait_go || fills; wait_go <= wait_go && fills; end
      else if (fills) wait_go <= 1'b1;
      if (f_ready) n_valid <= f_valid;
      if (n_take) c_valid <= n_valid;
      // with no room left, let the rest go by unwritten
      if (c_valid && !second && out_of_room) c_valid <= 1'b0;
      else if (begin_rec || step) second <= !second;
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
