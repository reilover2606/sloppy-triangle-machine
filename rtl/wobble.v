// Moves a corner a little, by a smooth wave that depends only on where the corner is.
// So corners in the same place stay together, and no gaps open between triangles.
// Answers 4 clocks later. class Golden's golden_wobble has the same as a formula.
module wobble (
  input             clk,
  input      [11:0] how,               // {phase, amount}: see software/sloppy.h
  input      [15:0] x, y,              // 1/16 pixels, signed
  output reg [15:0] out_x, out_y
);
  function signed [7:0] wave(input [7:0] t);          // -64 to 63 and back
    wave = {1'b0, t[7] ? ~t[6:0] : t[6:0]} - 8'd64;
  endfunction
  reg  [7:0]        t0, t1, t2, t3;
  reg  signed [7:0] w0, w1, w2, w3;
  reg  signed [8:0] sum_x, sum_y;
  reg  signed [12:0] by_x, by_y;
  reg  [31:0]       at1, at2, at3;
  reg               near1, near2, near3;
  wire signed [12:0] amount = {9'd0, how[3:0]};
  always @(posedge clk) begin
    t0 <= y[10:3] + x[12:5] + how[11:4];
    t1 <= x[8:1] + y[9:2] + {how[9:4], 2'd0} - how[11:4];              // three times the phase
    t2 <= x[10:3] - y[11:4] + {how[10:4], 1'b0} + 8'd85;
    t3 <= y[8:1] - x[9:2] + {how[9:4], 2'd0} + how[11:4];
    near1 <= x[15] == x[14] && y[15] == y[14]; at1 <= {y, x};          // not far outside the picture

    w0 <= wave(t0); w1 <= wave(t1); w2 <= wave(t2); w3 <= wave(t3); near2 <= near1; at2 <= at1;
    sum_x <= {w0[7], w0} + {{2{w1[7]}}, w1[7:1]}; sum_y <= {w2[7], w2} + {{2{w3[7]}}, w3[7:1]}; near3 <= near2; at3 <= at2;
    out_x <= at3[15:0] + (near3 ? {{8{by_x[12]}}, by_x[12:5]} : 16'd0);
    out_y <= at3[31:16] + (near3 ? {{8{by_y[12]}}, by_y[12:5]} : 16'd0);
  end
  always @* begin
    by_x = {{4{sum_x[8]}}, sum_x} * amount;
    by_y = {{4{sum_y[8]}}, sum_y} * amount;
  end
endmodule
