// Coverage by one soft edge: 128 on the edge, 0 or 256 half a band away. The same
// distance on the other side gives exactly 256 minus this, so two triangles
// sharing an edge always add up to a whole pixel. Answers 6 clocks later.
module edge_ramp #(parameter EW = 36) (
  input                    clk,
  input  signed [EW-1:0]   e,
  input         [23:0]     width,
  input         [32:0]     recip,     // 2^32 / width
  output reg    [8:0]      amount
);
  // distance * recip, bits 24 to 31, leaving out the parts that can't reach them
  reg [EW-1:0] m1;
  reg [23:0]   m2;
  reg [33:0]   p00;
  reg [14:0]   p01, p10, mid4, low4, sum5;
  reg [16:0]   unused01;
  reg [8:0]    unused10;
  reg [5:1]    neg;
  reg [5:2]    far;
  always @(posedge clk) begin
    neg <= {neg[4:1], e[EW-1]};
    m1  <= e[EW-1] ? -e : e;
    far <= {far[4:2], {m1[EW-2:0], 1'b0} >= {{(EW-24){1'b0}}, width}};
    m2  <= m1[23:0];
    p00 <= {17'd0, m2[16:0]} * {17'd0, recip[16:0]};
    {unused01, p01} <= {15'd0, m2[16:0]} * {17'd0, recip[31:17]};
    {unused10, p10} <= {17'd0, m2[23:17]} * {7'd0, recip[16:0]};
    mid4 <= p01 + p10; low4 <= p00[31:17];
    sum5 <= mid4 + low4;
    amount <= far[5] ? (neg[5] ? 9'd0 : 9'd256)
           : neg[5] ? 9'd128 - {1'b0, sum5[14:7]} : 9'd128 + {1'b0, sum5[14:7]};
  end
endmodule
