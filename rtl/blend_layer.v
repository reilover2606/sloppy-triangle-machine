// Adds one layer to a pixel, front to back. A layer covers at most what the
// layers in front left over. Takes a pixel every clock and answers 2 clocks later.
//
// The multiplied colors come out as "more" and are added by whatever is next, so
// that no clock has to both multiply and add.
module blend_layer (
  input             clk,
  input             shown,
  input      [7:0]  amount,
  input      [23:0] rgb,
  input      [8:0]  left_in,
  input      [50:0] sum_in, more_in,     // three of 17 bits
  output reg [8:0]  left_out,
  output reg [50:0] sum_out, more_out
);
  reg  [8:0]  take, left1;
  reg  [23:0] rgb1;
  reg  [50:0] sum1;
  integer i;
  always @(posedge clk) begin
    take  <= !shown ? 9'd0 : {1'b0, amount} > left_in ? left_in : {1'b0, amount};
    left1 <= left_in; rgb1 <= rgb;
    left_out <= left1 - take; sum_out <= sum1;
    for (i = 0; i < 3; i = i + 1) begin
      sum1[i*17 +: 17]     <= sum_in[i*17 +: 17] + more_in[i*17 +: 17];
      more_out[i*17 +: 17] <= {8'd0, take} * {9'd0, rgb1[i*8 +: 8]};
    end
  end
endmodule
