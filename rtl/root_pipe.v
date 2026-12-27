// A square root, one bit a clock: a new number every clock, and the root 10 clocks later, rounded down.
module root_pipe (
  input         clk,
  input  [19:0] d,
  output [9:0]  q
);
  genvar g;
  generate
    for (g = 0; g < 10; g = g + 1) begin : g_bit
      reg  [19:0] rest;                    // two bits of these are used up each time
      reg  [10:0] over;                    // what's left of those so far; at most twice the root
      reg  [9:0]  root;
      wire [19:0] rest0;
      wire [10:0] over0;
      wire [9:0]  root0;
      if (g == 0) begin : g_first
        assign rest0 = d; assign over0 = 11'd0; assign root0 = 10'd0;
      end else begin : g_next
        assign rest0 = g_bit[g-1].rest; assign over0 = g_bit[g-1].over; assign root0 = g_bit[g-1].root;
      end
      wire [12:0] more = {over0, rest0[19:18]}, less = more - {1'b0, root0, 2'b01};
      always @(posedge clk) begin
        rest <= {rest0[17:0], 2'b00};
        over <= less[12] ? more[10:0] : less[10:0];
        root <= {root0[8:0], !less[12]};
      end
    end
  endgenerate
  assign q = g_bit[9].root;
endmodule
