// An edge value divided by the triangle's area is one corner's share, held
// between 0 and 1 (65536) so that soft pixels outside don't overshoot.
// Answers 6 clocks later.
//
//   share = e * recip >> 24, and it's known to fit in 17 bits
//
// so only bits 24 to 40 of the product matter, and the parts that can't reach
// them are left out. Areas are below 2^33.
module edge_share #(parameter EW = 36) (
  input                    clk,
  input  signed [EW-1:0]   e, whole,
  input         [40:0]     recip,
  output reg    [16:0]     share
);
  reg [33:0] e1;
  reg [33:0] p00;
  reg [23:0] p01, p10, mid3, mid4, sum5;
  reg [6:0]  p02a, p02b, p11a, p11b, top3;     // two small products, in two parts each
  reg [16:0] low3, low4;
  reg [5:1]  none, all;
  reg [16:0] unused01, unused10;
  always @(posedge clk) begin
    e1 <= e[33:0];
    none <= {none[4:1], e <= 0};
    all  <= {all[4:1], e >= whole};
    p00 <= {17'd0, e1[16:0]} * {17'd0, recip[16:0]};
    {unused01[9:0], p01} <= {17'd0, e1[16:0]}  * {17'd0, recip[33:17]};
    {unused10[9:0], p10} <= {17'd0, e1[33:17]} * {17'd0, recip[16:0]};
    p02a <= e1[6:0]   * {4'd0, recip[36:34]}; p02b <= {e1[3:0]   * recip[40:37], 3'd0};
    p11a <= e1[23:17] * {4'd0, recip[19:17]}; p11b <= {e1[20:17] * recip[23:20], 3'd0};
    mid3 <= p01 + p10; top3 <= (p02a + p02b) + (p11a + p11b); low3 <= p00[33:17];
    mid4 <= mid3 + {top3, 17'd0}; low4 <= low3;
    sum5 <= mid4 + {7'd0, low4};
    share <= none[5] ? 17'd0 : all[5] ? 17'd65536 : sum5[23:7];
  end
endmodule
