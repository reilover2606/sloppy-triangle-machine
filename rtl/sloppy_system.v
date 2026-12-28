// Everything, ready to connect to a processor, memory and a screen: the machine
// with outside memory, its registers, and the screen output. The port names are
// the ones Vivado's block design recognizes by itself.
//
//   s_axi   AXI4-Lite, from the processor          m_axi   AXI4, to memory, for drawing
//   v_axi   AXI4, to memory, reading only, for the screen. It can't wait long, so
//           give it a memory port of its own.
//
// pclk is the screen's clock; it needs no relation to aclk. The default screen is
// 1280x720 at 60 frames a second, which needs 74.25 MHz.
module sloppy_system #(
  parameter WIDTH = 1008, parameter HEIGHT = 672,      // the picture: see tiled_machine
  parameter K = 2, parameter TEXTURE = 1, parameter CHUNKS = 65536, parameter PIPES = 2, parameter STORE_LOG = 11,
  parameter RECIPES = 0, parameter COOKS_LOG = 3, parameter TICKETS_LOG = 13,
  parameter H_SHOW = 1280, parameter H_FRONT = 110, parameter H_SYNC = 40, parameter H_BACK = 220,
  parameter V_SHOW = 720,  parameter V_FRONT = 5,   parameter V_SYNC = 5,  parameter V_BACK = 20
) (
  // the attributes tell Vivado what belongs together
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:m_axi:v_axi, ASSOCIATED_RESET aresetn" *)
  input          aclk,
  (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
  (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
  input          aresetn,              // at least 16 clocks long, and as long for pclk
  (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT" *)
  (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
  output         irq,

  input          s_axi_awvalid,
  output         s_axi_awready,
  input  [11:0]  s_axi_awaddr,         // 4 KB, the least a processor can map; it repeats every 256 bytes
  input  [2:0]   s_axi_awprot,
  input          s_axi_wvalid,
  output         s_axi_wready,
  input  [31:0]  s_axi_wdata,
  input  [3:0]   s_axi_wstrb,
  output         s_axi_bvalid,
  input          s_axi_bready,
  output [1:0]   s_axi_bresp,
  input          s_axi_arvalid,
  output         s_axi_arready,
  input  [11:0]  s_axi_araddr,
  input  [2:0]   s_axi_arprot,
  output         s_axi_rvalid,
  input          s_axi_rready,
  output [31:0]  s_axi_rdata,
  output [1:0]   s_axi_rresp,

  output         m_axi_arvalid,
  input          m_axi_arready,
  output [31:0]  m_axi_araddr,
  output [7:0]   m_axi_arlen,
  output [2:0]   m_axi_arsize,
  output [1:0]   m_axi_arburst,
  output [3:0]   m_axi_arcache,
  output [2:0]   m_axi_arprot,
  input          m_axi_rvalid,
  output         m_axi_rready,
  input  [127:0] m_axi_rdata,
  input  [1:0]   m_axi_rresp,
  input          m_axi_rlast,
  output         m_axi_awvalid,
  input          m_axi_awready,
  output [31:0]  m_axi_awaddr,
  output [7:0]   m_axi_awlen,
  output [2:0]   m_axi_awsize,
  output [1:0]   m_axi_awburst,
  output [3:0]   m_axi_awcache,
  output [2:0]   m_axi_awprot,
  output         m_axi_wvalid,
  input          m_axi_wready,
  output [127:0] m_axi_wdata,
  output [15:0]  m_axi_wstrb,
  output         m_axi_wlast,
  input          m_axi_bvalid,
  output         m_axi_bready,
  input  [1:0]   m_axi_bresp,

  output         v_axi_arvalid,
  input          v_axi_arready,
  output [31:0]  v_axi_araddr,
  output [7:0]   v_axi_arlen,
  output [2:0]   v_axi_arsize,
  output [1:0]   v_axi_arburst,
  output [3:0]   v_axi_arcache,
  output [2:0]   v_axi_arprot,
  input          v_axi_rvalid,
  output         v_axi_rready,
  input  [127:0] v_axi_rdata,
  input  [1:0]   v_axi_rresp,
  input          v_axi_rlast,

  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 pclk CLK" *)
  input          pclk,
  output         vid_de, vid_hsync, vid_vsync,
  output [23:0]  vid_rgb               // {red, green, blue}
);
  assign s_axi_bresp = 2'b00;
  assign s_axi_rresp = 2'b00;
  // 16 bytes a beat, one after the other, ordinary memory
  assign {m_axi_arsize, m_axi_awsize, v_axi_arsize}    = {3{3'd4}};
  assign {m_axi_arburst, m_axi_awburst, v_axi_arburst} = {3{2'b01}};
  assign {m_axi_arcache, m_axi_awcache, v_axi_arcache} = {3{4'b0011}};
  assign {m_axi_arprot, m_axi_awprot, v_axi_arprot}    = {3{3'b000}};
  assign m_axi_wstrb = 16'hffff;

  reg reset;
  always @(posedge aclk) reset <= !aresetn;
  (* async_reg = "true" *) reg [2:0] preset;
  always @(posedge pclk) preset <= {preset[1:0], !aresetn};

  // a wrong address, most likely
  reg memory_error;
  always @(posedge aclk)
    memory_error <= !reset && ((m_axi_rvalid && m_axi_rready && m_axi_rresp[1]) || (m_axi_bvalid && m_axi_bready && m_axi_bresp[1])
                               || (v_axi_rvalid && v_axi_rready && v_axi_rresp[1]));

  wire         machine_reset, use_lod, use_coarse, use_soft, use_coarse_light, draw_valid, draw_ready, end_frame, ready, done, no_room;
  wire [6:0]   budget;
  wire [152:0]  style;
  wire [377:0]  sun;
  wire [22:0]   tone;
  wire [7:0]   shade_clocks;
  wire [31:0]  sort_base, picture_base, tex_base, draw_addr, screen_base, shown, missed;
  wire [1:0]   tex_count_log, level;
  wire [15:0]  err0, err1, err2, scale;
  wire [19:0]  distance;
  wire [23:0]  draw_count, background;
  wire         screen_on, between;
  wire [351:0] counts;
  control #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .K(K), .TEXTURE(TEXTURE), .CHUNKS(CHUNKS), .RECIPES(RECIPES)) registers (
    .clk(aclk), .reset(reset),
    .awvalid(s_axi_awvalid), .awready(s_axi_awready), .awaddr(s_axi_awaddr[7:0]),
    .wvalid(s_axi_wvalid), .wready(s_axi_wready), .wdata(s_axi_wdata), .wstrb(s_axi_wstrb),
    .bvalid(s_axi_bvalid), .bready(s_axi_bready),
    .arvalid(s_axi_arvalid), .arready(s_axi_arready), .araddr(s_axi_araddr[7:0]),
    .rvalid(s_axi_rvalid), .rready(s_axi_rready), .rdata(s_axi_rdata), .irq(irq),
    .machine_reset(machine_reset), .budget(budget), .use_lod(use_lod), .use_coarse(use_coarse), .use_soft(use_soft), .use_coarse_light(use_coarse_light), .style(style), .sun(sun), .tone(tone),
    .shade_clocks(shade_clocks), .sort_base(sort_base), .picture_base(picture_base), .tex_base(tex_base),
    .tex_count_log(tex_count_log), .obj_err0(err0), .obj_err1(err1), .obj_err2(err2),
    .obj_focal_scale(scale), .obj_distance(distance), .obj_level(level),
    .draw_valid(draw_valid), .draw_ready(draw_ready), .draw_addr(draw_addr), .draw_count(draw_count),
    .end_frame(end_frame), .ready_for_frame(ready), .frame_done(done), .out_of_room(no_room),
    .memory_error(memory_error), .counts(counts),
    .screen_on(screen_on), .screen_base(screen_base), .background(background),
    .shown(shown), .missed(missed), .between(between));

  tiled_machine #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .K(K), .TEXTURE(TEXTURE), .CHUNKS(CHUNKS), .PIPES(PIPES), .STORE_LOG(STORE_LOG), .RECIPES(RECIPES), .COOKS_LOG(COOKS_LOG), .TICKETS_LOG(TICKETS_LOG)) machine (
    .clk(aclk), .reset(machine_reset), .budget(budget), .use_lod(use_lod), .use_coarse(use_coarse), .use_soft(use_soft), .use_coarse_light(use_coarse_light), .style(style), .sun(sun), .tone(tone),
    .shade_clocks(shade_clocks), .obj_err0(err0), .obj_err1(err1), .obj_err2(err2), .obj_focal_scale(scale),
    .obj_distance(distance), .obj_level(level), .sort_base(sort_base), .picture_base(picture_base),
    .tex_base(tex_base), .tex_count_log(tex_count_log),
    .draw_valid(draw_valid), .draw_ready(draw_ready), .draw_addr(draw_addr), .draw_count(draw_count),
    .end_frame(end_frame), .ready_for_frame(ready), .frame_done(done), .out_of_room(no_room),
    .arvalid(m_axi_arvalid), .arready(m_axi_arready), .araddr(m_axi_araddr), .arlen(m_axi_arlen),
    .rvalid(m_axi_rvalid), .rready(m_axi_rready), .rdata(m_axi_rdata),
    .awvalid(m_axi_awvalid), .awready(m_axi_awready), .awaddr(m_axi_awaddr), .awlen(m_axi_awlen),
    .wvalid(m_axi_wvalid), .wready(m_axi_wready), .wdata(m_axi_wdata), .wlast(m_axi_wlast),
    .bvalid(m_axi_bvalid), .bready(m_axi_bready),
    .n_triangles(counts[31:0]), .n_copies(counts[63:32]), .n_tiles(counts[95:64]), .n_ztests(counts[127:96]),
    .n_colors(counts[159:128]), .n_solid(counts[191:160]), .n_layers(counts[223:192]), .n_merged(counts[255:224]),
    .n_misses(counts[287:256]), .n_sort_clocks(counts[319:288]), .n_clocks(counts[351:320]));

  screen_out #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .H_SHOW(H_SHOW), .H_FRONT(H_FRONT), .H_SYNC(H_SYNC), .H_BACK(H_BACK),
               .V_SHOW(V_SHOW), .V_FRONT(V_FRONT), .V_SYNC(V_SYNC), .V_BACK(V_BACK)) screen (
    .clk(aclk), .reset(reset), .on(screen_on), .base(screen_base), .background(background),
    .shown(shown), .between(between), .missed(missed),
    .arvalid(v_axi_arvalid), .arready(v_axi_arready), .araddr(v_axi_araddr), .arlen(v_axi_arlen),
    .rvalid(v_axi_rvalid), .rready(v_axi_rready), .rdata(v_axi_rdata),
    .pclk(pclk), .preset(preset[2]), .vid_de(vid_de), .vid_hsync(vid_hsync), .vid_vsync(vid_vsync), .vid_rgb(vid_rgb));
endmodule
