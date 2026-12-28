// Wraps the machine for timing runs only: it has far more ports than a chip has pins, so everything goes in and out through shift registers, and the
// paths that get timed are the machine's own.
module timing_squares (
  input clk, reset, din, output reg dout
);
  localparam IN = 1 + 40 + 1 + 144 + 72 + 10 + 1 + 8 + 132 + 130 + 94, OUT = 1 + 1 + 1 + 2 + 24 + 96 + 36 + 1 + 1 + 8 + 1 + 33 + 10;
  reg  [IN-1:0]  in;
  reg  [OUT-1:0] held, seen;
  wire [OUT-1:0] out;
  reg  [8:0]     n;
  reg            rst, first;
  always @(posedge clk) begin
    rst <= reset; in <= {in[IN-2:0], din}; n <= n + 9'd1; first <= n == 0;
    seen <= out; held <= first ? seen : {held[OUT-2:0], 1'b0}; dout <= held[OUT-1];
  end
  square_machine machine (
    .clk(clk), .reset(rst), .single(in[0]), .blend(in[632]), .x_first(in[10:1]), .y_first(in[20:11]), .x_last(in[30:21]), .y_last(in[40:31]),
    .tri_valid(in[41]), .tri_x(in[89:42]), .tri_y(in[137:90]), .tri_z(in[185:138]), .tri_rgb(in[257:186]), .tri_look(in[267:258]), .end_frame(in[268]),
    .tri_ready(out[0]), .ready_for_frame(out[1]), .frame_taken(out[2]), .pix_valid(out[4:3]), .pix_at(out[28:5]), .pix_rgb(out[124:29]), .pix_back(out[160:125]),
    .frame_done(out[161]), .ev_tile(out[162]), .ev_visit(out[164:163]), .ev_skip(out[166:165]), .ev_merge(out[168:167]), .ev_wait(out[170:169]), .drawing(out[171]),
    .colors(in[276:269]), .tri_u(in[324:277]), .tri_v(in[372:325]), .tri_tex(in[408:373]), .ask_ready(in[409]), .rvalid(in[410]), .rdata(in[538:411]), .tri_light(in[630:539]), .pix_hold(in[631]),
    .ask_valid(out[172]), .ask_addr(out[204:173]), .ev_back(out[206:205]), .ev_clash(out[208:207]), .ev_miss(out[212:209]), .ev_read(out[213]), .pix_row(out[214]));
endmodule
