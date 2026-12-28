// The kitchen with the machine's larger texture store behind it, for sim/kitchen.cpp.
module kitchen_top #(parameter COOKS_LOG = 3, parameter LINES_LOG = 8, parameter STORE_LOG = 11) (
  input clk, reset,
  input load_valid, output load_ready, input [2:0] load_kind, input [8:0] load_at, input [127:0] load, input color_we, input [5:0] color_at, input [86:0] color,
  input in_valid, output in_ready, input in_side, input in_new, input [3:0] in_block, input [5:0] in_triangle, input [3:0] in_material, input [16:0] in_a, in_b, in_pa, in_pb, input [31:0] in_uv,
  input [3:0] in_smaller, in_level, in_block_level, input in_glows, in_wide, input [9:0] in_x, in_y, input [15:0] in_z,
  output out_valid, input out_ready, output out_side, output [5:0] out_triangle, output [36:0] out, output [3:0] ev_steps, output ev_look, ev_miss, output [2:0] ev_wait,
  output m_ask, input m_ask_ready, output [31:0] m_addr, input m_rvalid, input [127:0] m_rdata
);
  wire         ask, ask_ready, rvalid;
  wire [31:0]  addr;
  wire [127:0] rdata;
  kitchen #(.COOKS_LOG(COOKS_LOG), .LINES_LOG(LINES_LOG)) dut (
    .clk(clk), .reset(reset), .load_in_valid(load_valid), .load_ready(load_ready), .load_in_kind(load_kind), .load_in_at(load_at), .load_in(load), .color_we(color_we), .color_at(color_at), .color(color),
    .in_valid(in_valid), .in_ready(in_ready), .in_side(in_side), .in_new(in_new), .in_block(in_block), .in_triangle(in_triangle), .in_material(in_material), .in_a(in_a), .in_b(in_b), .in_pa(in_pa), .in_pb(in_pb),
    .in_uv(in_uv), .in_smaller(in_smaller), .in_level(in_level), .in_block_level(in_block_level), .in_glows(in_glows), .in_wide(in_wide), .in_x(in_x), .in_y(in_y), .in_z(in_z),
    .out_valid(out_valid), .out_ready(out_ready), .out(out), .out_side(out_side), .out_triangle(out_triangle), .ev_steps(ev_steps), .ev_look(ev_look), .ev_miss(ev_miss), .ev_wait(ev_wait),
    .ask_valid(ask), .ask_ready(ask_ready), .ask_addr(addr), .rvalid(rvalid), .rdata(rdata));
  texture_store #(.LOG(STORE_LOG)) store (
    .clk(clk), .reset(reset), .ask(ask), .ask_ready(ask_ready), .addr(addr), .out_valid(rvalid), .out_data(rdata), .ev_miss(),
    .m_ask(m_ask), .m_ask_ready(m_ask_ready), .m_addr(m_addr), .m_rvalid(m_rvalid), .m_rdata(m_rdata));
endmodule
