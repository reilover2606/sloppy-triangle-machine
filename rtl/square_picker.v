// Takes a block of 8x8 pixels apart into squares of 2x2, one every clock, and leaves out those that the triangle doesn't touch.
// With single, it's one pixel every clock: every one gets its own color, and the picture is exact.
module square_picker #(parameter W = 1) (
  input              clk, reset,
  input              single,
  input              in_valid,
  output             in_ready,
  input      [63:0]  in_mask,       // 8*row + column
  input      [W-1:0] in_with,       // passed along
  input              hold,
  output reg         out_valid,
  output reg [3:0]   out_square,    // {row, column} of 2 bits
  output reg [3:0]   out_mask,      // {down, right}
  output reg [1:0]   out_first,     // the first of those: it speaks for all
  output reg         out_last,      // of this block
  output reg [W-1:0] out_with,
  output             idle
);
  // The next block waits here while this one is taken apart, so that nobody has to know in the same clock whether that's done
  reg          next_valid, busy;
  reg  [63:0]  next_mask, mask;     // by square
  reg  [15:0]  next_some, some;     // squares with pixels still to do
  reg  [W-1:0] next_with, with_it;
  reg  [3:0]   at;
  integer      i, j;
  always @* begin
    at = 4'd0;
    for (i = 15; i >= 0; i = i - 1) if (some[i]) at = i[3:0];
  end
  wire [3:0]  now = mask[at*4 +: 4];
  wire [1:0]  first = now[0] ? 2'd0 : now[1] ? 2'd1 : now[2] ? 2'd2 : 2'd3;
  wire [3:0]  other = now & (now - 4'd1);                    // of this square, after the first
  wire        leave = !single || other == 4'd0;              // this square is done
  wire        done = leave && (some & (some - 16'd1)) == 16'd0;
  wire        go = busy && !hold;
  wire        turn = !busy || (go && done);
  assign      in_ready = !next_valid;
  always @(posedge clk) begin
    if (in_ready) begin
      next_with <= in_with;
      for (i = 0; i < 16; i = i + 1) begin
        for (j = 0; j < 4; j = j + 1) next_mask[i*4+j] <= in_mask[(i/4*2 + j/2)*8 + i%4*2 + j%2];
        next_some[i] <= in_mask[(i/4*2)*8 + i%4*2 +: 2] != 2'd0 || in_mask[(i/4*2+1)*8 + i%4*2 +: 2] != 2'd0;
      end
    end
    if (turn) begin mask <= next_mask; some <= next_some; with_it <= next_with; end
    else if (go) begin
      if (leave) some <= some & (some - 16'd1);
      mask[at*4 +: 4] <= other;
    end
    out_valid <= !reset && go; out_square <= at; out_first <= first; out_last <= done; out_with <= with_it;
    out_mask <= single ? now & ~other : now;
    next_valid <= !reset && (in_ready ? in_valid : !turn);
    if (reset) busy <= 1'b0; else if (turn) busy <= next_valid;
  end
  assign idle = !next_valid && !busy;
endmodule
