// quotient = floor(2^N / divisor), one bit per clock (N+1 clocks).
module serial_recip #(parameter N = 40, parameter DW = 36) (
  input               clk, reset, start,
  input  [DW-1:0]     divisor,       // must not be zero
  output reg          busy,
  output reg [N:0]    quotient
);
  localparam CW = 6;
  reg [DW-1:0] rem;                  // always less than the divisor
  reg [DW-1:0] d;
  reg [CW-1:0] left;
  reg          next_bit;             // the dividend is a single 1 followed by N zeros
  wire [DW:0]   shifted = {rem, next_bit};
  wire [DW+1:0] diff    = {1'b0, shifted} - {2'b00, d};
  wire          fits    = !diff[DW+1];
  always @(posedge clk)
    if (reset) begin
      busy <= 1'b0; quotient <= 0; rem <= 0; d <= 0; left <= 0; next_bit <= 1'b0;
    end else if (start) begin
      busy <= 1'b1; quotient <= 0; rem <= 0; d <= divisor; left <= N[CW-1:0]; next_bit <= 1'b1;
    end else if (busy) begin
      rem      <= fits ? diff[DW-1:0] : shifted[DW-1:0];
      quotient <= {quotient[N-1:0], fits};
      left     <= left - 1'b1;
      next_bit <= 1'b0;
      if (left == 0) busy <= 1'b0;
    end
endmodule
