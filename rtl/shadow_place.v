// Works out where pixels are on the shadow map: the scene as the sun sees it, with only how near
// everything is. Takes one pixel per lane every clock and answers 26 clocks later.
//
// A pixel's place on the screen and its depth say where it is in the world. Seen from the sun, that's
//
//   place = eye + (across * x + down * y + start) / depth
//
// for each of three numbers: how far across the map, how far down, both in 1/16 of its pixels, and how near the
// sun, in the map's own depth. sloppy_sun in software/sloppy.h has them, and says how they are scaled.
//
// Pixels look a little to the side of where they are, each of a 2x2 square to another side. shadow_blur then takes
// four together, which makes the edges soft. A pixel is in shadow where the map has something nearer the sun
// than it by more than some slack, which grows with distance, as depth gets coarser.
module shadow_place #(parameter PIPES = 1, parameter MAP_W = 360, parameter MAP_H = 240) (
  input                     clk,
  input      [377:0]        sun,          // see control
  input      [9:0]          in_x, in_y,   // of the first lane; the second is 8 further on
  input      [PIPES*16-1:0] in_z,         // not 0 where in_look is high
  input      [PIPES-1:0]    in_look,
  output     [PIPES-1:0]    out_look,     // it's on the map
  output     [PIPES*8-1:0]  out_spot,     // for the cache: see shadow_lane
  output     [PIPES*16-1:0] out_line,     // which 64 bytes of the map
  output     [PIPES*4-1:0]  out_texel,    // which of the 16 pixels in that
  output     [PIPES*16-1:0] out_depth     // it's in shadow if the map has more than this there
);
  localparam [31:0] STRIDE = (MAP_W + 63) / 64 * 4, W32 = MAP_W, H32 = MAP_H;
  wire [2:0]  blur  = sun[24:22];
  wire [4:0]  shift = sun[29:25];
  wire [15:0] slack = sun[45:30];
  wire [7:0]  slack_far = sun[53:46];
  genvar g, k;

  // ----------------------------------------- the same for both lanes: x, y, and to which side to look
  wire [9:0]  x12, y12;
  clock_ring #(.DW(20), .N(12)) wait_xy (.clk(clk), .d({in_x, in_y}), .q({x12, y12}));
  wire [1:0]  odd22;
  clock_ring #(.DW(2), .N(22)) wait_odd (.clk(clk), .d({in_y[0], in_x[0]}), .q(odd22));
  reg signed [2:0] side_s, side_t;
  always @* case (odd22)
    2'd0:    begin side_s = -3'sd3; side_t = -3'sd1; end
    2'd1:    begin side_s =  3'sd1; side_t = -3'sd3; end
    2'd2:    begin side_s = -3'sd1; side_t =  3'sd3; end
    default: begin side_s =  3'sd3; side_t =  3'sd1; end
  endcase
  wire [80:0] first18;                     // the first lane's three sums
  wire [80:0] eye23, eight;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_sum
      wire signed [26:0] across = sun[54+k*108 +: 27], down = sun[81+k*108 +: 27], start = sun[108+k*108 +: 27], eye = sun[135+k*108 +: 27];
      reg  signed [10:0] x13, y13;
      reg  signed [37:0] ax14, by14, ax15, by15;
      reg         [26:0] sum16, sum17, sum18, eye_side, next8;
      wire signed [2:0]  side = k == 0 ? side_s : k == 1 ? side_t : 3'sd0;
      wire signed [10:0] far  = {{8{side[2]}}, side} <<< blur;
      always @(posedge clk) begin
        x13 <= {1'b0, x12}; y13 <= {1'b0, y12};
        ax14 <= across * x13; by14 <= down * y13; ax15 <= ax14; by15 <= by14;
        sum16 <= ax15[26:0] + by15[26:0]; sum17 <= sum16 + start; sum18 <= sum17;
        next8 <= sum17 + {across[23:0], 3'd0};
        eye_side <= eye + (blur == 3'd0 ? 27'd0 : {{17{far[10]}}, far[10:1]});
      end
      assign first18[k*27 +: 27] = sum18; assign eight[k*27 +: 27] = next8;
      assign eye23[k*27 +: 27] = eye_side;
    end
  endgenerate

  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_lane
      // ------------------------------------------------ 1 to 18: one divided by depth
      // shifted up until its highest bit is set, and by how far
      reg  [15:0] z1, m2;
      reg  [3:0]  up1, up2;
      integer i;
      always @(posedge clk) begin
        z1 <= in_z[g*16 +: 16]; up1 <= 4'd0;
        for (i = 0; i < 16; i = i + 1) if (in_z[g*16+i]) up1 <= 4'd15 - i[3:0];
        m2 <= z1 << up1; up2 <= up1;
      end
      wire [15:0] r18;
      recip16 invert (.clk(clk), .d(m2), .q(r18));
      wire [3:0]  up20;
      clock_ring #(.DW(4), .N(18)) wait_up (.clk(clk), .d(up2), .q(up20));
      wire        look25;
      clock_ring #(.DW(1), .N(25)) wait_look (.clk(clk), .d(in_look[g]), .q(look25));

      // ------------------------------------------------ 19 to 24: the three places
      reg  [4:0]  by21, by22;
      wire [80:0] v24;
      for (k = 0; k < 3; k = k + 1) begin : g_place
        reg  signed [26:0] n19;
        reg  signed [16:0] r19;
        reg  signed [43:0] p20, p21;
        reg  signed [35:0] q22;
        reg         [26:0] q23, v;
        wire signed [35:0] fine = q22 >>> by22[2:0];
        always @(posedge clk) begin
          n19 <= g == 0 ? first18[k*27 +: 27] : eight[k*27 +: 27]; r19 <= {1'b0, r18};
          p20 <= n19 * r19; p21 <= p20;
          q22 <= $signed(p21[43:8]) >>> {by21[4:3], 3'd0};
          q23 <= fine[26:0];
          v   <= q23 + eye23[k*27 +: 27];
        end
        assign v24[k*27 +: 27] = v;
      end
      // the slack: some, and more by the square of how far away it is
      reg  [37:0] more21;
      reg  [15:0] more22, slack23, slack24;
      wire [16:0] both = {1'b0, more22} + {1'b0, slack};
      always @(posedge clk) begin
        by21 <= shift - {1'b0, up20}; by22 <= by21;
        more21 <= {30'd0, slack_far} << {up20, 1'b0};
        more22 <= more21[37:24] != 0 ? 16'hffff : more21[23:8];
        slack23 <= both[16] ? 16'hffff : both[15:0]; slack24 <= slack23;
      end

      // ------------------------------------------------ 25, 26: where that is in memory
      wire [26:0] s24 = v24[26:0], t24 = v24[53:27];
      reg         on25, look26;
      reg  [9:0]  s25, t25;
      reg  signed [27:0] near25;
      reg  [7:0]  spot26;
      reg  [15:0] line26, near26;
      reg  [3:0]  texel26;
      wire [31:0] line = {22'd0, t25} * STRIDE + {28'd0, s25[9:6]} * 32'd4 + {30'd0, s25[5:4]};
      always @(posedge clk) begin
        on25   <= s24[26:4] < W32[22:0] && t24[26:4] < H32[22:0];
        s25    <= s24[13:4]; t25 <= t24[13:4];
        near25 <= $signed({v24[80], v24[80:54]}) + $signed({12'd0, slack24});
        look26 <= look25 && on25;
        spot26 <= {t25[5:0], s25[5:4]}; line26 <= line[15:0]; texel26 <= s25[3:0];
        near26 <= near25[27] ? 16'd0 : near25[26:16] != 0 ? 16'hffff : near25[15:0];
      end
      assign out_look[g] = look26;
      assign out_spot[g*8 +: 8] = spot26;
      assign out_line[g*16 +: 16] = line26;
      assign out_texel[g*4 +: 4] = texel26;
      assign out_depth[g*16 +: 16] = near26;
    end
  endgenerate
endmodule
