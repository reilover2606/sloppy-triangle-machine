// Adds one layer to a pixel, front to back. An edge covers at most what the layers in
// front left over. Glass covers its share of that, however much it is. Takes a pixel
// every clock and answers 3 clocks later.
//
// The multiplied colors come out as "more" and are added by whatever is next, so
// that no clock has to both multiply and add.
module blend_layer #(parameter VW = 8) (
  input             clk,
  input             shown, glass,
  input      [7:0]  amount,
  input      [3*VW-1:0] rgb,
  input      [8:0]  left_in,
  input      [3*VW+26:0] sum_in, more_in,     // three of 9 bits more
  output reg [8:0]  left_out,
  output reg [3*VW+26:0] sum_out, more_out
);
  reg  [8:0]  least, take, left1, left2;
  reg  [16:0] share;
  reg         shown1, glass1;
  reg  [3*VW-1:0] rgb1, rgb2;
  reg  [3*VW+26:0] sum1, sum2;
  integer i;
  always @(posedge clk) begin
    least  <= {1'b0, amount} > left_in ? left_in : {1'b0, amount};
    share  <= {8'd0, left_in} * {9'd0, amount};
    shown1 <= shown; glass1 <= glass; left1 <= left_in; rgb1 <= rgb;
    take   <= !shown1 ? 9'd0 : glass1 ? share[16:8] : least;
    left2  <= left1; rgb2 <= rgb1; sum2 <= sum1;
    left_out <= left2 - take; sum_out <= sum2;
    for (i = 0; i < 3; i = i + 1) begin
      sum1[i*(VW+9) +: VW+9]     <= sum_in[i*(VW+9) +: VW+9] + more_in[i*(VW+9) +: VW+9];
      more_out[i*(VW+9) +: VW+9] <= {{VW{1'b0}}, take} * {9'd0, rgb2[i*VW +: VW]};
    end
  end
endmodule
