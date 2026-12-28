// A pixel's color: its texel, times the corners' color, times or plus the light, times how much of it there is. A new one every clock, 8 clocks later.
module pixel_color (
  input              clk,
  input      [23:0]  texel,
  input              glows,          // then it's only the texel
  input      [23:0]  rgb,            // from the corners: 128 leaves the texel as it is
  input      [23:0]  light,          // and so does 128 here,
  input              adds,           // or it's added
  input      [8:0]   share,          // of 256
  output reg [23:0]  lit,            // 5 clocks later: before it's shared
  output reg [23:0]  out
);
  integer k;
  reg  [23:0] texel1, rgb1, light1, light2, light3, c3, c6;
  reg  [3:1]  add;
  reg         add4, all6;
  reg  [15:0] m2 [0:2], m4 [0:2], part6 [0:2];
  reg  [8:0]  sum4 [0:2];
  reg  [16:0] round7 [0:2];
  wire [8:0]  share5;
  delay #(.DW(9), .N(5)) hold_share (.clk(clk), .d(share), .q(share5));
  always @(posedge clk) begin
    texel1 <= texel; rgb1 <= glows ? 24'h808080 : rgb; light1 <= glows ? 24'h808080 : light; add <= {add[2:1], adds && !glows};
    light2 <= light1; light3 <= light2; add4 <= add[3]; c6 <= lit; all6 <= share5[8];
    for (k = 0; k < 3; k = k + 1) begin
      m2[k] <= {8'd0, texel1[k*8 +: 8]} * {8'd0, rgb1[k*8 +: 8]};
      c3[k*8 +: 8] <= m2[k][15] ? 8'd255 : m2[k][14:7];
      m4[k] <= {8'd0, c3[k*8 +: 8]} * {8'd0, light3[k*8 +: 8]}; sum4[k] <= {1'b0, c3[k*8 +: 8]} + {1'b0, light3[k*8 +: 8]};
      lit[k*8 +: 8] <= (add4 ? sum4[k][8] : m4[k][15]) ? 8'd255 : add4 ? sum4[k][7:0] : m4[k][14:7];
      part6[k] <= {8'd0, lit[k*8 +: 8]} * {8'd0, share5[7:0]};
      round7[k] <= {1'b0, all6 ? {c6[k*8 +: 8], 8'd0} : part6[k]} + 17'd128;
      out[k*8 +: 8] <= round7[k][15:8];
    end
  end
endmodule
