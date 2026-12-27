// Wraps the machine for timing runs only: the machine has far more ports than a
// chip has pins, so everything goes in and out through shift registers, and the
// paths that get timed are the machine's own.
module timing_top #(parameter WIDTH = 64, parameter HEIGHT = 48, parameter K = 2, parameter TEXTURE = 0) (
  input clk, reset, din, output reg dout
);
  localparam IN = 7+3+8+48+16+20+1+144+72+1+41, OUT = 2+1+1+1+20+24+9+1+256;
  reg  [IN-1:0]  in;
  reg  [OUT-1:0] held;
  wire [OUT-1:0] out;
  reg  [8:0]     n;
  reg            rst;
  always @(posedge clk) begin
    rst  <= reset;
    in   <= {in[IN-2:0], din};
    n    <= n + 9'd1;
    held <= n == 0 ? out : {held[OUT-2:0], 1'b0};
    dout <= held[OUT-1];
  end
  sloppy_machine #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .K(K), .TEXTURE(TEXTURE)) machine (
    .clk(clk), .reset(rst),
    .budget(in[6:0]), .use_lod(in[7]), .use_coarse(in[8]), .use_soft(in[9]), .use_coarse_light(1'b0), .style({48'hffffffffffff, 6'd0}), .shade_clocks(in[17:10]),
    .obj_err0(in[33:18]), .obj_err1(in[49:34]), .obj_err2(in[65:50]), .obj_focal_scale(in[81:66]),
    .obj_distance(in[101:82]), .obj_level(out[1:0]),
    .tri_valid(in[102]), .tri_ready(out[2]), .tri_x(in[150:103]), .tri_y(in[198:151]), .tri_z(in[246:199]),
    .tri_rgb(in[318:247]), .tri_light(68'd0), .end_frame(in[319]), .ready_for_frame(out[3]),
    .x_first({in[326:320], 3'd0}), .x_last(in[339:330]), .y_first({in[346:340], 3'd0}), .y_last(in[359:350]), .pix_hold(in[360]),
    .pix_valid(out[4]), .pix_addr(out[24:5]), .pix_rgb(out[48:25]), .pix_back(out[57:49]), .frame_done(out[58]),
    .n_triangles(out[90:59]), .n_tiles(out[122:91]), .n_ztests(out[154:123]), .n_colors(out[186:155]),
    .n_solid(out[218:187]), .n_layers(out[250:219]), .n_merged(out[282:251]), .n_clocks(out[314:283]));
endmodule
