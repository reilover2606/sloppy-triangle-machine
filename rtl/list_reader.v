// Turns "draw count triangles starting at addr" into requests for records.
module list_reader #(parameter SIZE_LOG = 5) (    // a record is 2^SIZE_LOG bytes
  input              clk, reset,
  input              draw_valid,
  output             draw_ready,
  input      [31:0]  draw_addr,        // a multiple of the record size
  input      [23:0]  draw_count,
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  output     [4:0]   ask_count,
  output             idle
);
  reg [23:0] left;
  reg [31-SIZE_LOG:0] at;              // the address, counted in records
  reg        busy;
  // stop at the end of an aligned group of 16
  wire [4:0] line = 5'd16 - {1'b0, at[3:0]};
  assign ask_count  = left < {19'd0, line} ? left[4:0] : line;
  assign ask_valid  = busy;
  assign ask_addr   = {at, {SIZE_LOG{1'b0}}};
  assign draw_ready = !busy;
  assign idle       = !busy;
  always @(posedge clk)
    if (reset) busy <= 1'b0;
    else if (!busy) begin
      busy <= draw_valid && draw_count != 0; left <= draw_count; at <= draw_addr[31:SIZE_LOG];
    end else if (ask_ready) begin
      left <= left - {19'd0, ask_count}; at <= at + {{(27-SIZE_LOG){1'b0}}, ask_count};
      if (left == {19'd0, ask_count}) busy <= 1'b0;
    end
endmodule
