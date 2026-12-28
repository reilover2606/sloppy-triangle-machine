// A small queue whose output comes from a register. head is valid whenever empty
// is low. nearly_full goes high before fewer than ROOM places are left, so a sender
// that takes a few clocks to stop can use it safely. It goes by the last clock's
// count, so to be safe it goes high one entry early. A new entry takes two clocks
// to reach head; quiet is high only when there is nothing inside at all.
//
// With LATE = 1, head is valid only a clock after empty goes low. That gives a wide
// entry time to load. The sender must then leave a place free.
//
// STYLE says what it's made of: "distributed" keeps it out of the large memory blocks, where those are scarce.
module sync_fifo #(parameter DW = 8, parameter LOG = 2, parameter ROOM = 0,
                   parameter LATE = 0,
                   /* verilator lint_off UNUSEDPARAM */ parameter STYLE = "auto" /* verilator lint_on UNUSEDPARAM */) (
  input               clk, reset, push, pop,
  input  [DW-1:0]     din,
  output reg [DW-1:0] head,
  output              empty, quiet,
  output reg          nearly_full
);
  localparam [LOG:0] LIMIT = (1 << LOG) - ROOM;
  (* ram_style = STYLE *) reg [DW-1:0] mem [0:(1<<LOG)-1];
  reg [LOG:0]  wp, rp, count;    // count is what's in mem
  reg          valid;            // head holds something
  wire         take = wp != rp && (!valid || pop);
  reg          load;             // take, a clock later
  reg [LOG-1:0] from;
  wire [LOG:0] next = count + {{LOG{1'b0}}, push} - {{LOG{1'b0}}, take};
  assign empty = !valid;
  assign quiet = !valid && count == 0;
  always @(posedge clk) begin
    if (push) mem[wp[LOG-1:0]] <= din;
    load <= take; from <= rp[LOG-1:0];
    if (LATE != 0 ? load : take) head <= mem[LATE != 0 ? from : rp[LOG-1:0]];
    if (reset) begin
      wp <= 0; rp <= 0; count <= 0; valid <= 1'b0; nearly_full <= 1'b0;
    end else begin
      if (push) wp <= wp + 1'b1;
      if (take) rp <= rp + 1'b1;
      count <= next;
      nearly_full <= count >= LIMIT - 1'b1;
      if (take) valid <= 1'b1; else if (pop) valid <= 1'b0;
    end
  end
endmodule
