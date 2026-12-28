// What to multiply a color by for a part of it, 256 for all: a clock later. With squares it's the light that is multiplied, and
// a color goes by the root of that.
//
// The part is amount, where 255 is all of it, or with LESS what amount leaves over.
module share_of #(parameter LESS = 0) (
  input            clk,
  input            squares,
  input      [7:0] amount,
  output reg [8:0] share
);
  reg  [8:0]   roots [0:255];                // of 256 times the part
  integer      t, bit_at;
  initial for (t = 0; t < 256; t = t + 1) begin
    roots[t] = 9'd0;
    for (bit_at = 256; bit_at > 0; bit_at = bit_at / 2)
      if (({23'd0, roots[t]} + bit_at) * ({23'd0, roots[t]} + bit_at) <= (LESS != 0 ? 256 - t : t + t / 128) * 256) roots[t] = roots[t] + bit_at[8:0];
  end
  always @(posedge clk) share <= squares ? roots[amount] : LESS != 0 ? 9'd256 - {1'b0, amount} : {1'b0, amount} + {8'd0, amount[7]};
endmodule
