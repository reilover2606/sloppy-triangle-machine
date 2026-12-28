// Writes finished pieces of 64x64 pixels to the picture in memory, one burst for each of a piece's rows.
//
// square_machine sends four pixels a clock, in the order it keeps them: a pair of blocks of 8x8, then the next pair to the right. So a row of blocks, 64x8
// pixels, is put together here before it goes out. There's room for two: one fills up while the other goes.
//
// A pixel is 4 bytes: blue, green, red, and how much background shows through from 0 to 255 (256 is stored as 255). Rows are a whole number of pieces wide.
module piece_writer #(parameter COLS = 16) (
  input              clk, reset,
  input      [31:0]  base,             // a multiple of 4096
  input      [3:0]   col, row,         // which piece
  output             pix_hold,         // see square_machine
  input              pix_row,
  input      [1:0]   pix_valid,
  input      [23:0]  pix_at,
  input      [95:0]  pix_rgb,
  input      [35:0]  pix_back,
  output             idle,
  // see burst_writer
  input              hold,
  output reg         addr_push,
  output reg [31:0]  addr,
  output reg         data_push,
  output reg [127:0] data,
  output reg         data_last
);
  genvar g, h;
  reg  [1:0]  room;                    // rows of blocks that nothing is in, or on its way to
  reg         in_bank, out_bank;
  reg  [1:0]  full;
  reg  [31:0] line [0:1];              // the first of the 8 rows, in the picture, counted in bursts
  wire        ends = pix_valid[0] && (&pix_at[8:7]) && pix_at[6] && (&pix_at[5:4]) && (&pix_at[2:1]);      // the last square's lower half
  wire [31:0] first = {22'd0, row, pix_at[11:9], 3'd0} * COLS + {28'd0, col};
  reg         out;                     // a burst is on its way
  reg  [2:0]  y;
  reg  [3:0]  beat;
  wire        last = out && beat == 4'd15;
  reg         go1, last1;
  assign      pix_hold = room == 2'd0;
  assign      idle = room == 2'd2 && !addr_push && !data_push && !go1;
  // four memories, by the column's bits 3 and 1: every clock two pixels go into one of the first two, and two into one of the others
  wire [127:0] q;
  generate
    for (g = 0; g < 2; g = g + 1) begin : g_block
      wire         lane = pix_at[3] != g[0];           // which of the lines has this one
      wire [11:0]  at = pix_at[lane*12 +: 12];
      wire [47:0]  rgb = pix_rgb[lane*48 +: 48];
      wire [17:0]  back = pix_back[lane*18 +: 18];
      wire [63:0]  two = {back[17] ? 8'd255 : back[16:9], rgb[47:24], back[8] ? 8'd255 : back[7:0], rgb[23:0]};
      for (h = 0; h < 2; h = h + 1) begin : g_half
        reg [63:0] mem [0:127];
        reg [63:0] q1;
        always @(posedge clk) begin
          if (pix_valid[0] && at[1] == h[0]) mem[{in_bank, at[8:6], at[5:4], at[2]}] <= two;
          q1 <= mem[{out_bank, y, beat[3:2], beat[0]}];
        end
      end
    end
  endgenerate
  reg         which1;
  assign      q = which1 ? {g_block[1].g_half[1].q1, g_block[1].g_half[0].q1} : {g_block[0].g_half[1].q1, g_block[0].g_half[0].q1};
  wire        begins = !out && full[out_bank] && !hold;
  wire        empties = last && y == 3'd7;
  always @(posedge clk) begin
    if (pix_valid[0]) line[in_bank] <= first;
    addr_push <= !reset && begins; addr <= base + {line[out_bank][23:0] + {21'd0, y} * COLS[23:0], 8'd0};
    go1 <= !reset && out; last1 <= last; which1 <= beat[1];
    data_push <= !reset && go1; data_last <= last1; data <= q;
    if (reset) begin room <= 2'd2; in_bank <= 1'b0; out_bank <= 1'b0; full <= 2'd0; out <= 1'b0; y <= 3'd0; beat <= 4'd0; end
    else begin
      room <= room - {1'b0, pix_row} + {1'b0, empties};
      if (ends) begin full[in_bank] <= 1'b1; in_bank <= !in_bank; end
      if (empties) begin full[out_bank] <= 1'b0; out_bank <= !out_bank; end
      if (begins) out <= 1'b1; else if (last) out <= 1'b0;
      if (out) beat <= beat + 4'd1;
      if (last) y <= y + 3'd1;
    end
  end
endmodule
