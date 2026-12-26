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
  reg [6:0]  p02, p11, top3;
  reg [16:0] low3, low4;
  reg [5:1]  none, all;
  reg [16:0] unused01, unused10;
  reg [6:0]  unused02, unused11;
  always @(posedge clk) begin
    e1 <= e[33:0];
    none <= {none[4:1], e <= 0};
    all  <= {all[4:1], e >= whole};
    p00 <= {17'd0, e1[16:0]} * {17'd0, recip[16:0]};
    {unused01[9:0], p01} <= {17'd0, e1[16:0]}  * {17'd0, recip[33:17]};
    {unused10[9:0], p10} <= {17'd0, e1[33:17]} * {17'd0, recip[16:0]};
    {unused02, p02} <= {7'd0, e1[6:0]}   * {7'd0, recip[40:34]};
    {unused11, p11} <= {7'd0, e1[23:17]} * {7'd0, recip[23:17]};
    mid3 <= p01 + p10; top3 <= p02 + p11; low3 <= p00[33:17];
    mid4 <= mid3 + {top3, 17'd0}; low4 <= low3;
    sum5 <= mid4 + {7'd0, low4};
    share <= none[5] ? 17'd0 : all[5] ? 17'd65536 : sum5[23:7];
  end
endmodule
