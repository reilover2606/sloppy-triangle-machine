// Visits every 8x8 tile in a triangle's bounding box, one per clock, and hands
// on the tiles that have at least one covered pixel.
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
  output reg [6:0]       tile_x, tile_y,
  output [3*EW-1:0]      tile_e,         // edge values at the tile's first pixel
  input                  pixels_idle,
  output                 tile_tested
);
  localparam S_IDLE = 2'd0, S_RUN = 2'd1, S_DRAIN = 2'd2;
  reg [1:0] state;

  reg  [3*EW-1:0] e_here, e_row;
  wire [3*EW-1:0] e_right, e_down, e_load;
  wire [3*EW-1:0] e_biased;
  wire [63:0] covered;

  wire last_col = tile_x == x1[9:3];
  wire last_row = tile_y == y1[9:3];
  wire go   = state == S_RUN && (!tile_valid || tile_ready);
  wire load = (state == S_IDLE && tri_valid) || (go && last_col && !last_row);
  wire step = go && !last_col;

  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      wire [EW-1:0] dx8 = {{(EW-DW-3){dex[k*DW+DW-1]}}, dex[k*DW +: DW], 3'd0};
      wire [EW-1:0] dy8 = {{(EW-DW-3){dey[k*DW+DW-1]}}, dey[k*DW +: DW], 3'd0};
      assign e_right[k*EW +: EW]  = e_here[k*EW +: EW] + dx8;
      assign e_down[k*EW +: EW]   = e_row[k*EW +: EW] + dy8;
      assign e_biased[k*EW +: EW] = e_load[k*EW +: EW] + bias[k*EW +: EW];
    end
  endgenerate
  assign e_load = state == S_IDLE ? e_first : e_down;

  tester_grid #(.EW(EW), .DW(DW)) grid (
    .clk(clk), .load(load), .step(step),
    .e_in(e_biased), .dex(dex), .dey(dey), .covered(covered));

  // the bounding box trims the grid at the triangle's outer tiles
  reg [7:0] cols, rows;
  integer i;
  always @* begin
    for (i = 0; i < 8; i = i + 1) begin
      cols[i] = {tile_x, i[2:0]} >= x0 && {tile_x, i[2:0]} <= x1;
      rows[i] = {tile_y, i[2:0]} >= y0 && {tile_y, i[2:0]} <= y1;
    end
  end
  genvar r;
  generate
    for (r = 0; r < 8; r = r + 1) begin : g_trim
      assign tile_mask[r*8 +: 8] = covered[r*8 +: 8] & cols & {8{rows[r]}};
    end
  endgenerate

  assign tile_valid  = state == S_RUN && tile_mask != 0;
  assign tile_e      = e_here;
  assign tile_tested = go;
  assign tri_done    = state == S_DRAIN && pixels_idle;

  always @(posedge clk) begin
    if (load) begin
      e_here <= e_load; e_row <= e_load;
    end else if (step) e_here <= e_right;
    if (reset) state <= S_IDLE;
    else case (state)
      S_IDLE: if (tri_valid) begin
        tile_x <= x0[9:3]; tile_y <= y0[9:3];
        state <= S_RUN;
      end
      S_RUN: if (go) begin
        if (!last_col) tile_x <= tile_x + 1'b1;
        else if (!last_row) begin
          tile_x <= x0[9:3]; tile_y <= tile_y + 1'b1;
        end else state <= S_DRAIN;
      end
      default: if (pixels_idle) state <= S_IDLE;
    endcase
  end
endmodule
