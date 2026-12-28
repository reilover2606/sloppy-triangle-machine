// What a pixel looks like in the end: its see-through layers, nearest first, over its solid surface. A pixel every clock, 6 clocks later.
module pixel_finish #(parameter L = 49) (
  input              clk,
  input      [15:0]  z,              // 0: nothing solid there
  input      [23:0]  rgb,
  input      [2*L-1:0] layers,
  output reg [23:0]  out_rgb,
  output reg [8:0]   out_back        // how much of what's behind the picture shows, 256 for all
);
  integer i;
  // 1: layers behind the solid surface don't show. 2, 3: the farther layer, through the nearer one. 4, 5: what's solid, through both. 6: held to 255
  reg  [31:0] a1, b1, b2;                // {how much it hides, rgb}: the nearer layer, and the farther
  reg  [23:0] a2, a3;
  reg         none1, none2, none3, none4, none5;
  reg  [23:0] c1, c2, c3, c4;
  reg  [8:0]  left2, left3, left4, left5;
  reg  [16:0] less3;
  reg  [16:0] p3 [0:2];
  reg  [17:0] sum4 [0:2], sum5 [0:2], q5 [0:2];
  reg  [18:0] all [0:2];
  always @* for (i = 0; i < 3; i = i + 1) all[i] = {1'b0, sum5[i]} + {1'b0, q5[i]};
  always @(posedge clk) begin
    a1 <= layers[32 +: 16] > z ? layers[31:0] : 32'd0; b1 <= layers[L+32 +: 16] > z ? layers[L +: 32] : 32'd0;
    none1 <= z == 16'd0; c1 <= rgb;
    a2 <= a1[23:0]; b2 <= b1; left2 <= 9'd256 - {1'b0, a1[31:24]};
    a3 <= a2; left3 <= left2; less3 <= {8'd0, left2} * {9'd0, b2[31:24]};
    left4 <= left3 - less3[16:8]; left5 <= left4;
    for (i = 0; i < 3; i = i + 1) begin
      p3[i]   <= {8'd0, left2} * {9'd0, b2[8*i +: 8]};
      sum4[i] <= {2'd0, a3[8*i +: 8], 8'd0} + {1'b0, p3[i]};
      sum5[i] <= sum4[i];
      q5[i]   <= {9'd0, left4} * {10'd0, none4 ? 8'd0 : c4[8*i +: 8]};
      out_rgb[8*i +: 8] <= all[i][18:16] != 3'd0 ? 8'd255 : all[i][15:8];
    end
    {none2, none3, none4, none5} <= {none1, none2, none3, none4};
    c2 <= c1; c3 <= c2; c4 <= c3;
    out_back <= none5 ? left5 : 9'd0;
  end
endmodule
