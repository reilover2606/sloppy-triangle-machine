// Sloppy triangles: moves a corner to the nearest place whose x and y are multiples of 2^wobbly pixels, so by up to half of that each way. 0: it stays.
//
// Triangles that share a corner still share it, so they don't come apart. Those smaller than that often have no area afterwards, and triangle_front drops
// them. Both the sorter and the pixel side move corners with this, so they agree. Positions are pixels with 4 fraction bits. Answers a clock later.
module corner_snap (
  input              clk,
  input      [2:0]   wobbly,
  input              stays,            // this triangle isn't to be moved
  input      [95:0]  in,               // six of 16 bits, signed
  output reg [95:0]  out
);
  // wobbly holds still for a whole picture, so these can take a clock
  reg  [10:0] half, low;               // half of the distance between places, and the bits below it, which go
  reg         off;
  always @(posedge clk) begin half <= 11'd8 << wobbly; low <= (11'd16 << wobbly) - 11'd1; off <= wobbly == 3'd0; end
  genvar g;
  generate
    for (g = 0; g < 6; g = g + 1) begin : g_one
      wire [15:0] v = in[g*16 +: 16];
      wire [16:0] up = {v[15], v} + {6'd0, half};
      wire [15:0] near = !v[15] && up[15] ? v : up[15:0];                // too far to the right for 16 bits: to the left instead
      always @(posedge clk) out[g*16 +: 16] <= off || stays ? v : near & ~{5'd0, low};
    end
  endgenerate
endmodule
