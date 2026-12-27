// Times the registers and the screen output on their own, each on its own clock.
// The machine itself is timed by timing_tiled.
module timing_control (input clk, pclk, reset, din, output reg dout, output reg pout);
  localparam IN = 548, OUT = 508;
  reg  [IN-1:0]  in;
  reg  [OUT-1:0] held;
  wire [OUT-1:0] out;
  reg  [9:0]     n;
  reg            rst, prst;
  always @(posedge clk) begin
    rst <= reset; in <= {in[IN-2:0], din}; n <= n + 10'd1;
    held <= n == 0 ? out : {held[OUT-2:0], 1'b0}; dout <= held[OUT-1];
  end
  wire awv, wv, br, arv, rr, dr, rfr, fd, oor, me, var, vrv;
  wire [7:0] awa, ara; wire [31:0] wd; wire [3:0] ws; wire [1:0] lv; wire [351:0] cnt; wire [127:0] vd;
  assign {awv, wv, br, arv, rr, dr, rfr, fd, oor, me, var, vrv, awa, ara, wd, ws, lv, cnt, vd} = in[547:0];
  wire [31:0] shown, missed, sb; wire [23:0] bg; wire on, bt;
  control #(.WIDTH(1008), .HEIGHT(672), .TEXTURE(1)) registers (
    .clk(clk), .reset(rst), .awvalid(awv), .awready(out[0]), .awaddr(awa), .wvalid(wv), .wready(out[1]), .wdata(wd), .wstrb(ws),
    .bvalid(out[2]), .bready(br), .arvalid(arv), .arready(out[3]), .araddr(ara), .rvalid(out[4]), .rready(rr), .rdata(out[36:5]),
    .irq(out[37]), .machine_reset(out[38]), .budget(out[45:39]), .use_lod(out[46]), .use_coarse(out[47]), .use_soft(out[48]), .use_coarse_light(out[339]), .style(out[393:340]),
    .shade_clocks(out[56:49]), .sort_base(out[88:57]), .picture_base(out[120:89]), .tex_base(out[152:121]), .tex_count_log(out[154:153]),
    .obj_err0(out[170:155]), .obj_err1(out[186:171]), .obj_err2(out[202:187]), .obj_focal_scale(out[218:203]), .obj_distance(out[238:219]),
    .obj_level(lv), .draw_valid(out[239]), .draw_ready(dr), .draw_addr(out[271:240]), .draw_count(out[295:272]), .end_frame(out[296]),
    .ready_for_frame(rfr), .frame_done(fd), .out_of_room(oor), .memory_error(me), .counts(cnt),
    .screen_on(on), .screen_base(sb), .background(bg), .shown(shown), .missed(missed), .between(bt));
  wire de, hs, vs; wire [23:0] rgb;
  screen_out #(.WIDTH(1008), .HEIGHT(672)) screen (
    .clk(clk), .reset(rst), .on(on), .base(sb), .background(bg), .shown(shown), .between(bt), .missed(missed),
    .arvalid(out[297]), .arready(var), .araddr(out[329:298]), .arlen(out[337:330]), .rvalid(vrv), .rready(out[338]), .rdata(vd),
    .pclk(pclk), .preset(prst), .vid_de(de), .vid_hsync(hs), .vid_vsync(vs), .vid_rgb(rgb));
  assign out[OUT-1:394] = 0;
  always @(posedge pclk) begin prst <= reset; pout <= ^{de, hs, vs, rgb}; end
endmodule
