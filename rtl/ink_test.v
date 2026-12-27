// Does a line go here? s is a pixel, a the one before it and b the one before that,
// from the left or from above. Each is {surface number, depth}. Answers 5 clocks later.
//
// There's a line where the surface number changes, or where depth jumps. On a flat
// surface, depth changes evenly from pixel to pixel however steep it is, so a jump is
// where the change itself changes, by more than 1/16 of the depth. top is the
// nearest of the three. Surface 15 never gets a line.
module ink_test (
  input             clk, on,
  input      [19:0] s, a, b,
  input      [15:0] from, thick,   // lines from this depth on, and twice as wide from this one on
  output reg        line,
  output reg [15:0] top
);
  reg signed [16:0] d1, d2;
  reg signed [17:0] bend;
  reg        [16:0] far1, far2;
  reg        [17:0] bent;
  reg        [15:0] b1, top1, top2, top3, top4;
  reg        [16:0] slack;
  reg               on1, on2, on3, on4, new1, new2, new3, new4, old1, old2, old3, old4, first3, first4, wide3, wide4, jump4;
  always @(posedge clk) begin
    d1 <= $signed({1'b0, s[15:0]}) - $signed({1'b0, a[15:0]}); d2 <= $signed({1'b0, a[15:0]}) - $signed({1'b0, b[15:0]});
    top1 <= s[15:0] > a[15:0] ? s[15:0] : a[15:0]; b1 <= b[15:0];
    new1 <= s[19:16] != a[19:16]; old1 <= s[19:16] != b[19:16];
    on1  <= on && s[19:16] != 4'd15 && a[19:16] != 4'd15 && b[19:16] != 4'd15;

    bend <= {d1[16], d1} - {d2[16], d2};
    far1 <= d1[16] ? -d1 : d1; far2 <= d2[16] ? -d2 : d2;
    top2 <= top1 > b1 ? top1 : b1; new2 <= new1; old2 <= old1; on2 <= on1;

    bent <= bend[17] ? -bend : bend; first3 <= far1 >= far2; slack <= {1'b0, top2} + 17'd32;
    top3 <= top2; new3 <= new2; old3 <= old2; on3 <= on2 && top2 >= from; wide3 <= top2 >= thick;

    jump4 <= {bent, 4'd0} > {5'd0, slack}; first4 <= first3; wide4 <= wide3;
    top4 <= top3; new4 <= new3; old4 <= old3; on4 <= on3;

    line <= on4 && (new4 || (wide4 && old4) || (jump4 && (wide4 || first4)));
    top  <= top4;
  end
endmodule
