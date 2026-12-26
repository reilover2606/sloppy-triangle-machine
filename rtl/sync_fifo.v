// A small queue whose output comes from a register. head is valid whenever empty
// is low. nearly_full goes high while ROOM or fewer places are left, so a sender
// that takes a few clocks to stop can use it safely. A new entry takes two clocks
// to reach head; quiet is high only when there is nothing inside at all.
module sync_fifo #(parameter DW = 8, parameter LOG = 2, parameter ROOM = 0) (
  input               clk, reset, push, pop,
  input  [DW-1:0]     din,
  output reg [DW-1:0] head,
  output              empty, quiet,
  output reg          nearly_full
);
  localparam [LOG:0] LIMIT = (1 << LOG) - ROOM;
  reg [DW-1:0] mem [0:(1<<LOG)-1];
  reg [LOG:0]  wp, rp, count;    // count is what's in mem
  reg          valid;            // head holds something
  wire         take = wp != rp && (!valid || pop);
  wire [LOG:0] next = count + {{LOG{1'b0}}, push} - {{LOG{1'b0}}, take};
  assign empty = !valid;
  assign quiet = !valid && count == 0;
  always @(posedge clk) begin
    if (push) mem[wp[LOG-1:0]] <= din;
    if (take) head <= mem[rp[LOG-1:0]];
    if (reset) begin
      wp <= 0; rp <= 0; count <= 0; valid <= 1'b0; nearly_full <= 1'b0;
    end else begin
      if (push) wp <= wp + 1'b1;
      if (take) rp <= rp + 1'b1;
      count <= next;
      nearly_full <= next >= LIMIT;
      if (take) valid <= 1'b1; else if (pop) valid <= 1'b0;
    end
  end
endmodule
