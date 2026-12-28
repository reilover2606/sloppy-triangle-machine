// What the four texels around a place on a second picture say: light, or how much a veil hides. Every square gets an answer 8 clocks later; without such a
// picture it's one that changes nothing.
module light_blend (
  input              clk,
  input              on, adds, veil, // it has one; it's added and not multiplied; it's a veil
  input      [7:0]   fu, fv,         // how far between them
  input      [9:0]   part,           // how much of the veil there is here, 1023 for all of it
  input      [127:0] texels,         // {both, below, beside, the first one}
  output reg [23:0]  light,          // 128 is no change
  output reg         out_adds, out_veil,
  output reg [7:0]   hides
);
  integer k;
  reg  signed [16:0] m1 [0:2];
  reg  signed [16:0] n1 [0:2];
  reg  signed [8:0]  d0 [0:2];
  reg  signed [8:0]  e0 [0:2];
  reg  [7:0]  fu0;
  reg  [23:0] a0, c0, a1, c1;
  reg  [15:0] top2 [0:2];
  reg  [15:0] low2 [0:2];
  reg  signed [16:0] diff3 [0:2];
  reg  [15:0] top3 [0:2];
  reg  signed [25:0] m4 [0:2];
  reg  [15:0] top4 [0:2];
  reg  [24:0] sum5 [0:2];
  reg  [23:0] c6;
  reg  [18:0] hides6;
  wire [7:0]  fv3;
  wire [9:0]  part5;
  wire [2:0]  kind6;
  delay #(.DW(8), .N(4)) hold_v (.clk(clk), .d(fv), .q(fv3));
  delay #(.DW(10), .N(6)) hold_part (.clk(clk), .d(part), .q(part5));
  delay #(.DW(3), .N(7)) hold_kind (.clk(clk), .d({on, adds, veil}), .q(kind6));
  function signed [8:0] minus(input [7:0] a, input [7:0] b);
    minus = $signed({1'b0, a}) - $signed({1'b0, b});
  endfunction
  always @(posedge clk) begin
    a0 <= texels[23:0]; c0 <= texels[64 +: 24]; fu0 <= fu; a1 <= a0; c1 <= c0;
    for (k = 0; k < 3; k = k + 1) begin
      d0[k] <= minus(texels[32+k*8 +: 8], texels[k*8 +: 8]); e0[k] <= minus(texels[96+k*8 +: 8], texels[64+k*8 +: 8]);
      m1[k] <= d0[k] * $signed({1'b0, fu0}); n1[k] <= e0[k] * $signed({1'b0, fu0});
      top2[k] <= {a1[k*8 +: 8], 8'd0} + m1[k][15:0]; low2[k] <= {c1[k*8 +: 8], 8'd0} + n1[k][15:0];
      diff3[k] <= $signed({1'b0, low2[k]}) - $signed({1'b0, top2[k]}); top3[k] <= top2[k];
      m4[k] <= diff3[k] * $signed({1'b0, fv3}); top4[k] <= top3[k];
      sum5[k] <= {1'b0, top4[k], 8'd0} + m4[k][24:0];
      c6[k*8 +: 8] <= sum5[k][23:16];
    end
    hides6 <= {11'd0, sum5[2][23:16]} * {8'd0, {1'b0, part5} + {10'd0, part5[9]}};
    light <= kind6[2] && !kind6[0] ? c6 : 24'h808080; out_adds <= kind6[2] && kind6[1] && !kind6[0]; out_veil <= kind6[2] && kind6[0]; hides <= hides6[17:10];
  end
endmodule
