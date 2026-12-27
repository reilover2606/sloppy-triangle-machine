// Blends a pixel's see-through layers front to back over its solid surface. Takes a
// pixel every clock and answers 3 clocks per layer, and 4 more, later.
//
// out_rgb is the machine's own light. out_back is how much of the background
// shows through, from 0 to 256.
module pixel_blend #(parameter K = 2) (
  input              clk,
  input  [39:0]      solid_in,             // {depth, rgb}
  input  [K*49-1:0]  layers,
  output [23:0]      out_rgb,
  output [8:0]       out_back
);
  // Hidden layers can't be shown, and neither can empty places.
  reg [K-1:0]    shown;
  reg [K*33-1:0] list;             // {glass, coverage, rgb}
  reg [24:0]     solid;            // {is there one, rgb}
  integer i;
  always @(posedge clk) begin
    for (i = 0; i < K; i = i + 1) begin
      shown[i] <= layers[i*49+24 +: 8] != 0 && layers[i*49+32 +: 16] > solid_in[39:24];
      list[i*33 +: 33] <= {layers[i*49+48], layers[i*49 +: 32]};
    end
    solid <= {solid_in[39:24] != 0, solid_in[23:0]};
  end

  // one step per layer, nearest first; farther layers wait for their turn
  wire [8:0]  left [0:K];
  wire [50:0] sum [0:K];
  wire [50:0] more [0:K];
  assign left[0] = 9'd256;
  assign sum[0]  = 51'd0;
  assign more[0] = 51'd0;
  genvar g;
  generate
    for (g = 0; g < K; g = g + 1) begin : g_layer
      wire [33:0] mine;
      if (g == 0) begin : g_now assign mine = {shown[0], list[32:0]}; end
      else begin : g_wait delay #(.DW(34), .N(3*g)) turn (.clk(clk), .d({shown[g], list[g*33 +: 33]}), .q(mine)); end
      blend_layer step (
        .clk(clk), .shown(mine[33]), .glass(mine[32]), .amount(mine[31:24]), .rgb(mine[23:0]),
        .left_in(left[g]), .sum_in(sum[g]), .more_in(more[g]),
        .left_out(left[g+1]), .sum_out(sum[g+1]), .more_out(more[g+1]));
    end
  endgenerate

  // the solid surface fills whatever is left
  wire [24:0] under;
  delay #(.DW(25), .N(3*K)) turn_solid (.clk(clk), .d(solid), .q(under));
  reg  [8:0]  fill1, back1, back2, back3;
  reg  [23:0] rgb1;
  reg  [50:0] sum1, sum2, more2, sum3;
  always @(posedge clk) begin
    fill1 <= under[24] ? left[K] : 9'd0;
    back1 <= under[24] ? 9'd0 : left[K];
    rgb1  <= under[23:0];
    back2 <= back1; back3 <= back2; sum2 <= sum1;
    for (i = 0; i < 3; i = i + 1) begin
      sum1[i*17 +: 17]  <= sum[K][i*17 +: 17] + more[K][i*17 +: 17];
      more2[i*17 +: 17] <= {8'd0, fill1} * {9'd0, rgb1[i*8 +: 8]};
      sum3[i*17 +: 17]  <= sum2[i*17 +: 17] + more2[i*17 +: 17];
    end
  end
  assign out_rgb   = {sum3[34+8 +: 8], sum3[17+8 +: 8], sum3[8 +: 8]};
  assign out_back  = back3;
endmodule
