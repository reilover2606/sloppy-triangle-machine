// 64 pixel testers covering one 8x8 tile. Each step moves the whole grid one
// tile (8 pixels) to the right. covered[8*row + column] is the answer.
module tester_grid #(parameter EW = 36, parameter DW = 21) (
  input                  clk, load, step,
  input  [3*EW-1:0]      e_in,   // edge values at the tile's first pixel, bias included
  input  [3*DW-1:0]      dex,    // change per pixel to the right
  input  [3*DW-1:0]      dey,    // change per pixel down
  output [63:0]          covered
);
  wire signed [EW-1:0] e  [0:2];
  wire signed [EW-1:0] dx [0:2];
  wire signed [EW-1:0] dy [0:2];
  genvar k, i, j;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      assign e[k]  = e_in[k*EW +: EW];
      assign dx[k] = {{(EW-DW){dex[k*DW+DW-1]}}, dex[k*DW +: DW]};
      assign dy[k] = {{(EW-DW){dey[k*DW+DW-1]}}, dey[k*DW +: DW]};
    end
    for (j = 0; j < 8; j = j + 1) begin : g_row
      for (i = 0; i < 8; i = i + 1) begin : g_col
        localparam signed [EW-1:0] I = i;
        localparam signed [EW-1:0] J = j;
        pixel_tester #(.W(EW)) tester (
          .clk(clk), .load(load), .step(step),
          .e0_in(e[0] + I*dx[0] + J*dy[0]),
          .e1_in(e[1] + I*dx[1] + J*dy[1]),
          .e2_in(e[2] + I*dx[2] + J*dy[2]),
          .dx0(dx[0] <<< 3), .dx1(dx[1] <<< 3), .dx2(dx[2] <<< 3),
          .covered(covered[8*j+i]));
      end
    end
  endgenerate
endmodule
