// Blends a pixel's see-through layers front to back over its solid surface. Takes a
// pixel every clock and answers 3 clocks per layer, and 4 more, later. With COLORS 11 more.
//
// out_rgb is the machine's own light. out_back is how much of the background
// shows through, from 0 to 256.
//
// A screen's numbers aren't amounts of light, but their squares come close. With squares high those are what's
// blended, and the root of that comes out. A square is kept in eighths, rounded up, so that a color nothing covers comes out as it was.
module pixel_blend #(parameter K = 2, parameter COLORS = 0) (
  input              clk,
  input              squares,
  input  [45:0]      solid_in,             // {depth, rgb}
  input  [K*56-1:0]  layers,               // {mixed, glass, depth, coverage, rgb}: see layer_insert
  output [29:0]      out_rgb,
  output [8:0]       out_back,
  output             out_bare              // no layer covers any of it or adds light
);
  localparam VW = COLORS != 0 ? 17 : 10, SW = VW + (K > 3 ? 12 : 10);    // each layer can add as much as all of a color
  integer i, j;
  // with COLORS, a clock for the squares first
  wire [45:0]            solid0;
  wire [K*56-1:0]        layers0;
  wire [(K+1)*3*VW-1:0]  value0;           // the solid's highest
  generate
    if (COLORS != 0) begin : g_square
      reg  [45:0]         s;
      reg  [K*56-1:0]     l;
      reg  [(K+1)*60-1:0] square;
      wire [(K+1)*30-1:0] now, later;
      genvar a;
      for (a = 0; a < K; a = a + 1) begin : g_colors
        assign now[a*30 +: 30] = layers[a*56 +: 30]; assign later[a*30 +: 30] = l[a*56 +: 30];
      end
      assign now[K*30 +: 30] = solid_in[29:0]; assign later[K*30 +: 30] = s[29:0];
      always @(posedge clk) begin
        s <= solid_in; l <= layers;
        for (i = 0; i < (K+1)*3; i = i + 1) square[i*20 +: 20] <= {10'd0, now[i*10 +: 10]} * {10'd0, now[i*10 +: 10]};
      end
      for (a = 0; a < (K+1)*3; a = a + 1) begin : g_value
        wire [19:0] up = square[a*20 +: 20] + 20'd7;
        assign value0[a*VW +: VW] = squares ? up[19:3] : {7'd0, later[a*10 +: 10]};
      end
      assign solid0 = s; assign layers0 = l;
    end else begin : g_plain
      genvar a;
      for (a = 0; a < K; a = a + 1) begin : g_colors
        assign value0[a*30 +: 30] = layers[a*56 +: 30];
      end
      assign value0[K*30 +: 30] = solid_in[29:0];
      assign solid0 = solid_in; assign layers0 = layers;
    end
  endgenerate

  // Hidden layers can't be shown, and neither can empty places: their depth is 0.
  reg [K-1:0]           shown;
  reg [K*(3*VW+10)-1:0] list;              // {mixed, glass, coverage, rgb}
  reg [3*VW:0]          solid;             // {is there one, rgb}
  always @(posedge clk) begin
    for (i = 0; i < K; i = i + 1) begin
      shown[i] <= layers0[i*56+38 +: 16] > solid0[45:30];
      list[i*(3*VW+10) +: 3*VW+10] <= {layers0[i*56+55], layers0[i*56+54], layers0[i*56+30 +: 8], value0[i*3*VW +: 3*VW]};
    end
    solid <= {solid0[45:30] != 0, value0[K*3*VW +: 3*VW]};
  end

  // one step per layer, nearest first; farther layers wait for their turn
  wire [8:0]      left [0:K];
  wire [3*SW-1:0] sum [0:K];
  wire [3*SW-1:0] more [0:K];
  assign left[0] = 9'd256;
  assign sum[0]  = {(3*SW){1'b0}};
  assign more[0] = {(3*SW){1'b0}};
  genvar g;
  generate
    for (g = 0; g < K; g = g + 1) begin : g_layer
      wire [3*VW+10:0] mine;
      if (g == 0) begin : g_now assign mine = {shown[0], list[3*VW+9:0]}; end
      else begin : g_wait delay #(.DW(3*VW+11), .N(3*g)) turn (.clk(clk), .d({shown[g], list[g*(3*VW+10) +: 3*VW+10]}), .q(mine)); end
      blend_layer #(.VW(VW), .SW(SW)) step (
        .clk(clk), .shown(mine[3*VW+10]), .mixed(mine[3*VW+9]), .glass(mine[3*VW+8]), .amount(mine[3*VW +: 8]), .rgb(mine[3*VW-1:0]),
        .left_in(left[g]), .sum_in(sum[g]), .more_in(more[g]),
        .left_out(left[g+1]), .sum_out(sum[g+1]), .more_out(more[g+1]));
    end
  endgenerate

  // the solid surface fills whatever is left
  wire [3*VW:0] under;
  delay #(.DW(3*VW+1), .N(3*K)) turn_solid (.clk(clk), .d(solid), .q(under));
  reg  [8:0]  fill1, back1, back2, back3;
  reg         bare1, bare2, bare3;
  reg  [3*VW-1:0] rgb1;
  reg  [3*SW-1:0] sum1, sum2, more2, sum3;
  always @(posedge clk) begin
    fill1 <= under[3*VW] ? left[K] : 9'd0;
    back1 <= under[3*VW] ? 9'd0 : left[K];
    bare1 <= left[K][8] && (sum[K] | more[K]) == 0; bare2 <= bare1; bare3 <= bare2;
    rgb1  <= under[3*VW-1:0];
    back2 <= back1; back3 <= back2; sum2 <= sum1;
    for (j = 0; j < 3; j = j + 1) begin
      sum1[j*SW +: SW]  <= sum[K][j*SW +: SW] + more[K][j*SW +: SW];
      more2[j*SW +: SW] <= {{(SW-9){1'b0}}, fill1} * {{(SW-VW){1'b0}}, rgb1[j*VW +: VW]};
      sum3[j*SW +: SW]  <= sum2[j*SW +: SW] + more2[j*SW +: SW];
    end
  end
  genvar c;
  generate
    if (COLORS != 0) begin : g_root
      wire [29:0] same;
      for (c = 0; c < 3; c = c + 1) begin : g_color
        wire [9:0] root;
        // light that was added can be more than fits
        wire       over2;
        wire       over = sum3[c*SW+25 +: SW-25] != 0 || (!squares && sum3[c*SW+18 +: 7] != 0);
        delay #(.DW(1), .N(10)) wait_over (.clk(clk), .d(over), .q(over2));
        root_pipe roots (.clk(clk), .d({sum3[c*SW+8 +: 17], 3'd0}), .q(root));
        delay #(.DW(10), .N(10)) wait_same (.clk(clk), .d(sum3[c*SW+8 +: 10]), .q(same[c*10 +: 10]));
        assign out_rgb[c*10 +: 10] = over2 ? 10'd1023 : squares ? root : same[c*10 +: 10];
      end
      delay #(.DW(10), .N(10)) wait_back (.clk(clk), .d({bare3, back3}), .q({out_bare, out_back}));
    end else begin : g_no_root
      for (c = 0; c < 3; c = c + 1) begin : g_color assign out_rgb[c*10 +: 10] = sum3[c*SW+16 +: SW-16] != 0 ? 10'd255 : {2'd0, sum3[c*SW+8 +: 8]}; end
      assign {out_bare, out_back} = {bare3, back3};
    end
  endgenerate
endmodule
