// How much something changes for a pixel to the side or down:
//
//   256 * n / area / 2^less, where n is a sixteenth of the change times the area
//
// with 18 bits of both n and 1 / area, so that one multiplier will do. A new one every clock. The answer comes 7 clocks later, and is held at M bits and a sign.
module slope_unit #(parameter N = 35, parameter M = 20) (
  input                     clk,
  input      signed [N-1:0] n,
  input      [5:0]          area_top,       // 3 clocks after n: the area's highest bit,
  input      [17:0]         part,           // and 1 / area without its size, see quick_recip
  input      signed [5:0]   less,           // that too
  output reg signed [M:0]   slope
);
  reg  [N-1:0]        size1;
  reg                 minus1, minus2, none2;
  wire                minus6, none6;
  wire [5:0]          top2;
  reg  [5:0]          top3;
  wire [16:0]         rest3;
  reg  [35:0]         product4, product5, shifted6;
  reg  signed [7:0]   by4, by5;
  reg                 more6;
  wire [M-1:0]        held = more6 || shifted6[35:M] != 0 ? {M{1'b1}} : shifted6[M-1:0];
  leading_one #(.N(N), .F(17)) measure (.clk(clk), .value(size1), .top(top2), .rest(rest3));
  delay #(.DW(2), .N(4)) hold_sign (.clk(clk), .d({minus2, none2}), .q({minus6, none6}));
  always @(posedge clk) begin
    size1 <= n[N-1] ? -n : n; minus1 <= n[N-1];
    minus2 <= minus1; none2 <= size1 == 0;
    top3 <= top2;
    product4 <= {18'd0, 1'b1, rest3} * {18'd0, part}; by4 <= $signed({2'd0, area_top}) - $signed({2'd0, top3}) + 8'sd26 + $signed({{2{less[5]}}, less});
    product5 <= product4; by5 <= by4;
    shifted6 <= by5[6] ? 36'd0 : product5 >> by5[5:0]; more6 <= by5 <= 0;
    slope <= none6 ? 0 : minus6 ? -$signed({1'b0, held}) : $signed({1'b0, held});
  end
endmodule
