// A small queue. head is valid whenever empty is low.
module sync_fifo #(parameter DW = 8, parameter LOG = 2) (
  input               clk, reset, push, pop,
  input  [DW-1:0]     din,
  output [DW-1:0]     head,
  output              empty, full
);
  reg [DW-1:0] mem [0:(1<<LOG)-1];
  reg [LOG:0]  wp, rp;
  assign empty = wp == rp;
  assign full  = (wp[LOG] != rp[LOG]) && (wp[LOG-1:0] == rp[LOG-1:0]);
  assign head  = mem[rp[LOG-1:0]];
  always @(posedge clk) begin
    if (push) mem[wp[LOG-1:0]] <= din;
    if (reset) begin
      wp <= 0; rp <= 0;
    end else begin
      if (push) wp <= wp + 1'b1;
      if (pop)  rp <= rp + 1'b1;
    end
  end
endmodule
