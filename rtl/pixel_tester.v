// Tests one pixel against three edges.
//
// This began as the starter circuit from the write-up, which kept three edge values
// and stepped them along. The 64 testers of a tile always step together, though, so now
// one shared set of values steps, in tile_walker. A tester adds up what its row and
// its column contribute, and keeps only the signs: 3 registers instead of 100.
module pixel_tester #(parameter W = 36) (
  input                 clk,
  input  signed [W-1:0] e0_col, e1_col, e2_col, // edge values at the top of the pixel's column
  input  signed [W-1:0] e0_row, e1_row, e2_row, // what the rows down to the pixel add
  output                covered                 // a clock later
);
  wire signed [W-1:0] e0 = e0_col + e0_row, e1 = e1_col + e1_row, e2 = e2_col + e2_row;
  reg  outside0, outside1, outside2;
  // the top bit is the sign: all three must be non-negative
  always @(posedge clk) begin outside0 <= e0[W-1]; outside1 <= e1[W-1]; outside2 <= e2[W-1]; end
  assign covered = ~(outside0 | outside1 | outside2);
endmodule
