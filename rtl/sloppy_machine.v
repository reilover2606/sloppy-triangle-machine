// The sloppy triangle machine.
//
//   corners -> triangle_setup -> queue -> tile_walker (8x8 testers)
//           -> pixel_pipe -> memory -> scan_out -> picture
//
// How to use it: hold reset, wait for ready_for_frame, then send triangles.
// Raise end_frame for one clock after the last one. The picture comes out as a
// stream of pixels, ending with frame_done. The settings must not change
// between a frame's first triangle and its frame_done.
module sloppy_machine #(
  parameter WIDTH  = 360,   // both must be multiples of 8, at most 1024
  parameter HEIGHT = 240,
  parameter K      = 2,     // see-through layers kept per pixel
  parameter TEXTURE = 0,    // 1 to multiply colors by textures from outside memory
  parameter PIPES  = 1      // pixels per clock, 1 or 2
) (
  input              clk, reset,
  // settings
  input      [6:0]   budget,         // pixels, 4 fraction bits: 16 is one pixel
  input              use_lod, use_coarse, use_soft, use_coarse_light,
  input      [7:0]   shade_clocks,   // clocks one color takes, at least 1
  input      [53:0]  style,          // see pixel_pipe
  // triangle budget: ask before sending an object (answers 4 clocks later)
  input      [15:0]  obj_err0, obj_err1, obj_err2,
  input      [15:0]  obj_focal_scale,
  input      [19:0]  obj_distance,
  output     [1:0]   obj_level,
  // The part of the picture this machine draws. Use 0, WIDTH-1, 0 and HEIGHT-1 for
  // all of it. x_first and y_first are multiples of 8.
  input      [9:0]   x_first, x_last, y_first, y_last,
  // triangles
  input              tri_valid,
  output             tri_ready,
  input      [47:0]  tri_x, tri_y, tri_z,
  input      [71:0]  tri_rgb,
  input      [47:0]  tri_u, tri_v,   // place on the texture: texels, 4 fraction bits
  input      [39:0]  tri_tex,        // which texture, and how: see texture_unit
  input      [67:0]  tri_light,      // light map: see light_unit
  input              end_frame,
  output             ready_for_frame,
  // textures: see texture_unit
  input      [31:0]  tex_base,
  input      [1:0]   tex_count_log,
  output             tex_ask,
  input              tex_ask_ready,
  output     [31:0]  tex_addr,
  input              tex_rvalid,
  input      [127:0] tex_rdata,
  // picture
  input              pix_hold,       // stop soon: up to 16 more pixels may come
  output             pix_valid,
  output     [19:0]  pix_addr,
  output     [23:0]  pix_rgb,
  output     [8:0]   pix_back,
  output             frame_done,
  // counts since the frame began
  output reg [31:0]  n_triangles, n_tiles, n_ztests, n_colors,
                     n_solid, n_layers, n_merged, n_misses, n_clocks
);
  localparam EW = 36, DW = 21;
  localparam DEPTH = WIDTH*HEIGHT;
  localparam AW = $clog2(DEPTH);
  // with two pipes, each has a memory for its half of the tiles
  localparam STRIDE = PIPES == 2 ? (WIDTH + 15) / 16 * 8 : WIDTH;
  localparam BANK = STRIDE*HEIGHT, BAW = $clog2(BANK);
  localparam [31:0] LAST = BANK - 1;
  localparam BW = 40 + 6*EW + 6*DW + EW + 41 + 72 + 99 + 4 + 12 + 68 + 40 + 192 + 48 + 72;

  localparam MEM = 4;       // clocks a memory read takes, end to end

  reg       soft_on;
  reg [1:0] rate_log, light_log;
  always @(posedge clk) begin
    soft_on  <= use_soft && budget != 0;
    rate_log <= !use_coarse ? 2'd0 : budget >= 7'd96 ? 2'd3 : budget >= 7'd48 ? 2'd2 : budget >= 7'd16 ? 2'd1 : 2'd0;
    light_log <= !use_coarse_light ? 2'd0 : budget >= 7'd96 ? 2'd3 : budget >= 7'd48 ? 2'd2 : budget >= 7'd16 ? 2'd1 : 2'd0;
  end

  lod_select choose_level (
    .clk(clk), .enable(use_lod), .budget(budget), .err0(obj_err0), .err1(obj_err1), .err2(obj_err2),
    .focal_scale(obj_focal_scale), .distance(obj_distance), .level(obj_level));

  // clearing after reset, drawing, finishing up, reading out
  localparam S_CLEAR = 2'd0, S_DRAW = 2'd1, S_FLUSH = 2'd2, S_SCAN = 2'd3;
  reg [1:0]    state;
  reg [BAW-1:0] clear_addr;
  assign ready_for_frame = state == S_DRAW;

  wire setup_ready, setup_valid, setup_idle, q_full, q_empty, q_quiet, q_pop;
  wire [BW-1:0] setup_data, t;
  assign tri_ready = setup_ready && state == S_DRAW;
  triangle_setup #(.EW(EW), .DW(DW), .BW(BW)) setup (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget),
    .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(tri_valid && state == S_DRAW), .in_ready(setup_ready),
    .in_x(tri_x), .in_y(tri_y), .in_z(tri_z), .in_rgb(tri_rgb),
    .in_u(tri_u), .in_v(tri_v), .in_tex(tri_tex), .in_light(tri_light),
    .out_valid(setup_valid), .out_ready(!q_full), .out_data(setup_data), .idle(setup_idle));
  // the walker first looks at a triangle a clock after it sees there is one
  sync_fifo #(.DW(BW), .LOG(2), .ROOM(1), .LATE(1)) queue (
    .clk(clk), .reset(reset), .push(setup_valid && !q_full), .pop(q_pop),
    .din(setup_data), .head(t), .empty(q_empty), .quiet(q_quiet), .nearly_full(q_full));

  wire [9:0] x0, x1, y0, y1;
  wire [3*EW-1:0] e_first, bias;
  wire [3*DW-1:0] dex, dey;
  wire [EW-1:0] area;
  wire [40:0] recip;
  wire [71:0] band, rgb;
  wire [98:0] rband;
  wire [47:0] z;
  wire [95:0] tex_u, tex_v;       // times z, for perspective
  wire signed [11:0] lod;
  wire [39:0] tex;
  wire [67:0] light;
  wire [3:0] level;
  assign {x0, x1, y0, y1, e_first, bias, dex, dey, area, recip, band, rband, level, lod, light, tex, tex_v, tex_u, z, rgb} = t;

  wire tile_valid, tile_ready, tile_tested, pipe_idle;
  wire [63:0] tile_mask;
  wire [6:0] tile_x, tile_y;
  wire [3*EW-1:0] tile_e;
  tile_walker #(.EW(EW), .DW(DW)) walker (
    .clk(clk), .reset(reset), .tri_valid(!q_empty), .tri_done(q_pop),
    .x0(x0), .x1(x1), .y0(y0), .y1(y1), .e_first(e_first), .bias(bias), .dex(dex), .dey(dey),
    .tile_valid(tile_valid), .tile_ready(tile_ready), .tile_mask(tile_mask),
    .tile_x(tile_x), .tile_y(tile_y), .tile_e(tile_e),
    .pixels_idle(pipe_idle), .tile_tested(tile_tested));

  // each pipe has its own share of the memory, and reads its own textures
  wire [PIPES-1:0] p_ready, p_idle, p_swe, p_lwe, ev_ztest, ev_color, ev_merged, p_ask, p_ask_ready, p_rvalid;
  wire [PIPES*2-1:0]  ev_miss;
  wire [PIPES*32-1:0] p_ask_addr;
  wire [PIPES*40-1:0] b_solid;
  wire [PIPES*K*48-1:0] b_layers;
  wire         s_busy, s_we;
  wire [BAW-1:0] s_raddr, s_waddr;
  wire [PIPES-1:0] s_bank;                   // whose memory the scan is writing to
  wire         owner = PIPES == 2 && (tile_x[0] ^ tile_y[0]);
  assign       tile_ready = p_ready[owner];
  assign       pipe_idle = &p_idle;
  genvar g;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_pipe
      wire            mine_valid, mine_ready, mine_quiet, idle;
      wire [63:0]     mine_mask;
      wire [6:0]      mine_x, mine_y;
      wire [3*EW-1:0] mine_e;
      if (PIPES == 1) begin : g_direct
        assign mine_valid = tile_valid;
        assign p_ready[g] = mine_ready;
        assign mine_quiet = 1'b1;
        assign {mine_mask, mine_x, mine_y, mine_e} = {tile_mask, tile_x, tile_y, tile_e};
      end else begin : g_queue
        // so that one pipe's slow tile doesn't keep the other waiting
        wire full, empty;
        assign p_ready[g] = !full;
        assign mine_valid = !empty;
        sync_fifo #(.DW(64+14+3*EW), .LOG(3), .ROOM(1)) tiles (
          .clk(clk), .reset(reset), .push(tile_valid && !full && owner == g[0]), .pop(mine_valid && mine_ready),
          .din({tile_mask, tile_x, tile_y, tile_e}), .head({mine_mask, mine_x, mine_y, mine_e}),
          .empty(empty), .quiet(mine_quiet), .nearly_full(full));
      end
      assign p_idle[g] = idle && mine_quiet;

      wire [BAW-1:0]  p_raddr, p_waddr;
      wire [39:0]     p_solid_d;
      wire [K*48-1:0] p_layers_d;
      pixel_pipe #(.EW(EW), .DW(DW), .AW(BAW), .STRIDE(STRIDE), .PIPES(PIPES), .K(K), .MEM(MEM), .TEXTURE(TEXTURE)) pipe (
        .clk(clk), .reset(reset), .soft_on(soft_on), .coarse_log(rate_log), .light_log(light_log), .style(style), .shade_clocks(shade_clocks),
        .dex(dex), .dey(dey), .area(area), .recip(recip), .band(band), .rband(rband), .z(z), .rgb(rgb),
        .u(tex_u), .v_tex(tex_v), .level(level), .lod(lod), .tex(tex), .light(light),
        .tex_base(tex_base), .tex_count_log(tex_count_log),
        .tex_ask(p_ask[g]), .tex_ask_ready(p_ask_ready[g]), .tex_addr(p_ask_addr[g*32 +: 32]), .tex_rvalid(p_rvalid[g]), .tex_rdata(tex_rdata),
        .tile_valid(mine_valid), .tile_ready(mine_ready), .tile_mask(mine_mask),
        .tile_x(mine_x), .tile_y(mine_y), .tile_e(mine_e), .idle(idle),
        .mem_raddr(p_raddr), .solid_q(b_solid[g*40 +: 40]), .layers_q(b_layers[g*K*48 +: K*48]),
        .solid_we(p_swe[g]), .solid_d(p_solid_d), .layers_we(p_lwe[g]), .layers_d(p_layers_d),
        .mem_waddr(p_waddr), .ev_ztest(ev_ztest[g]), .ev_color(ev_color[g]), .ev_merged(ev_merged[g]), .ev_miss(ev_miss[g*2 +: 2]));

      // the memory's inputs come from registers, which takes one of MEM's clocks
      reg             solid_we, layer_we;
      reg  [BAW-1:0]  waddr, raddr;
      reg  [39:0]     solid_d;
      reg  [K*48-1:0] layers_d;
      wire            wipe = state == S_CLEAR || (s_we && s_bank[g]);
      always @(posedge clk) begin
        solid_we <= wipe || p_swe[g];
        layer_we <= wipe || p_lwe[g];
        waddr    <= state == S_CLEAR ? clear_addr : s_we ? s_waddr : p_waddr;
        solid_d  <= wipe ? 40'd0 : p_solid_d;
        layers_d <= wipe ? {(K*48){1'b0}} : p_layers_d;
        raddr    <= s_busy ? s_raddr : p_raddr;
      end
      pixel_ram #(.DW(40), .AW(BAW), .DEPTH(BANK), .DELAY(MEM-1)) solid_ram (
        .clk(clk), .we(solid_we), .waddr(waddr), .wdata(solid_d), .raddr(raddr), .rdata(b_solid[g*40 +: 40]));
      pixel_ram #(.DW(K*48), .AW(BAW), .DEPTH(BANK), .DELAY(MEM-1)) layer_ram (
        .clk(clk), .we(layer_we), .waddr(waddr), .wdata(layers_d), .raddr(raddr), .rdata(b_layers[g*K*48 +: K*48]));
    end
    if (PIPES == 1) begin : g_ask_direct
      assign tex_ask = p_ask;
      assign tex_addr = p_ask_addr;
      assign p_ask_ready = tex_ask_ready;
      assign p_rvalid = tex_rvalid;
    end else begin : g_ask_share
      ask_share share (
        .clk(clk), .reset(reset), .a_ask(p_ask[0]), .b_ask(p_ask[1]), .a_ready(p_ask_ready[0]), .b_ready(p_ask_ready[1]),
        .a_addr(p_ask_addr[31:0]), .b_addr(p_ask_addr[63:32]), .a_rvalid(p_rvalid[0]), .b_rvalid(p_rvalid[1]),
        .ask(tex_ask), .ask_ready(tex_ask_ready), .addr(tex_addr), .rvalid(tex_rvalid));
    end
  endgenerate

  wire [AW-1:0] s_addr;
  wire scan_start = state == S_FLUSH && setup_idle && q_quiet && pipe_idle;
  scan_out #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .STRIDE(STRIDE), .PIPES(PIPES), .BAW(BAW), .AW(AW), .K(K), .MEM(MEM)) scan (
    .clk(clk), .reset(reset), .start(scan_start), .hold(pix_hold), .busy(s_busy),
    .raddr(s_raddr), .solid_q(b_solid), .layers_q(b_layers),
    .we(s_we), .bank(s_bank), .waddr(s_waddr), .out_valid(pix_valid), .out_addr(s_addr),
    .out_rgb(pix_rgb), .out_back(pix_back), .done(frame_done));
  assign pix_addr = {{(20-AW){1'b0}}, s_addr};

  // counts from every pipe, a clock later
  reg [1:0] m_ztest, m_color, m_solid, m_layer, m_merged;
  reg [2:0] m_miss;
  integer i;
  function [1:0] ones(input [1:0] bits);
    ones = {1'b0, bits[0]} + {1'b0, bits[1]};
  endfunction
  reg [2:0] miss_sum;
  always @* begin
    miss_sum = 3'd0;
    for (i = 0; i < PIPES; i = i + 1) miss_sum = miss_sum + {1'b0, ev_miss[i*2 +: 2]};
  end
  localparam [1:0] BOTH = PIPES == 2 ? 2'd3 : 2'd1;
  always @(posedge clk) begin
    m_ztest <= ones(BOTH & {ev_ztest[PIPES-1], ev_ztest[0]});
    m_color <= ones(BOTH & {ev_color[PIPES-1], ev_color[0]});
    m_solid <= ones(BOTH & {p_swe[PIPES-1], p_swe[0]});
    m_layer <= ones(BOTH & {p_lwe[PIPES-1], p_lwe[0]});
    m_merged <= ones(BOTH & {ev_merged[PIPES-1], ev_merged[0]});
    m_miss <= miss_sum;
  end

  reg starts, taken;
  reg fresh_frame;   // the next triangle starts the counts again
  wire take = tri_valid && tri_ready;
  always @(posedge clk)
    if (reset) begin
      state <= S_CLEAR; clear_addr <= 0; fresh_frame <= 1'b1; starts <= 1'b0; taken <= 1'b0;
      n_triangles <= 0; n_tiles <= 0; n_ztests <= 0; n_colors <= 0;
      n_solid <= 0; n_layers <= 0; n_merged <= 0; n_misses <= 0; n_clocks <= 0;
    end else begin
      case (state)
        S_CLEAR: begin
          clear_addr <= clear_addr + 1'b1;
          if (clear_addr == LAST[BAW-1:0]) state <= S_DRAW;
        end
        S_DRAW:  if (end_frame) state <= S_FLUSH;
        S_FLUSH: if (scan_start) state <= S_SCAN;
        default: if (frame_done) begin state <= S_DRAW; fresh_frame <= 1'b1; end
      endcase
      if (fresh_frame && (take || end_frame)) begin
        fresh_frame <= 1'b0;
      end
      // these start again a clock later, long before there is anything to count
      starts <= fresh_frame && (take || end_frame); taken <= take;
      n_triangles <= (starts ? 32'd0 : n_triangles) + {31'd0, taken};
      if (starts) begin
        n_clocks <= 32'd2;                      // this one and the one before
        n_tiles <= 0; n_ztests <= 0; n_colors <= 0;
        n_solid <= 0; n_layers <= 0; n_merged <= 0; n_misses <= 0;
      end else begin
        if (!fresh_frame && (state == S_DRAW || state == S_FLUSH)) n_clocks <= n_clocks + 32'd1;  // drawing only
        n_tiles     <= n_tiles     + {31'd0, tile_tested};
        n_ztests    <= n_ztests    + {30'd0, m_ztest};
        n_colors    <= n_colors    + {30'd0, m_color};
        n_solid     <= n_solid     + {30'd0, m_solid};
        n_layers    <= n_layers    + {30'd0, m_layer};
        n_merged   <= n_merged   + {30'd0, m_merged};
        n_misses    <= n_misses    + {29'd0, m_miss};
      end
    end
endmodule
