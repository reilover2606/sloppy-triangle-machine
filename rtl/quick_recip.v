// About 2^40 / d, a new one every clock, 9 clocks later. It's within a few millionths, and exact for powers of two.
//
// A table has 1/x for 512 places between 1 and 2, and how much less it is at the next one.
module quick_recip (
  input             clk,
  input      [35:0] d,
  output     [5:0]  top,           // which is its highest bit, a clock later
  output     [2:0]  after,         // and the three bits after that, 2 clocks later
  output reg [21:0] part,          // 1/d without its size: 2^(21 + top) / d, 7 clocks later
  output reg [40:0] q
);
  reg  [33:0] mem [0:511];         // {1/x with 21 bits after the point, the difference}
  reg  [63:0] here, next;
  integer     i;
  initial for (i = 0; i < 512; i = i + 1) begin
    here = (64'd2147483648 / (64'd512 + {32'd0, i}) + 64'd1) / 64'd2;
    next = (64'd2147483648 / (64'd513 + {32'd0, i}) + 64'd1) / 64'd2;
    next = here - next;
    mem[i] = {here[21:0], next[11:0]};
  end
  wire [20:0] rest2;
  leading_one #(.N(36), .F(21)) look (.clk(clk), .value(d), .top(top), .rest(rest2));
  assign      after = rest2[20:18];
  reg  [5:0]  up2;
  wire [5:0]  up7;
  reg  [33:0] entry3, entry4;
  reg  [11:0] part3, part4;
  reg  [23:0] less5, less6;
  reg  [21:0] one5, one6;
  reg  [28:0] value8;
  reg  [2:0]  up8;
  wire [68:0] wide = {40'd0, value8} << {up8, 3'd0};
  always @(posedge clk) begin
    up2 <= 6'd40 - top;
    entry3 <= mem[rest2[20:12]]; part3 <= rest2[11:0];
    entry4 <= entry3; part4 <= part3;
    less5 <= {12'd0, entry4[11:0]} * {12'd0, part4}; one5 <= entry4[33:12];
    less6 <= less5; one6 <= one5;                       // the product gets a clock to travel
    part <= one6 - {10'd0, less6[23:12]};
    value8 <= {7'd0, part} << up7[2:0]; up8 <= up7[5:3];
    q <= wide[61:21];
  end
  delay #(.DW(6), .N(5)) hold_up (.clk(clk), .d(up2), .q(up7));
endmodule
