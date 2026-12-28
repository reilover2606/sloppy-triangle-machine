// Unpacks a row of four texels from a squeezed block: 8 bytes for 4x4 texels, instead of 64. Everything else passes
// through. Answers 6 clocks later. engine/squeeze.h makes these blocks, and so does anything that makes BC1 (DXT1) textures.
//
//   bytes 0 to 3: two colors, a and b, with 5 bits of red, 6 of green and 5 of blue, red highest
//   bytes 4 to 7: 2 bits for each texel, row by row
//
// If a > b, a texel is a, b, (2a + b) / 3 or (a + 2b) / 3. If not, it's a, b, (a + b) / 2 or a hole. The fourth byte is then even
// for all but a, so in a texture with glow, those glow. A hole has a's color, which only shows where there can be no holes.
module unsqueeze (
  input              clk,
  input              squeezed,
  input              upper,            // the block is in the upper half of data
  input      [1:0]   row,
  input      [127:0] data,
  output reg [127:0] texels
);
  reg  [63:0]  block1;
  reg  [1:0]   row1;
  reg          three2;                 // the kind with holes
  reg  [7:0]   which2;
  wire         three5, squeezed5;
  wire [7:0]   which5;
  wire [127:0] data5;
  always @(posedge clk) begin
    block1 <= upper ? data[127:64] : data[63:0]; row1 <= row;
    three2 <= block1[15:0] <= block1[31:16]; which2 <= block1[32 + row1*8 +: 8];
  end
  delay #(.DW(129), .N(5)) hold_data (.clk(clk), .d({squeezed, data}), .q({squeezed5, data5}));
  delay #(.DW(9), .N(3)) hold_which (.clk(clk), .d({three2, which2}), .q({three5, which5}));
  wire [31:0]  colors5 [0:2];          // the four choices, for blue, green and red
  genvar k, i;
  reg three3, three4;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_color
      reg  [7:0]  a2, b2, a3, b3, a4, b4, half3, half4, x5, y5, a5, b5;
      reg  [9:0]  x3, y3;              // 2a + b, a + 2b
      reg  [12:0] x4, y4;              // five times that; and 17 times that is 85 times, close to 256 / 3
      wire [17:0] x = {1'b0, x4, 4'd0} + {5'd0, x4} + 18'd255, y = {1'b0, y4, 4'd0} + {5'd0, y4} + 18'd255;
      always @(posedge clk) begin
        a2 <= k == 0 ? {block1[4:0], block1[4:2]} : k == 1 ? {block1[10:5], block1[10:9]} : {block1[15:11], block1[15:13]};
        b2 <= k == 0 ? {block1[20:16], block1[20:18]} : k == 1 ? {block1[26:21], block1[26:25]} : {block1[31:27], block1[31:29]};
        x3 <= {1'b0, a2, 1'b0} + {2'd0, b2}; y3 <= {1'b0, b2, 1'b0} + {2'd0, a2}; a3 <= a2; b3 <= b2;
        half3 <= (a2 & b2) + ((a2 ^ b2) >> 1);
        x4 <= {3'd0, x3} + {1'b0, x3, 2'd0}; y4 <= {3'd0, y3} + {1'b0, y3, 2'd0}; a4 <= a3; b4 <= b3; half4 <= half3;
        x5 <= three4 ? half4 : x[15:8]; y5 <= three4 ? a4 : y[15:8]; a5 <= a4; b5 <= b4;
      end
      assign colors5[k] = {y5, x5, b5, a5};
    end
    for (i = 0; i < 4; i = i + 1) begin : g_texel
      wire [1:0] w = which5[i*2 +: 2];
      always @(posedge clk)
        texels[i*32 +: 32] <= !squeezed5 ? data5[i*32 +: 32]
          : {!three5 || w == 2'd0 ? 8'hff : w == 2'd3 ? 8'h00 : 8'hfe, colors5[2][w*8 +: 8], colors5[1][w*8 +: 8], colors5[0][w*8 +: 8]};
    end
  endgenerate
  always @(posedge clk) begin three3 <= three2; three4 <= three3; end
endmodule
