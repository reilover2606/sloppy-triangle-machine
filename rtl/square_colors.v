// The color of a square: the corners' color at its first pixel, times that one's texel, times or plus what a light map or a shine says. And the corrector's judgement: which of the others are on a texel that's too far
// off for them to have that color too. Those go back, to be visited by themselves.
//
// How far off a pixel would be: the difference between its texel and the first one's, in whichever of red, green and blue it's largest, times how bright the
// color came out, over how bright the texel is. So the same texels may differ more in the dark. Answers 10 clocks later, a new square every clock.
module square_colors (
  input              clk,
  input              textured, holes, glows, fine,
  input      [7:0]   colors,         // how far off they may be, of 255. 255: anything goes, but not a hole or a glow in place of something else
  input      [23:0]  rgb,            // from the corners: 128 leaves the texel as it is
  input      [23:0]  light,          // and so does 128 here,
  input              adds,           // or it's added
  input              veiled,         // a picture says how much it hides,
  input      [7:0]   veil,           // and this is what that says. See light_blend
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
  reg  [7:0]  d6 [0:3];
  reg  [7:0]  d7 [0:3];
  reg  [23:0] a2;
  reg  [7:0]  top3, top4, top5, top6, top7, bright7;
  reg  [15:0] lit3 [0:2];
  reg  [23:0] c4, c6, c7;
  reg  [23:0] light1, light2, light3, light4;
  reg  [4:1]  add;
  reg  [15:0] lit5 [0:2];
  reg  [8:0]  sum5 [0:2];
  reg         add5;
  reg         hole2;
  // 5, 6: with the light. 7: how bright. 8: both sides of the comparison, without dividing. 9: the answer
  reg  [15:0] off8 [0:3];
  reg  [16:0] may8;
  reg  [15:0] part7 [0:2];
  reg  [16:0] part8 [0:2];
  reg  [8:0]  share6;
  reg         all_of_it7;
  reg  [3:0]  others8, others9, over9;
  reg  [23:0] added9;
  wire [3:0]  mask9, wrong9, others7;
  wire        hole9, see9;
  wire [7:0]  hides9, limit7;
  wire [9:0]  look5;
  wire [8:0]  veil5;
  wire        any7;
  reg         any8;
  delay #(.DW(4), .N(9)) hold_mask (.clk(clk), .d(mask), .q(mask9));
  delay #(.DW(4), .N(5)) hold_others (.clk(clk), .d(others2), .q(others7));
  delay #(.DW(4), .N(6)) hold_wrong (.clk(clk), .d(wrong3), .q(wrong9));
  delay #(.DW(1), .N(7)) hold_hole (.clk(clk), .d(hole2), .q(hole9));
  delay #(.DW(19), .N(5)) hold_look (.clk(clk), .d({veiled, veil, look}), .q({veil5, look5}));
  delay #(.DW(9), .N(4)) hold_hides (.clk(clk), .d({look5[7:0] != 8'd0, veil5[8] ? veil5[7:0] : look5[9] ? 8'd0 : look5[7:0]}), .q({see9, hides9}));
  delay #(.DW(9), .N(7)) hold_limit (.clk(clk), .d({colors == 8'd255 && !fine, fine ? 8'd0 : colors}), .q({any7, limit7}));
  wire [7:0]  brightest = most(c6[7:0], c6[15:8], c6[23:16]);
  always @(posedge clk) begin
    a1 <= textured ? texels[31:0] : 32'hff808080; rgb1 <= rgb; others1 <= textured ? others : 4'd0; stray1 <= stray;
    textured1 <= textured; holes1 <= holes && textured; glows1 <= glows && textured;
    for (i = 0; i < 4; i = i + 1) t1[i] <= texels[{below[i], beside[i], 5'd0} +: 32];
    light1 <= light; add <= {add[3:2], add[1] && !(glows1 && !a1[24]), adds};

    hole2 <= holes1 && !a1[31]; others2 <= others1; a2 <= a1[23:0];
    if (glows1 && !a1[24]) begin rgb2 <= {3{8'd128}}; light2 <= {3{8'd128}}; end else begin rgb2 <= rgb1; light2 <= light1; end
    light3 <= light2; light4 <= light3; add5 <= add[4];
    for (i = 0; i < 4; i = i + 1) begin
      for (k = 0; k < 3; k = k + 1) d2[i][k*8 +: 8] <= holes1 && !a1[31] ? 8'd0 : apart(a1[k*8 +: 8], t1[i][k*8 +: 8]);
      wrong2[i] <= textured1 && (stray1[i] || (holes1 && (a1[31] ^ t1[i][31])) || (glows1 && (a1[24] ^ t1[i][24])));
      d3[i] <= most(d2[i][7:0], d2[i][15:8], d2[i][23:16]); d4[i] <= d3[i]; d5[i] <= d4[i]; d6[i] <= d5[i]; d7[i] <= d6[i];
      off8[i] <= {8'd0, d7[i]} * {8'd0, bright7};
      over9[i] <= !any8 && {1'b0, off8[i]} >= may8;
    end
    wrong3 <= wrong2;
    for (k = 0; k < 3; k = k + 1) begin
      lit3[k] <= {8'd0, a2[k*8 +: 8]} * {8'd0, rgb2[k*8 +: 8]};
      c4[k*8 +: 8] <= lit3[k][15] ? 8'd255 : lit3[k][14:7];
      lit5[k] <= {8'd0, c4[k*8 +: 8]} * {8'd0, light4[k*8 +: 8]}; sum5[k] <= {1'b0, c4[k*8 +: 8]} + {1'b0, light4[k*8 +: 8]};
      c6[k*8 +: 8] <= (add5 ? sum5[k][8] : lit5[k][15]) ? 8'd255 : add5 ? sum5[k][7:0] : lit5[k][14:7];
      part7[k] <= {8'd0, c6[k*8 +: 8]} * {8'd0, share6[7:0]};
      part8[k] <= {1'b0, all_of_it7 ? {c7[k*8 +: 8], 8'd0} : part7[k]} + 17'd128;
      added9[k*8 +: 8] <= part8[k][15:8];
    end
    c7 <= c6; share6 <= look5[7:0] == 8'd0 ? 9'd256 : {1'b0, look5[7:0]} + {8'd0, look5[7]}; all_of_it7 <= share6[8];
    top3 <= most(a2[7:0], a2[15:8], a2[23:16]); top4 <= top3; top5 <= top4 == 8'd0 ? 8'd1 : top4; top6 <= top5; top7 <= top6;
    bright7 <= brightest == 8'd0 ? 8'd1 : brightest;
    may8 <= ({9'd0, limit7} + 17'd1) * {9'd0, top7}; any8 <= any7;
    others8 <= others7; others9 <= others8;

    back <= others9 & (wrong9 | over9);
    keep <= hole9 || (see9 && hides9 == 8'd0 && added9 == 24'd0) ? 4'd0 : mask9 & ~(others9 & (wrong9 | over9));
    out_rgb <= added9; out_hides <= hides9;
  end
endmodule
