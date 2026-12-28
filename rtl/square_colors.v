// The colors of a square: each pixel's own, from the four texels that are at hand. The corners' color and the light are the first pixel's, for all of them. And the
// corrector's judgement: which of the others are too far from those four texels. They go back, to be visited by themselves.
//
// Without blending, that's every pixel that is on none of the four. With it, a pixel outside of them got the color at their edge. How far off that would be: the largest
// difference among the four, times how far outside it is, times how bright the first pixel came out, over how bright its texel is. So the same texels may differ
// more in the dark. Writing has its shape in what veils it, which is the first pixel's for all. So if it's marked as fine, all the others go back. Answers 19 clocks later, a new square every clock.
module square_colors (
  input              clk,
  input              blend,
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
  input      [35:0]  over,           // blended: how far outside each is, 0 to 256
  input      [35:0]  beside, below,  // where each is between the four texels, 0 to 256
  input      [127:0] texels,         // {both, below, beside, the first one's}
  output reg [3:0]   keep,           // pixels to write
  output reg [3:0]   back,           // pixels to send back
  output reg [95:0]  out_rgb,        // for see-through things, what is added
  output reg [7:0]   out_hides
);
  integer i, k;
  genvar  g;
  function [7:0] most(input [7:0] a, input [7:0] b, input [7:0] c);
    most = a > b ? (a > c ? a : c) : (b > c ? b : c);
  endfunction
  function [7:0] least(input [7:0] a, input [7:0] b);
    least = a < b ? a : b;
  endfunction
  function [7:0] larger(input [7:0] a, input [7:0] b);
    larger = a > b ? a : b;
  endfunction
  function [23:0] one_of(input [95:0] all, input [1:0] which);   // and not all[which*24 +: 24], which can become a multiplier
    case (which) 2'd0: one_of = all[23:0]; 2'd1: one_of = all[47:24]; 2'd2: one_of = all[71:48]; default: one_of = all[95:72]; endcase
  endfunction
  function [1:0] lowest(input [3:0] m);
    lowest = m[0] ? 2'd0 : m[1] ? 2'd1 : m[2] ? 2'd2 : 2'd3;
  endfunction

  // A number after a name is the clock, but from "rgb6" on it is one less than the real one, all alike
  // ------------------------------------------------ 1 to 6: texels. 7 to 15: colors
  wire [95:0] rgb6, lit12, rgb15, rgb17;
  wire [3:0]  solid6, plain6;
  reg  [95:0] texel7;
  reg  [3:0]  hole7, glow7;
  wire [2:0]  kind6;                 // {textured, glows, holes}
  wire [23:0] corner7, light7;
  wire        adds7;
  wire [17:0] veil5;
  reg  [8:0]  share6, share7;
  delay #(.DW(3), .N(7))  hold_kind (.clk(clk), .d({textured, glows, holes}), .q(kind6));
  delay #(.DW(49), .N(8)) hold_light (.clk(clk), .d({adds, light, rgb}), .q({adds7, light7, corner7}));
  delay #(.DW(18), .N(6)) hold_look (.clk(clk), .d({veiled, veil, look[9], look[7:0]}), .q(veil5));
  delay #(.DW(96), .N(2)) hold_rgb (.clk(clk), .d(rgb15), .q(rgb17));
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_pixel
      texel_blend mix (.clk(clk), .holes(holes), .texels(texels), .fu(beside[g*9 +: 9]), .fv(below[g*9 +: 9]), .rgb(rgb6[g*24 +: 24]), .solid(solid6[g]), .plain(plain6[g]));
      pixel_color color (.clk(clk), .texel(texel7[g*24 +: 24]), .glows(glow7[g]), .rgb(corner7), .light(light7), .adds(adds7), .share(share7), .lit(lit12[g*24 +: 24]), .out(rgb15[g*24 +: 24]));
    end
  endgenerate
  always @(posedge clk) begin
    for (i = 0; i < 4; i = i + 1) texel7[i*24 +: 24] <= kind6[2] ? rgb6[i*24 +: 24] : 24'h808080;
    hole7 <= {4{kind6[2] && kind6[0]}} & ~solid6; glow7 <= {4{kind6[2] && kind6[1]}} & ~plain6;
    share6 <= veil5[7:0] == 8'd0 ? 9'd256 : {1'b0, veil5[7:0]} + {8'd0, veil5[7]}; share7 <= share6;
  end

  // ------------------------------------------------ how far off. 1 to 4: the largest difference. 5: times how far outside
  reg  [23:0] hi1 [0:1];
  reg  [23:0] lo1 [0:1];
  reg  [23:0] hi2, lo2, d3;
  reg  [7:0]  spread4;
  reg  [16:0] far5 [0:3];
  reg  [31:0] far6;
  wire [35:0] over4;
  reg  [3:0]  wrong1;
  wire [3:0]  opaque = {texels[127], texels[95], texels[63], texels[31]}, dull = {texels[120], texels[88], texels[56], texels[24]};
  wire        mixed = (holes && opaque != 4'd0 && opaque != 4'd15) || (glows && dull != 4'd0 && dull != 4'd15);
  delay #(.DW(36), .N(4)) hold_over (.clk(clk), .d(blend ? over : 36'd0), .q(over4));
  // 8, 13: the first pixel's texel and color. 14: how bright. 16: both sides of the comparison, without dividing. 17: the answer
  wire [1:0]  first7, first12;
  reg  [23:0] mine8, lit13;
  wire [23:0] mine13;
  wire [31:0] far15;
  wire        none14;
  reg  [7:0]  top14, bright14, top15, bright15;
  wire [8:0]  limit15;
  reg  [15:0] off16 [0:3];
  reg  [16:0] may16;
  reg         any16;
  reg  [3:0]  over17;
  wire [3:0]  wrong17, mask17, others17, hole17;
  wire        see17;
  wire [7:0]  hides17;
  delay #(.DW(2), .N(8))   hold_first (.clk(clk), .d(lowest(mask)), .q(first7));
  delay #(.DW(2), .N(5))   hold_first_12 (.clk(clk), .d(first7), .q(first12));
  delay #(.DW(24), .N(5))  hold_mine (.clk(clk), .d(mine8), .q(mine13));
  delay #(.DW(32), .N(10)) hold_far (.clk(clk), .d(far6), .q(far15));
  delay #(.DW(1), .N(7))   hold_none (.clk(clk), .d(hole7[first7]), .q(none14));
  delay #(.DW(9), .N(16))  hold_limit (.clk(clk), .d({colors == 8'd255 && !fine, fine ? 8'd0 : colors}), .q(limit15));
  delay #(.DW(4), .N(17))  hold_wrong (.clk(clk), .d(wrong1), .q(wrong17));
  delay #(.DW(8), .N(18))  hold_mask (.clk(clk), .d({textured ? mask & (mask - 4'd1) : 4'd0, mask}), .q({others17, mask17}));
  delay #(.DW(4), .N(10))  hold_hole (.clk(clk), .d(hole7), .q(hole17));
  delay #(.DW(9), .N(12))  hold_hides (.clk(clk), .d({veil5[7:0] != 8'd0, veil5[17] ? veil5[16:9] : veil5[8] ? 8'd0 : veil5[7:0]}), .q({see17, hides17}));
  wire [3:0]  again = others17 & (wrong17 | over17);
  always @(posedge clk) begin
    for (k = 0; k < 3; k = k + 1) begin
      for (i = 0; i < 2; i = i + 1) begin
        hi1[i][k*8 +: 8] <= larger(texels[i*64+k*8 +: 8], texels[i*64+32+k*8 +: 8]); lo1[i][k*8 +: 8] <= least(texels[i*64+k*8 +: 8], texels[i*64+32+k*8 +: 8]);
      end
      hi2[k*8 +: 8] <= larger(hi1[0][k*8 +: 8], hi1[1][k*8 +: 8]); lo2[k*8 +: 8] <= least(lo1[0][k*8 +: 8], lo1[1][k*8 +: 8]);
      d3[k*8 +: 8] <= hi2[k*8 +: 8] - lo2[k*8 +: 8];
    end
    spread4 <= most(d3[7:0], d3[15:8], d3[23:16]);
    mine8 <= one_of(texel7, first7); lit13 <= one_of(lit12, first12);
    top14 <= most(mine13[7:0], mine13[15:8], mine13[23:16]); bright14 <= most(lit13[7:0], lit13[15:8], lit13[23:16]);
    top15 <= none14 || top14 == 8'd0 ? 8'd1 : top14; bright15 <= none14 || bright14 == 8'd0 ? 8'd1 : bright14;
    may16 <= ({9'd0, limit15[7:0]} + 17'd1) * {9'd0, top15}; any16 <= limit15[8];
    for (i = 0; i < 4; i = i + 1) begin
      // more than half a texel outside, the nearest isn't one of the four. It may be a hole, or glow, if some of them are, or do, and others not
      wrong1[i] <= stray[i] || (fine && veiled) || (blend && over[i*9 +: 9] > 9'd128 && mixed);
      far5[i] <= {9'd0, spread4} * {8'd0, over4[i*9 +: 9]}; far6[i*8 +: 8] <= far5[i][15:8];
      off16[i] <= {8'd0, far15[i*8 +: 8]} * {8'd0, bright15};
      over17[i] <= !any16 && {1'b0, off16[i]} >= may16;
      keep[i] <= mask17[i] && !again[i] && !hole17[i] && !(see17 && hides17 == 8'd0 && rgb17[i*24 +: 24] == 24'd0);
    end
    back <= again; out_rgb <= rgb17; out_hides <= hides17;
  end
endmodule
