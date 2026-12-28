// The registers a processor uses to run the machine, on an AXI4-Lite port. Always
// read and write whole 32-bit words. software/sloppy.h has the list, and functions
// that use them.
//
// Settings written while a frame is being drawn wait for the next one. Draws and
// ends can't wait like that: if there is no room, or the last frame isn't done, the
// write is ignored and STATUS says so.
module control #(
  parameter WIDTH = 360, parameter HEIGHT = 240, parameter K = 2, parameter TEXTURE = 0, parameter CHUNKS = 65536, parameter RECIPES = 0
) (
  input              clk, reset,
  // AXI4-Lite
  input              awvalid,
  output             awready,
  input      [7:0]   awaddr,
  input              wvalid,
  output             wready,
  input      [31:0]  wdata,
  input      [3:0]   wstrb,
  output reg         bvalid,
  input              bready,
  input              arvalid,
  output             arready,
  input      [7:0]   araddr,
  output reg         rvalid,
  input              rready,
  output reg [31:0]  rdata,
  output             irq,
  // the machine
  output reg         machine_reset,
  output reg [6:0]   budget,
  output reg         use_lod, use_coarse, use_soft, use_coarse_light,
  output reg [7:0]   shade_clocks,
  output reg [152:0]  style,            // {wobble, paper, ink, far 8x8, 4x4, 2x2, bands, flatten, smooth}
  // {three of {eye, start, down, across}: near, down, across; slack far, slack, shift, softness, map, on, address}: see sloppy_shadows
  output reg [377:0] sun,
  output reg [22:0]  tone,             // {the color table, whether it's used, squares, wide}: see sloppy_colors
  output reg [31:0]  sort_base, picture_base, tex_base,
  output reg [1:0]   tex_count_log,
  output reg [15:0]  obj_err0, obj_err1, obj_err2, obj_focal_scale,
  output reg [19:0]  obj_distance,
  input      [1:0]   obj_level,
  output             draw_valid,
  input              draw_ready,
  output     [31:0]  draw_addr,
  output     [23:0]  draw_count,
  output reg         end_frame,
  input              ready_for_frame, frame_done, out_of_room, memory_error,
  input      [351:0] counts,           // 11 of 32 bits, the first one lowest
  // the screen
  output reg         screen_on,
  output reg [31:0]  screen_base,
  output reg [23:0]  background,
  input      [31:0]  shown, missed,
  input              between
);
  // ------------------------------------------------------------------- writing
  // address and data may come in either order
  reg         have_a, have_d;
  reg  [5:0]  a;
  reg  [31:0] d;
  reg         whole;
  assign awready = !have_a && !reset;      // a request accepted during reset would be lost
  assign wready  = !have_d && !reset;
  wire        write = have_a && have_d && !bvalid;
  always @(posedge clk) begin
    if (awvalid && awready) a <= awaddr[7:2];
    if (wvalid && wready) begin d <= wdata; whole <= wstrb == 4'hf; end
    if (reset) begin have_a <= 1'b0; have_d <= 1'b0; bvalid <= 1'b0; end
    else begin
      if (awvalid && awready) have_a <= 1'b1; else if (write) have_a <= 1'b0;
      if (wvalid && wready)   have_d <= 1'b1; else if (write) have_d <= 1'b0;
      if (write) bvalid <= 1'b1; else if (bready) bvalid <= 1'b0;
    end
  end

  // ------------------------------------------------------------------ a frame
  reg         started;                 // the first draw or the end has been written
  reg         ending;                  // the end has been written
  wire        q_empty, q_quiet, q_full;
  wire        w_draw  = write && whole && a == 6'h0d, w_end = write && whole && a == 6'h0e;
  wire        w_reset = write && whole && a == 6'h0a;
  wire        push    = w_draw && !ending && !q_full;
  wire        refused = write && (!whole || (w_draw && (ending || q_full)) || (w_end && ending) || (w_reset && started));
  reg  [31:0] list;
  sync_fifo #(.DW(56), .LOG(4)) draws (
    .clk(clk), .reset(reset), .push(push), .pop(draw_valid && draw_ready), .din({d[23:0], list}),
    .head({draw_count, draw_addr}), .empty(q_empty), .quiet(q_quiet), .nearly_full(q_full));
  assign draw_valid = !q_empty && resetting == 0 && !machine_reset;
  reg         sent;                    // the machine knows about the end

  // {budget and switches, addresses}: as written, before the frame takes them
  reg  [18:0] set;
  reg  [152:0] set_style;
  reg  [377:0] set_sun;
  reg  [22:0]  set_tone;
  reg  [31:0] set_sort, set_picture, set_tex;
  reg  [1:0]  set_count;
  reg         was_done, was_between, was_refused, was_error, was_full;
  reg  [6:0]  irq_on;
  wire [6:0]  status = {was_error, q_full, was_refused, was_between, was_full, was_done, !ending};
  assign irq = (status & irq_on) != 0;
  reg  [3:0]  resetting;
  integer     n;

  always @(posedge clk) begin
    if (!started) begin
      {shade_clocks, use_coarse_light, use_soft, use_coarse, use_lod, budget} <= set;
      style <= set_style; sun <= set_sun; tone <= set_tone;
      sort_base <= set_sort; picture_base <= set_picture; tex_base <= set_tex; tex_count_log <= set_count;
    end
    end_frame <= 1'b0;
    if (reset) begin
      started <= 1'b0; ending <= 1'b0; sent <= 1'b0; irq_on <= 7'd0; resetting <= 4'd15; machine_reset <= 1'b1;
      was_done <= 1'b0; was_between <= 1'b0; was_refused <= 1'b0; was_error <= 1'b0; was_full <= 1'b0;
      set_sun <= 378'd0; set_tone <= 23'd0;
      set <= {8'd1, 11'd0}; set_style <= {99'd0, 48'hffffffffffff, 6'd0}; set_sort <= 32'd0; set_picture <= 32'd0; set_tex <= 32'd0; set_count <= 2'd0;
      screen_on <= 1'b0; screen_base <= 32'd0; background <= 24'd0; list <= 32'd0;
      obj_err0 <= 16'd0; obj_err1 <= 16'd0; obj_err2 <= 16'd0; obj_focal_scale <= 16'd0; obj_distance <= 20'd0;
    end else begin
      if (push || (w_end && !ending)) started <= 1'b1;
      if (w_end) ending <= 1'b1;
      if (ending && !sent && q_quiet && ready_for_frame && !machine_reset) begin end_frame <= 1'b1; sent <= 1'b1; end
      if (frame_done) begin started <= 1'b0; ending <= 1'b0; sent <= 1'b0; end

      if (w_reset && !started) resetting <= 4'd15; else if (resetting != 0) resetting <= resetting - 4'd1;
      machine_reset <= resetting != 0;

      if (write && whole) case (a)
        6'h03: begin                   // writing ones clears them
          if (d[1]) was_done <= 1'b0;
          if (d[3]) was_between <= 1'b0;
          if (d[4]) was_refused <= 1'b0;
          if (d[6]) was_error <= 1'b0;
        end
        6'h04: irq_on <= d[6:0];
        6'h05: set <= {d[23:16], d[11:8], d[6:0]};
        6'h06: set_sort <= {d[31:12], 12'd0};
        6'h07: set_picture <= {d[31:12], 12'd0};
        6'h08: set_tex <= {d[31:12], 12'd0};
        6'h09: set_count <= d[1:0];
        6'h0b: set_style[5:0] <= {d[6:4], d[2:0]};
        6'h0c: list <= d;
        6'h10: {obj_err1, obj_err0} <= d;
        6'h11: {obj_focal_scale, obj_err2} <= d;
        6'h12: obj_distance <= d[19:0];
        6'h14: screen_base <= {d[31:12], 12'd0};
        6'h15: screen_on <= d[0];
        6'h16: background <= d[23:0];
        6'h19: set_style[37:6] <= d;
        6'h1a: set_style[53:38] <= d[15:0];
        6'h1b: set_style[78:54] <= d[24:0];
        6'h1c: set_style[110:79] <= d;
        6'h1d: set_style[140:111] <= {d[30:28], d[26:0]};
        6'h1e: set_style[152:141] <= d[11:0];
        6'h2c: set_sun[29:0] <= {d[9:0], d[31:12]};
        6'h2d: set_sun[53:30] <= d[23:0];
        6'h2e: set_tone <= {d[31:12], d[2:0]};
        default: ;
      endcase
      for (n = 0; n < 12; n = n + 1) if (write && whole && a == 6'h30 + n[5:0]) set_sun[54 + n*27 +: 27] <= d[26:0];
      // something new wins over clearing the old
      if (frame_done) begin was_done <= 1'b1; was_full <= out_of_room; end
      if (between) was_between <= 1'b1;
      if (refused) was_refused <= 1'b1;
      if (memory_error) was_error <= 1'b1;
    end
  end

  // ------------------------------------------------------------------- reading
  // A read waits 8 clocks, so that the level is right for numbers just written.
  reg  [3:0]  wait_left;
  reg         reading;
  reg  [5:0]  ra;
  localparam [31:0] W32 = WIDTH, H32 = HEIGHT, K32 = K, T32 = TEXTURE, C32 = CHUNKS, R32 = RECIPES;
  assign arready = !reading && !rvalid && !reset;
  always @(posedge clk) begin
    if (arvalid && arready) ra <= araddr[7:2];
    wait_left <= arready ? 4'd8 : wait_left - 4'd1;
    if (reset) begin reading <= 1'b0; rvalid <= 1'b0; end
    else begin
      if (arvalid && arready) reading <= 1'b1;
      if (rvalid && rready) rvalid <= 1'b0;
      if (reading && wait_left == 0) begin
        reading <= 1'b0; rvalid <= 1'b1;
        case (ra)
          6'h00: rdata <= 32'h534c5031;        // "SLP1"
          6'h01: rdata <= {H32[15:0], W32[15:0]};
          6'h02: rdata <= {4'd0, C32[19:0], K32[3:0], 2'd0, R32[0], T32[0]};
          6'h03: rdata <= {25'd0, status};
          6'h04: rdata <= {25'd0, irq_on};
          6'h05: rdata <= {8'd0, set[18:11], 4'd0, set[10:7], 1'b0, set[6:0]};
          6'h06: rdata <= set_sort;
          6'h07: rdata <= set_picture;
          6'h08: rdata <= set_tex;
          6'h09: rdata <= {30'd0, set_count};
          6'h0b: rdata <= {25'd0, set_style[5:3], 1'b0, set_style[2:0]};
          6'h13: rdata <= {30'd0, obj_level};
          6'h14: rdata <= screen_base;
          6'h15: rdata <= {31'd0, screen_on};
          6'h16: rdata <= {8'd0, background};
          6'h17: rdata <= shown;
          6'h18: rdata <= missed;
          6'h19: rdata <= set_style[37:6];
          6'h1a: rdata <= {16'd0, set_style[53:38]};
          6'h1b: rdata <= {7'd0, set_style[78:54]};
          6'h1c: rdata <= set_style[110:79];
          6'h1d: rdata <= {1'b0, set_style[140:138], 1'b0, set_style[137:111]};
          6'h1e: rdata <= {20'd0, set_style[152:141]};
          6'h2c: rdata <= {set_sun[19:0], 2'd0, set_sun[29:20]};
          6'h2d: rdata <= {8'd0, set_sun[53:30]};
          6'h2e: rdata <= {set_tone[22:3], 9'd0, set_tone[2:0]};
          default: if (ra[5:4] == 2'd3) rdata <= ra[3:0] < 4'd12 ? {{5{set_sun[80 + ra[3:0]*27]}}, set_sun[54 + ra[3:0]*27 +: 27]} : 32'd0;
            else rdata <= ra[5] && ra[4:0] < 5'd11 ? counts[ra[3:0]*32 +: 32] : 32'd0;
        endcase
      end
    end
  end
endmodule
