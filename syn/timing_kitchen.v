// The kitchen with all its pins in two long registers, to time it by itself.
module timing_kitchen #(parameter COOKS_LOG = 1) (input clk, reset, din, output reg dout);
  localparam IN = 913, OUT = 83;
  reg  [IN-1:0]  in;
  reg  [OUT-1:0] held;
  wire [OUT-1:0] out;
  reg  [6:0]     n;
  reg            rst;
  always @(posedge clk) begin
    rst <= reset; in <= {in[IN-2:0], din}; n <= n + 7'd1;
    held <= n == 0 ? out : {held[OUT-2:0], 1'b0}; dout <= held[OUT-1];
  end
  kitchen #(.COOKS_LOG(COOKS_LOG)) dut (
    .clk(clk), .reset(rst), .load_in_valid(in[0]), .load_ready(out[0]), .load_in_kind(in[3:1]), .load_in_at(in[12:4]), .load_in(in[579:13]),
    .in_valid(in[580]), .in_ready(out[1]), .in_new(in[581]), .in_block(in[585:582]), .in_triangle(in[591:586]), .in_material(in[595:592]),
    .in_a(in[612:596]), .in_b(in[629:613]), .in_pa(in[646:630]), .in_pb(in[663:647]), .in_uv(in[695:664]), .in_smaller(in[699:696]), .in_level(in[703:700]), .in_block_level(in[707:704]),
    .in_glows(in[708]), .in_wide(in[709]), .in_x(in[719:710]), .in_y(in[729:720]), .in_z(in[745:730]), .out_valid(out[2]), .out_ready(in[746]), .out(out[39:3]),
    .ev_steps(out[43:40]), .ev_look(out[44]), .ev_miss(out[45]), .ev_wait(out[48:46]), .ask_valid(out[49]), .ask_ready(in[747]), .ask_addr(out[81:50]), .rvalid(in[748]), .rdata(in[876:749]));
  assign out[82] = ^in[912:877];
endmodule
