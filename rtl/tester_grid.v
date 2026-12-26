// 64 pixel testers covering one 8x8 tile. Each step moves the whole grid one
// tile (8 pixels) to the right. covered[8*row + column] is the answer.
//
// Loading takes two clocks: first the edge values along the tile's top row, then
// the rows below. load and e_in come one clock before the testers load; step
// goes to them directly.
module tester_grid #(parameter EW = 36, parameter DW = 21) (
  input                  clk, load, step,
  input  [3*EW-1:0]      e_in,   // edge values at the tile's first pixel, bias included
  input  [3*DW-1:0]      dex,    // change per pixel to the right
  input  [3*DW-1:0]      dey,    // change per pixel down
  output [63:0]          covered
);
  reg         load_t;
  reg  [3*EW-1:0] top [0:7];     // top row of the tile
  reg  [3*EW-1:0] over [0:7];    // columns * dex, worked out once per triangle
  reg  [3*EW-1:0] down [0:7];    // rows * dey
  wire signed [EW-1:0] dx [0:2];
  wire signed [EW-1:0] dy [0:2];
  genvar k, i, j;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      assign dx[k] = {{(EW-DW){dex[k*DW+DW-1]}}, dex[k*DW +: DW]};
      assign dy[k] = {{(EW-DW){dey[k*DW+DW-1]}}, dey[k*DW +: DW]};
      always @(posedge clk) begin
        over[0][k*EW +: EW] <= 0;                    down[0][k*EW +: EW] <= 0;
        over[1][k*EW +: EW] <= dx[k];                down[1][k*EW +: EW] <= dy[k];
        over[2][k*EW +: EW] <= dx[k] <<< 1;          down[2][k*EW +: EW] <= dy[k] <<< 1;
        over[3][k*EW +: EW] <= (dx[k] <<< 1) + dx[k]; down[3][k*EW +: EW] <= (dy[k] <<< 1) + dy[k];
        over[4][k*EW +: EW] <= dx[k] <<< 2;          down[4][k*EW +: EW] <= dy[k] <<< 2;
        over[5][k*EW +: EW] <= (dx[k] <<< 2) + dx[k]; down[5][k*EW +: EW] <= (dy[k] <<< 2) + dy[k];
        over[6][k*EW +: EW] <= (dx[k] <<< 2) + (dx[k] <<< 1); down[6][k*EW +: EW] <= (dy[k] <<< 2) + (dy[k] <<< 1);
        over[7][k*EW +: EW] <= (dx[k] <<< 3) - dx[k]; down[7][k*EW +: EW] <= (dy[k] <<< 3) - dy[k];
      end
      for (i = 0; i < 8; i = i + 1) begin : g_top
        always @(posedge clk) top[i][k*EW +: EW] <= e_in[k*EW +: EW] + over[i][k*EW +: EW];
      end
    end
    for (j = 0; j < 8; j = j + 1) begin : g_row
      for (i = 0; i < 8; i = i + 1) begin : g_col
        pixel_tester #(.W(EW)) tester (
          .clk(clk), .load(load_t), .step(step),
          .e0_in(top[i][0*EW +: EW] + down[j][0*EW +: EW]),
          .e1_in(top[i][1*EW +: EW] + down[j][1*EW +: EW]),
          .e2_in(top[i][2*EW +: EW] + down[j][2*EW +: EW]),
          .dx0(dx[0] <<< 3), .dx1(dx[1] <<< 3), .dx2(dx[2] <<< 3),
          .covered(covered[8*j+i]));
      end
    end
  endgenerate
  always @(posedge clk) load_t <= load;
endmodule
