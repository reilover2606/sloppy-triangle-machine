// A queue between two clocks that have nothing to do with each other. Each side
// sees the other's position a little late, in a code where only one bit changes
// per step, so a position caught in mid-change is off by one step at most, and
// always on the safe side.
module crossing_fifo #(parameter DW = 8, parameter LOG = 9) (
  // writing side
  input               wclk, wreset,
  input               push,
  input  [DW-1:0]     din,
  output reg [LOG:0]  used,          // never less than what's inside, apart from the last 2 pushes
  // reading side
  input               rclk, rreset,
  input               pop,
  output reg [DW-1:0] head,
  output reg          valid
);
  reg [DW-1:0] mem [0:(1<<LOG)-1];
  reg [LOG:0]  wp, wgray, rp, rgray;
  (* async_reg = "true" *) reg [LOG:0] w1, w2, r1, r2;    // the other side's position, settling
  reg [LOG:0]  r_bin;
  integer i;
  always @* begin
    r_bin[LOG] = r2[LOG];
    for (i = LOG-1; i >= 0; i = i - 1) r_bin[i] = r_bin[i+1] ^ r2[i];
  end
  wire [LOG:0] wp_next = wp + 1'b1, rp_next = rp + 1'b1;
  always @(posedge wclk) begin
    if (push) mem[wp[LOG-1:0]] <= din;
    if (wreset) begin
      wp <= 0; wgray <= 0; r1 <= 0; r2 <= 0; used <= 0;
    end else begin
      r1 <= rgray; r2 <= r1; used <= wp - r_bin;
      if (push) begin wp <= wp_next; wgray <= wp_next ^ (wp_next >> 1); end
    end
  end
  wire take = w2 != rgray && (!valid || pop);
  always @(posedge rclk) begin
    if (take) head <= mem[rp[LOG-1:0]];
    if (rreset) begin
      rp <= 0; rgray <= 0; w1 <= 0; w2 <= 0; valid <= 1'b0;
    end else begin
      w1 <= wgray; w2 <= w1;
      if (take) begin rp <= rp_next; rgray <= rp_next ^ (rp_next >> 1); end
      if (take) valid <= 1'b1; else if (pop) valid <= 1'b0;
    end
  end
endmodule
