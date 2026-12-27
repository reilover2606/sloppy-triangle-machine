// The same as timing_top, for the machine with outside memory at 1008x672.
module timing_tiled #(parameter TEXTURE = 0, parameter PIPES = 1) (input clk, reset, din, output reg dout);
  localparam IN = 946, OUT = 572;
  reg  [IN-1:0]  in;
  reg  [OUT-1:0] held;
  wire [OUT-1:0] out;
  reg  [9:0]     n;
  reg            rst;
  always @(posedge clk) begin
    rst  <= reset;
    in   <= {in[IN-2:0], din};
    n    <= n + 10'd1;
    held <= n == 0 ? out : {held[OUT-2:0], 1'b0};
    dout <= held[OUT-1];
  end
  wire         use_lod, use_coarse, use_soft, use_coarse_light, draw_valid, end_frame, arready, rvalid, awready, wready, bvalid;
  wire [6:0]   budget;
  wire [152:0]  style;
  wire [377:0]  sun;
  wire [22:0]   tone;
  wire [7:0]   shade_clocks;
  wire [15:0]  err0, err1, err2, scale;
  wire [19:0]  dist;
  wire [31:0]  sort_base, picture_base, draw_addr;
  wire [23:0]  draw_count;
  wire [127:0] rdata;
  wire [31:0]  tex_base;
  wire [1:0]   tex_count_log;
  assign {use_lod, use_coarse, use_soft, use_coarse_light, draw_valid, end_frame, arready, rvalid, awready, wready, bvalid, budget,
          shade_clocks, err0, err1, err2, scale, dist, sort_base, picture_base, draw_addr, draw_count, rdata, tex_base, tex_count_log, style, sun, tone} = in;
  wire [1:0]   level;
  wire         draw_ready, ready, done, no_room, arvalid, rready, awvalid, wvalid, wlast, bready;
  wire [31:0]  araddr, awaddr, c0, c1, c2, c3, c4, c5, c6, c7, c8, c9, c10;
  wire [7:0]   arlen, awlen;
  wire [127:0] wdata;
  assign out = {level, draw_ready, ready, done, no_room, arvalid, rready, awvalid, wvalid, wlast, bready,
                araddr, awaddr, arlen, awlen, wdata, c0, c1, c2, c3, c4, c5, c6, c7, c8, c9, c10};
  tiled_machine #(.WIDTH(1008), .HEIGHT(672), .TEXTURE(TEXTURE), .PIPES(PIPES)) machine (
    .clk(clk), .reset(rst), .budget(budget), .use_lod(use_lod), .use_coarse(use_coarse), .use_soft(use_soft), .use_coarse_light(use_coarse_light), .style(style), .sun(sun), .tone(tone),
    .shade_clocks(shade_clocks), .obj_err0(err0), .obj_err1(err1), .obj_err2(err2), .obj_focal_scale(scale),
    .obj_distance(dist), .obj_level(level), .sort_base(sort_base), .picture_base(picture_base),
    .tex_base(tex_base), .tex_count_log(tex_count_log),
    .draw_valid(draw_valid), .draw_ready(draw_ready), .draw_addr(draw_addr), .draw_count(draw_count),
    .end_frame(end_frame), .ready_for_frame(ready), .frame_done(done), .out_of_room(no_room),
    .arvalid(arvalid), .arready(arready), .araddr(araddr), .arlen(arlen), .rvalid(rvalid), .rready(rready),
    .rdata(rdata), .awvalid(awvalid), .awready(awready), .awaddr(awaddr), .awlen(awlen), .wvalid(wvalid),
    .wready(wready), .wdata(wdata), .wlast(wlast), .bvalid(bvalid), .bready(bready),
    .n_triangles(c0), .n_copies(c1), .n_tiles(c2), .n_ztests(c3), .n_colors(c4), .n_solid(c5),
    .n_layers(c6), .n_merged(c7), .n_misses(c10), .n_sort_clocks(c8), .n_clocks(c9));
endmodule
