// The color of a square: the light at its first pixel times that one's texel. And the corrector's judgement: which of the others are on a texel that's too far
// off for them to have that color too. Those go back, to be visited by themselves.
//
// How far off a pixel would be: the difference between its texel and the first one's, in whichever of red, green and blue it's largest, times how bright the
// color came out, over how bright the texel is. So the same texels may differ more in the dark. Answers 8 clocks later, a new square every clock.
module square_colors (
  input              clk,
  input              textured, holes, glows, fine,
  input      [7:0]   colors,         // how far off they may be, of 255. 255: anything goes, but not a hole or a glow in place of something else
  input      [23:0]  rgb,            // light: 128 leaves the texel as it is
  input      [9:0]   look,           // {it only adds light, it's a shadow, how much it hides, or 0 for solid}
  input      [3:0]   mask,
  input      [3:0]   stray,          // pixels whose texel isn't at hand
  input      [3:0]   beside, below,  // which of the four texels each pixel is on
  input      [127:0] texels,         // {both, below, beside, the first one's}
  output reg [3:0]   keep,           // pixels to write
  output reg [3:0]   back,           // pixels to send back
  output reg [23:0]  out_rgb,        // for see-through things, what is added
  output reg [7:0]   out_hides
);
  integer i, k;
  function [7:0] apart(input [7:0] a, input [7:0] b);
    apart = a > b ? a - b : b - a;
  endfunction
  function [7:0] most(input [7:0] a, input [7:0] b, input [7:0] c);
    most = a > b ? (a > c ? a : c) : (b > c ? b : c);
  endfunction
  wire [3:0]  others = mask & (mask - 4'd1);
  // 1: each pixel's texel
  reg  [31:0] t1 [0:3];
  reg  [31:0] a1;
  reg  [23:0] rgb1, rgb2;
  reg  [3:0]  others1, others2, stray1, wrong2, wrong3;
  reg         textured1, holes1, glows1;
  // 2: differences. 3: the largest, and the color
  reg  [23:0] d2 [0:3];
  reg  [7:0]  d3 [0:3];
  reg  [7:0]  d4 [0:3];
  reg  [7:0]  d5 [0:3];
  reg  [23:0] a2;
  reg  [7:0]  top3, top4, top5, bright5;
  reg  [15:0] lit3 [0:2];
  reg  [23:0] c4, c5;
  reg         hole2;
  // 5: how bright. 6: both sides of the comparison, without dividing. 7: the answer
  reg  [15:0] off6 [0:3];
  reg  [16:0] may6;
  reg  [15:0] part5 [0:2];
  reg  [16:0] part6 [0:2];
  reg  [8:0]  share4;
  reg  [3:0]  others6, others7, over7;
  reg  [23:0] added7;
  wire [3:0]  mask7, wrong7, others5;
  wire        hole7, see7;
  wire [7:0]  hides7, limit5;
  wire [9:0]  look3;
  wire        any5;
  reg         any6;
  delay #(.DW(4), .N(7)) hold_mask (.clk(clk), .d(mask), .q(mask7));
  delay #(.DW(4), .N(3)) hold_others (.clk(clk), .d(others2), .q(others5));
  delay #(.DW(4), .N(4)) hold_wrong (.clk(clk), .d(wrong3), .q(wrong7));
  delay #(.DW(1), .N(5)) hold_hole (.clk(clk), .d(hole2), .q(hole7));
  delay #(.DW(10), .N(3)) hold_look (.clk(clk), .d(look), .q(look3));
  delay #(.DW(9), .N(4)) hold_hides (.clk(clk), .d({look3[7:0] != 8'd0, look3[9] ? 8'd0 : look3[7:0]}), .q({see7, hides7}));
  delay #(.DW(9), .N(5)) hold_limit (.clk(clk), .d({colors == 8'd255 && !fine, fine ? 8'd0 : colors}), .q({any5, limit5}));
  always @(posedge clk) begin
    a1 <= textured ? texels[31:0] : 32'hff808080; rgb1 <= rgb; others1 <= textured ? others : 4'd0; stray1 <= stray;
    textured1 <= textured; holes1 <= holes && textured; glows1 <= glows && textured;
    for (i = 0; i < 4; i = i + 1) t1[i] <= texels[{below[i], beside[i], 5'd0} +: 32];

    hole2 <= holes1 && !a1[31]; others2 <= others1; a2 <= a1[23:0];
    rgb2 <= glows1 && !a1[24] ? {3{8'd128}} : rgb1;
    for (i = 0; i < 4; i = i + 1) begin
      for (k = 0; k < 3; k = k + 1) d2[i][k*8 +: 8] <= holes1 && !a1[31] ? 8'd0 : apart(a1[k*8 +: 8], t1[i][k*8 +: 8]);
      wrong2[i] <= textured1 && (stray1[i] || (holes1 && (a1[31] ^ t1[i][31])) || (glows1 && (a1[24] ^ t1[i][24])));
      d3[i] <= most(d2[i][7:0], d2[i][15:8], d2[i][23:16]); d4[i] <= d3[i]; d5[i] <= d4[i];
      off6[i] <= {8'd0, d5[i]} * {8'd0, bright5};
      over7[i] <= !any6 && {1'b0, off6[i]} >= may6;
    end
    wrong3 <= wrong2;
    for (k = 0; k < 3; k = k + 1) begin
      lit3[k] <= {8'd0, a2[k*8 +: 8]} * {8'd0, rgb2[k*8 +: 8]};
      c4[k*8 +: 8] <= lit3[k][15] ? 8'd255 : lit3[k][14:7];
      part5[k] <= {8'd0, c4[k*8 +: 8]} * {8'd0, share4[7:0]};
      part6[k] <= {1'b0, share4_is_all5 ? {c5[k*8 +: 8], 8'd0} : part5[k]} + 17'd128;
      added7[k*8 +: 8] <= part6[k][15:8];
    end
    c5 <= c4; share4 <= look3[7:0] == 8'd0 ? 9'd256 : {1'b0, look3[7:0]} + {8'd0, look3[7]}; share4_is_all5 <= share4[8];
    top3 <= most(a2[7:0], a2[15:8], a2[23:16]); top4 <= top3; top5 <= top4 == 8'd0 ? 8'd1 : top4;
    bright5 <= most(c4[7:0], c4[15:8], c4[23:16]) == 8'd0 ? 8'd1 : most(c4[7:0], c4[15:8], c4[23:16]);
    may6 <= ({9'd0, limit5} + 17'd1) * {9'd0, top5}; any6 <= any5;
    others6 <= others5; others7 <= others6;

    back <= others7 & (wrong7 | over7);
    keep <= hole7 || (see7 && hides7 == 8'd0 && added7 == 24'd0) ? 4'd0 : mask7 & ~(others7 & (wrong7 | over7));
    out_rgb <= added7; out_hides <= hides7;
  end
  reg share4_is_all5;
endmodule
