// How u and v change from a pixel to the one on its right, and to the one below, in 1/256 texel. Answers 7 clocks later.
//
// Correct for distance, u * z and z are what changes evenly. So u changes by (how much u * z does - u * how much z does) / z. The one division,
// 1 / z, does for all four. Otherwise it's the triangle's own slope.
module texel_steps (
  input                    clk,
  input                    far,             // correct for distance
  input      [15:0]        u, v,            // 1/16 texel
  input      [41:0]        z_slopes,        // {down, right}
  input      [99:0]        slopes,          // 2 clocks later: {v down, v right, u down, u right}
  input      [15:0]        one,             // 3 clocks later: 1 / z without its size
  input      [4:0]         by,              // 5 clocks later: its size
  output reg [71:0]        steps            // {v down, v right, u down, u right}
);
  reg  [4:1] far_at;
  reg  [4:0] by6;
  always @(posedge clk) begin far_at <= {far_at[3:1], far}; by6 <= by; end
  genvar k;
  generate
    for (k = 0; k < 4; k = k + 1) begin : g_step
      wire signed [20:0] z_slope = z_slopes[(k%2)*21 +: 21];
      wire signed [24:0] slope = slopes[k*25 +: 25];
      reg  signed [37:0] m1, m2;
      reg  signed [25:0] n3, n4;
      reg  signed [42:0] r4, r5, s6;
      wire signed [42:0] s7 = s6 >>> by6[1:0];
      always @(posedge clk) begin
        m1 <= far ? $signed({1'b0, k < 2 ? u : v}) * z_slope : 38'sd0;
        m2 <= m1;
        n3 <= {slope[24], slope} - m2[37:12];
        r4 <= n3 * $signed({1'b0, one}); n4 <= n3;
        r5 <= far_at[4] ? r4 : {{17{n4[25]}}, n4};
        s6 <= r5 >>> {by[4:2], 2'd0};
        steps[k*18 +: 18] <= s7 > 43'sh1ffff ? 18'h1ffff : s7 < -43'sh1ffff ? 18'h20001 : s7[17:0];
      end
    end
  endgenerate
endmodule
