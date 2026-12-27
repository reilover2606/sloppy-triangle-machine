// Visits every 8x8 tile in a triangle's bounding box, one per clock, and queues
// up the tiles that have at least one covered pixel. Then it goes on with the next
// triangle, while the pixel pipes are still busy with this one's tiles.
module tile_walker #(parameter EW = 36, parameter DW = 21) (
  input                  clk, reset,
  input                  tri_valid,      // the triangle's data stays put until tri_done
  output                 tri_done,
  input  [9:0]           x0, x1, y0, y1,
  input  [3*EW-1:0]      e_first, bias,
  input  [3*DW-1:0]      dex, dey,
  output                 tile_valid,
  input                  tile_ready,
  output [63:0]          tile_mask,
  output [6:0]           tile_x, tile_y,
  output [3*EW-1:0]      tile_e,         // edge values at the tile's first pixel
  // Every triangle gets one of 16 slots in the pixel pipes' tables, in turn.
  output [3:0]           tile_slot,
  output reg [3:0]       slot,
  output                 slot_we,        // time to fill the slot
  input                  slot_free,      // the next one isn't in use
  output                 tile_added,     // this slot has one more tile
  output                 idle,           // no tiles in here
  output reg             tile_tested
);
  localparam S_IDLE = 3'd0, S_PREP = 3'd1, S_RUN = 3'd2, S_LAST = 3'd3, S_DRAIN = 3'd4;
  reg [2:0] state;

  // Which tile next. The stages below never stop, so when the queue is nearly
  // full it's this that waits.
  wire hold;
  reg  [6:0] col, row;
  reg        row_start;
  reg  [3*EW-1:0] e_row;
  wire       go = state == S_RUN && !hold;
  // tiles after this one in the row, counted down: whether this is the last one is
  // then known in advance
  reg  [6:0] cols_left, span;
  reg        last_col, narrow;
  wire       last_row = row == y1[9:3];

  // 1: the tile, and the edge values if it starts a row. 2: with the bias.
  // 3: the values step along the row, a tile at a time. 4: along the tile's top row
  // (inside the grid). 5: in the testers.
  reg  [7:1]      v;
  reg  [2:1]      start;
  reg  [6:0]      tx [1:7];
  reg  [6:0]      ty [1:7];
  reg  [3*EW-1:0] e1, e2, e3, e4, e5, e6, e7, e2_biased, e3_biased;
  wire [63:0]     covered;
  // 6: only what's inside the bounding box. 7: is anything left?
  reg  [7:0]      cols, rows;
  reg  [63:0]     mask6, mask7;
  reg             any7;

  tester_grid #(.EW(EW), .DW(DW)) grid (
    .clk(clk), .e_in(e3_biased), .dex(dex), .dey(dey), .covered(covered));

  integer i;
  always @(posedge clk) begin
    v <= reset ? 7'd0 : {v[6:1], go};
    start <= {start[1], row_start};
    tx[1] <= col; ty[1] <= row;
    for (i = 2; i <= 7; i = i + 1) begin tx[i] <= tx[i-1]; ty[i] <= ty[i-1]; end
    e1 <= e_row; e2 <= e1; e4 <= e3; e5 <= e4; e6 <= e5; e7 <= e6;
    for (i = 0; i < 3; i = i + 1) begin
      e2_biased[i*EW +: EW] <= e1[i*EW +: EW] + bias[i*EW +: EW];
      if (v[2]) begin
        e3[i*EW +: EW] <= start[2] ? e2[i*EW +: EW]
                 : e3[i*EW +: EW] + {{(EW-DW-3){dex[i*DW+DW-1]}}, dex[i*DW +: DW], 3'd0};
        e3_biased[i*EW +: EW] <= start[2] ? e2_biased[i*EW +: EW]
                 : e3_biased[i*EW +: EW] + {{(EW-DW-3){dex[i*DW+DW-1]}}, dex[i*DW +: DW], 3'd0};
      end
    end
    for (i = 0; i < 8; i = i + 1) begin
      cols[i] <= {tx[4], i[2:0]} >= x0 && {tx[4], i[2:0]} <= x1;
      rows[i] <= {ty[4], i[2:0]} >= y0 && {ty[4], i[2:0]} <= y1;
      mask6[i*8 +: 8] <= covered[i*8 +: 8] & cols & {8{rows[i]}};
    end
    mask7 <= mask6; any7 <= mask6 != 0;
    tile_tested <= go;
  end

  wire q_empty, q_quiet;
  assign tile_valid = !q_empty;
  // 8 more tiles can arrive after hold goes high
  assign tile_added = v[7] && any7;
  assign slot_we    = state == S_PREP;
  assign idle       = state == S_IDLE && q_quiet;
  sync_fifo #(.DW(4+64+14+3*EW), .LOG(4), .ROOM(9)) queue (
    .clk(clk), .reset(reset), .push(tile_added), .pop(tile_valid && tile_ready),
    .din({slot, mask7, tx[7], ty[7], e7}), .head({tile_slot, tile_mask, tile_x, tile_y, tile_e}),
    .empty(q_empty), .quiet(q_quiet), .nearly_full(hold));

  // Done once every tile has been tested. S_LAST gives quiet time to notice the last.
  reg quiet;
  assign tri_done = state == S_DRAIN && quiet;

  always @(posedge clk) begin
    quiet <= v == 0;
    if (reset) slot <= 4'd0; else if (state == S_IDLE && tri_valid && slot_free) slot <= slot + 4'd1;
    if (state == S_PREP) begin
      cols_left <= x1[9:3] - x0[9:3]; span <= x1[9:3] - x0[9:3];
      last_col <= x1[9:3] == x0[9:3]; narrow <= x1[9:3] == x0[9:3];
      col <= x0[9:3]; row <= y0[9:3]; row_start <= 1'b1; e_row <= e_first;
    end else if (go) begin
      row_start <= last_col;
      cols_left <= last_col ? span : cols_left - 7'd1; last_col <= last_col ? narrow : cols_left == 7'd1;
      col <= last_col ? x0[9:3] : col + 1'b1;
      if (last_col) begin
        row <= row + 1'b1;
        for (i = 0; i < 3; i = i + 1)
          e_row[i*EW +: EW] <= e_row[i*EW +: EW] + {{(EW-DW-3){dey[i*DW+DW-1]}}, dey[i*DW +: DW], 3'd0};
      end
    end
    if (reset) state <= S_IDLE;
    else case (state)
      S_IDLE:  if (tri_valid && slot_free) state <= S_PREP;
      S_PREP:  state <= S_RUN;
      S_RUN:   if (go && last_col && last_row) state <= S_LAST;
      S_LAST:  state <= S_DRAIN;
      default: if (quiet) state <= S_IDLE;
    endcase
  end
endmodule
