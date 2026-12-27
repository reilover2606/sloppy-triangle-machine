// About 16 times the square root, a new one every clock, 8 clocks later. As in quick_recip, a table has it for 512 places
// between 1 and 4, and what's between two of them is a straight line.
module quick_root (
  input             clk,
  input      [35:0] value,
  output reg [21:0] root
);
  reg  [32:0] mem [0:511];         // {the root with 20 bits after the point, how much more the next one is}
  reg  [63:0] here, next, want;
  integer     i, b;
  function [63:0] whole_root(input [63:0] v);
    begin
      whole_root = 64'd0;
      for (b = 21; b >= 0; b = b - 1)
        if ((whole_root + (64'd1 << b)) * (whole_root + (64'd1 << b)) <= v) whole_root = whole_root + (64'd1 << b);
    end
  endfunction
  initial for (i = 0; i < 512; i = i + 1) begin
    want = (64'd256 + {55'd0, i[7:0], 1'b0} / 64'd2) << (32 + i / 256);
    here = whole_root(want);
    want = (64'd257 + {55'd0, i[7:0], 1'b0} / 64'd2) << (32 + i / 256);
    next = whole_root(want) - here;
    mem[i] = {here[20:0], next[11:0]};
  end
  wire [5:0]  top1;
  wire [19:0] rest2;
  leading_one #(.N(36), .F(20)) look (.clk(clk), .value(value), .top(top1), .rest(rest2));
  reg  [5:0]  top2;
  wire [4:0]  half7;
  reg  [32:0] entry3, entry4;
  reg  [11:0] part3, part4;
  reg  [23:0] more5, more6;
  reg  [20:0] one5, one6, value7;
  wire [21:0] twice = {value7, 1'b0};
  always @(posedge clk) begin
    top2 <= top1;
    entry3 <= mem[{top2[0], rest2[19:12]}]; part3 <= rest2[11:0];
    entry4 <= entry3; part4 <= part3;
    more5 <= {12'd0, entry4[11:0]} * {12'd0, part4}; one5 <= entry4[32:12];
    more6 <= more5; one6 <= one5;
    value7 <= one6 + {9'd0, more6[23:12]};
    root <= twice >> (5'd17 - half7);
  end
  delay #(.DW(5), .N(5)) hold_half (.clk(clk), .d(top2[5:1]), .q(half7));
endmodule
