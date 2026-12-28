// The four texels around a place become one, by how far the place is between them. A new one every clock, 7 clocks later.
//
// Whether there's a hole, or something that glows, is up to the nearest of the four. Holes have no color, so in their place it takes the nearest one's.
module texel_blend (
  input              clk,
  input              holes,
  input      [127:0] texels,         // {both, below, beside, the first one}
  input      [8:0]   fu, fv,         // how far between them, 0 to 256
  output reg [23:0]  rgb,
  output             solid, plain    // the nearest one isn't a hole; and it doesn't glow
);
  integer i, k;
  // 1: the nearest. 2, 3: across, 4: both rows. 5: their difference, 6: down
  wire [1:0]  which = {fv[8] || fv[7], fu[8] || fu[7]};
  wire [31:0] near = texels[{which, 5'd0} +: 32];
  reg  [23:0] c1 [0:3];
  reg  signed [8:0]  d2 [0:2];
  reg  signed [8:0]  e2 [0:2];
  reg  signed [18:0] m3 [0:2];
  reg  signed [18:0] n3 [0:2];
  reg  [23:0] a2, b2, a3, b3;
  reg  [15:0] top4 [0:2];
  reg  [15:0] low4 [0:2];
  reg  [15:0] top5 [0:2];
  reg  signed [16:0] diff5 [0:2];
  reg  signed [26:0] m6 [0:2];
  reg  [15:0] top6 [0:2];
  reg  [24:0] sum6 [0:2];
  reg  [8:0]  fu1, fu2;
  wire [8:0]  fv5;
  delay #(.DW(9), .N(5)) hold_v (.clk(clk), .d(fv), .q(fv5));
  delay #(.DW(2), .N(7)) hold_kind (.clk(clk), .d({near[31], near[24]}), .q({solid, plain}));
  function signed [8:0] minus(input [7:0] a, input [7:0] b);
    minus = $signed({1'b0, a}) - $signed({1'b0, b});
  endfunction
  always @* for (k = 0; k < 3; k = k + 1) sum6[k] = {1'b0, top6[k], 8'd0} + m6[k][24:0];
  always @(posedge clk) begin
    fu1 <= fu; fu2 <= fu1;
    for (i = 0; i < 4; i = i + 1) c1[i] <= holes && !texels[i*32+31] ? near[23:0] : texels[i*32 +: 24];
    a2 <= c1[0]; b2 <= c1[2]; a3 <= a2; b3 <= b2;
    for (k = 0; k < 3; k = k + 1) begin
      d2[k] <= minus(c1[1][k*8 +: 8], c1[0][k*8 +: 8]); e2[k] <= minus(c1[3][k*8 +: 8], c1[2][k*8 +: 8]);
      m3[k] <= d2[k] * $signed({1'b0, fu2}); n3[k] <= e2[k] * $signed({1'b0, fu2});
      top4[k] <= {a3[k*8 +: 8], 8'd0} + m3[k][15:0]; low4[k] <= {b3[k*8 +: 8], 8'd0} + n3[k][15:0];
      diff5[k] <= $signed({1'b0, low4[k]}) - $signed({1'b0, top4[k]}); top5[k] <= top4[k];
      m6[k] <= diff5[k] * $signed({1'b0, fv5}); top6[k] <= top5[k];
      rgb[k*8 +: 8] <= sum6[k][23:16];
    end
  end
endmodule
