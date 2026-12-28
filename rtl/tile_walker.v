// Visits every 8x8 tile in a triangle's bounding box, one per clock, and queues
// up the tiles that have at least one covered pixel. The next triangle follows right behind, or two clocks
// after the last one began if that had only one tile. So the numbers that a stage needs move along with the tiles.
module tile_walker #(parameter EW = 36, parameter DW = 21, parameter SL = 5) (
  input                  clk, reset,
  input                  tri_empty,      // a queue of triangles, see triangle_setup
  output                 tri_pop,
  input  [9:0]           x0, x1, y0, y1,
  input  [3*EW-1:0]      e_first, bias,
  input  [3*DW-1:0]      dex, dey,
  output                 tile_valid,
  input                  tile_ready,
  output [63:0]          tile_mask,
  output [6:0]           tile_x, tile_y,
  output [3*EW-1:0]      tile_e,         // edge values at the tile's first pixel
  // Every triangle gets one of 2^SL slots in the pixel pipes' tables, in turn.
  output [SL-1:0]        tile_slot,
  output reg [SL-1:0]    slot,           // the next one to use
  input                  slot_free,      // it isn't in use. Right two clocks after slot changes
  output reg             slot_we,        // time to fill this one with what's still at the queue's head
  output reg [SL-1:0]    slot_filled,
  output                 tile_added,     // this slot has one more tile
  output     [SL-1:0]    slot_added,
  output                 idle,           // no tiles in here
  output                 walking,        // this slot's triangle can get more tiles; for up to 9 clocks after that, some still come
  output     [SL-1:0]    walking_slot,
  output reg             tile_tested
);
  // The triangle being visited, and which of its tiles is next. The stages below never stop, so when the queue is
  // nearly full it's this that waits.
  wire       hold;
  reg        busy, head_ok;
  reg  [39:0]     box;                   // {x0, x1, y0, y1}
  reg  [3*EW-1:0] shift;                 // the bias
  reg  [3*DW-1:0] right, below;
  reg  [SL-1:0]   mine;                  // its slot
  reg  [6:0] col, row;
  reg        row_start;
  reg  [3*EW-1:0] e_row;
  wire       go = busy && !hold;
  assign     walking = busy;
  assign     walking_slot = mine;
  // tiles after this one in the row, and rows after this one, counted down: whether this is the last one is
  // then known in advance
  reg  [6:0] cols_left, span, rows_left;
  reg        last_col, narrow, last_row;
  wire       next = head_ok && slot_free && (!busy || (go && last_col && last_row));
  assign     tri_pop = next;
  wire [6:0] wide = x1[9:3] - x0[9:3], high = y1[9:3] - y0[9:3];

  // the same numbers for the stages that use them, that many clocks later
  wire [3*EW-1:0] shift1;
  wire [3*DW-1:0] right2, below3;
  wire [39:0]     box4;
  delay #(.DW(3*EW), .N(1)) hold_shift (.clk(clk), .d(shift), .q(shift1));
  delay #(.DW(3*DW), .N(2)) hold_right (.clk(clk), .d(right), .q(right2));
  delay #(.DW(3*DW), .N(3)) hold_below (.clk(clk), .d(below), .q(below3));
  delay #(.DW(40), .N(4))   hold_box   (.clk(clk), .d(box),   .q(box4));
  delay #(.DW(SL), .N(7))   hold_slot  (.clk(clk), .d(mine),  .q(slot_added));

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
    .clk(clk), .e_in(e3_biased), .dex(right2), .dey(below3), .covered(covered));

  integer i;
  always @(posedge clk) begin
    v <= reset ? 7'd0 : {v[6:1], go};
    start <= {start[1], row_start};
    tx[1] <= col; ty[1] <= row;
    for (i = 2; i <= 7; i = i + 1) begin tx[i] <= tx[i-1]; ty[i] <= ty[i-1]; end
    e1 <= e_row; e2 <= e1; e4 <= e3; e5 <= e4; e6 <= e5; e7 <= e6;
    for (i = 0; i < 3; i = i + 1) begin
      e2_biased[i*EW +: EW] <= e1[i*EW +: EW] + shift1[i*EW +: EW];
      if (v[2]) begin
        e3[i*EW +: EW] <= start[2] ? e2[i*EW +: EW]
                 : e3[i*EW +: EW] + {{(EW-DW-3){right2[i*DW+DW-1]}}, right2[i*DW +: DW], 3'd0};
        e3_biased[i*EW +: EW] <= start[2] ? e2_biased[i*EW +: EW]
                 : e3_biased[i*EW +: EW] + {{(EW-DW-3){right2[i*DW+DW-1]}}, right2[i*DW +: DW], 3'd0};
      end
    end
    for (i = 0; i < 8; i = i + 1) begin
      cols[i] <= {tx[4], i[2:0]} >= box4[39:30] && {tx[4], i[2:0]} <= box4[29:20];
      rows[i] <= {ty[4], i[2:0]} >= box4[19:10] && {ty[4], i[2:0]} <= box4[9:0];
      mask6[i*8 +: 8] <= covered[i*8 +: 8] & cols & {8{rows[i]}};
    end
    mask7 <= mask6; any7 <= mask6 != 0;
    tile_tested <= go;
  end

  wire q_empty, q_quiet;
  assign tile_valid = !q_empty;
  // 8 more tiles can arrive after hold goes high
  assign tile_added = v[7] && any7;
  assign idle       = !busy && v == 0 && q_quiet;
  sync_fifo #(.DW(SL+64+14+3*EW), .LOG(4), .ROOM(9)) queue (
    .clk(clk), .reset(reset), .push(tile_added), .pop(tile_valid && tile_ready),
    .din({slot_added, mask7, tx[7], ty[7], e7}), .head({tile_slot, tile_mask, tile_x, tile_y, tile_e}),
    .empty(q_empty), .quiet(q_quiet), .nearly_full(hold));

  always @(posedge clk) begin
    head_ok <= !reset && !tri_empty && !next;
    slot_we <= !reset && next; slot_filled <= slot;
    if (reset) slot <= 0; else if (next) slot <= slot + 1'b1;
    if (reset) busy <= 1'b0; else if (next) busy <= 1'b1; else if (go && last_col && last_row) busy <= 1'b0;
    if (next) begin
      box <= {x0, x1, y0, y1}; shift <= bias; right <= dex; below <= dey; mine <= slot;
      cols_left <= wide; span <= wide; last_col <= wide == 7'd0; narrow <= wide == 7'd0;
      rows_left <= high; last_row <= high == 7'd0;
      col <= x0[9:3]; row <= y0[9:3]; row_start <= 1'b1; e_row <= e_first;
    end else if (go) begin
      row_start <= last_col;
      cols_left <= last_col ? span : cols_left - 7'd1; last_col <= last_col ? narrow : cols_left == 7'd1;
      col <= last_col ? box[39:33] : col + 1'b1;
      if (last_col) begin
        row <= row + 1'b1; rows_left <= rows_left - 7'd1; last_row <= rows_left == 7'd1;
        for (i = 0; i < 3; i = i + 1)
          e_row[i*EW +: EW] <= e_row[i*EW +: EW] + {{(EW-DW-3){below[i*DW+DW-1]}}, below[i*DW +: DW], 3'd0};
      end
    end
  end
endmodule
