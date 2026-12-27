// The sloppy triangle machine.
//
//   corners -> triangle_setup -> tile_walker (8x8 testers)
//           -> pixel_pipe -> memory -> scan_out -> picture
//
// How to use it: hold reset, wait for ready_for_frame, then send triangles.
// Raise end_frame for one clock after the last one. The picture comes out as a
// stream of pixels, ending with frame_done. The settings must not change
// between a frame's first triangle and its frame_done.
//
// With BUFFERS = 2 there are two memories for the picture, and the next frame's triangles
// can be sent while the last frame comes out. frame_taken is high for one clock when a
// frame starts to come out; the next frame's x_first and so on must be there a clock later.
module sloppy_machine #(
  parameter WIDTH  = 360,   // both must be multiples of 8, at most 1024
  parameter HEIGHT = 240,
  parameter K      = 2,     // see-through layers kept per pixel
  parameter TEXTURE = 0,    // 1 to multiply colors by textures from outside memory
  parameter PIPES  = 1,     // pixels per clock, 1 or 2
  parameter BUFFERS = 1,    // pictures in memory, 1 or 2
  parameter MAP_W = WIDTH, parameter MAP_H = HEIGHT,     // the whole picture's size, and the shadow map's
  parameter STORE_LOG = 11  // texture blocks kept for all pipes, see texture_store; 0 for none
) (
  input              clk, reset,
  // settings
  input      [6:0]   budget,         // pixels, 4 fraction bits: 16 is one pixel
  input              use_lod, use_coarse, use_soft, use_coarse_light,
  input      [7:0]   shade_clocks,   // clocks one color takes, at least 1
  input      [152:0]  style,         // {wobble, paper, ink, and what pixel_pipe needs}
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
  input      [63:0]  tri_tex,        // which texture, how, how much glass hides, and how much light is the sun's: see texture_unit
  input      [91:0]  tri_light,      // light map or shine: see texture_unit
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
  // shadows, only with textures: see shadows
  input      [377:0] sun,
  input              sun_fresh,      // a picture begins
  input      [22:0]  tone,           // how colors are kept, added and graded: see sloppy_colors. Only with textures
  output             sun_ask,
  input              sun_ask_ready,
  output     [31:0]  sun_addr,
  input              sun_rvalid,
  input      [127:0] sun_rdata,
  // picture
  input              pix_hold,       // stop soon: 50 more clocks of pixels may come
  output     [PIPES-1:0]    pix_valid,     // see scan_out
  output     [PIPES*20-1:0] pix_addr,
  output     [PIPES*24-1:0] pix_rgb,
  output     [PIPES*9-1:0]  pix_back,
  // or a shadow map, see map_out
  output             map_valid, map_start, map_last,
  output     [5:0]   map_row,
  output     [127:0] map_data,
  output             frame_taken,
  output             frame_done,
  // counts for the frame that's coming out
  output reg [31:0]  n_triangles, n_tiles, n_ztests, n_colors,
                     n_solid, n_layers, n_merged, n_misses, n_clocks
);
  localparam EW = 36, DW = 21;
  // with two pipes, each has a memory for its half of the tiles
  localparam STRIDE = PIPES == 2 ? (WIDTH + 15) / 16 * 8 : WIDTH;
  localparam BANK = STRIDE*HEIGHT, BAW = $clog2(BANK);
  localparam [31:0] LAST = BANK - 1;
  localparam BW = 40 + 6*EW + 6*DW + EW + 41 + 72 + 99 + 4 + 12 + 92 + 64 + 192 + 48 + 72;

  localparam SL = 5;        // 2^SL triangles can be in the pixel pipes at once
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

  wire setup_ready, setup_idle, q_empty, q_pop;
  wire [BW-1:0] t;
  assign tri_ready = setup_ready && state == S_DRAW;
  triangle_setup #(.EW(EW), .DW(DW), .BW(BW)) setup (
    .clk(clk), .reset(reset), .soft_on(soft_on), .budget(budget), .sway(style[152:141]),
    .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(tri_valid && state == S_DRAW), .in_ready(setup_ready),
    .in_x(tri_x), .in_y(tri_y), .in_z(tri_z), .in_rgb(tri_rgb),
    .in_u(tri_u), .in_v(tri_v), .in_tex(tri_tex), .in_light(tri_light),
    .out_empty(q_empty), .out_pop(q_pop), .out_data(t), .idle(setup_idle));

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
  wire [63:0] tex;
  wire [91:0] light;
  wire [3:0] level;
  assign {x0, x1, y0, y1, e_first, bias, dex, dey, area, recip, band, rband, level, lod, light, tex, tex_v, tex_u, z, rgb} = t;

  wire tile_valid, tile_ready, tile_tested, pipe_idle, walker_idle, slot_we, tile_added;
  wire [SL-1:0] slot, slot_filled, slot_added, tile_slot;
  reg  slot_free;
  wire [63:0] tile_mask;
  wire [6:0] tile_x, tile_y;
  wire [3*EW-1:0] tile_e;
  tile_walker #(.EW(EW), .DW(DW), .SL(SL)) walker (
    .clk(clk), .reset(reset), .tri_empty(q_empty), .tri_pop(q_pop),
    .x0(x0), .x1(x1), .y0(y0), .y1(y1), .e_first(e_first), .bias(bias), .dex(dex), .dey(dey),
    .tile_valid(tile_valid), .tile_ready(tile_ready), .tile_mask(tile_mask),
    .tile_x(tile_x), .tile_y(tile_y), .tile_e(tile_e),
    .tile_slot(tile_slot), .slot(slot), .slot_we(slot_we), .slot_filled(slot_filled), .slot_free(slot_free),
    .tile_added(tile_added), .slot_added(slot_added),
    .idle(walker_idle), .tile_tested(tile_tested));

  // How many tiles of each slot's triangle aren't finished. A slot is free again at 0.
  localparam TW = $clog2(WIDTH*HEIGHT/64 + 1) + 1;
  reg  [TW-1:0] tiles_of [0:(1<<SL)-1];
  wire [PIPES-1:0] gone;
  wire [PIPES*SL-1:0] gone_slot;
  integer j;
  always @(posedge clk) begin
    for (j = 0; j < (1 << SL); j = j + 1)
      if (reset) tiles_of[j] <= 0;
      else tiles_of[j] <= tiles_of[j] + {{(TW-1){1'b0}}, tile_added && slot_added == j[SL-1:0]}
                          - {{(TW-1){1'b0}}, gone[0] && gone_slot[SL-1:0] == j[SL-1:0]}
                          - {{(TW-1){1'b0}}, PIPES == 2 && gone[PIPES-1] && gone_slot[PIPES*SL-1 -: SL] == j[SL-1:0]};
    slot_free <= !reset && tiles_of[slot] == 0;     // the tiles of the last triangle that had it have long been counted
  end

  // each pipe has its own share of the memory, and reads its own textures
  wire [PIPES-1:0] p_ready, p_idle, p_swe, p_lwe, ev_ztest, ev_color, ev_merged, p_ask, p_ask_ready, p_rvalid;
  wire [PIPES*2-1:0]  ev_miss;
  wire [PIPES*32-1:0] p_ask_addr;
  wire [PIPES*56-1:0] b_solid;
  wire [PIPES*K*56-1:0] b_layers;
  // the way out is scan_out's, or map_out's if this is a shadow map
  localparam MAPS = TEXTURE != 0 && BUFFERS == 2;
  reg          map;
  always @(posedge clk) map <= MAPS && sun[21];
  wire         c_busy, c_we, c_done, m_busy, m_we, m_done;
  wire [BAW-1:0] c_raddr, c_waddr, m_raddr, m_waddr;
  wire [PIPES*32-1:0] m_depths;
  wire         s_busy = c_busy || m_busy, s_we = c_we || m_we;
  wire [BAW-1:0] s_raddr = m_busy ? m_raddr : c_raddr, s_waddr = m_we ? m_waddr : c_waddr;
  reg          front;                        // with two pictures: which is being drawn
  wire         owner = PIPES == 2 && (tile_x[0] ^ tile_y[0]);
  assign       tile_ready = p_ready[owner];
  assign       pipe_idle = &p_idle;
  genvar g, h;
  wire           i_ask, i_ask_ready, i_rvalid, store_miss;       // what the pipes ask for
  wire [31:0]    i_addr;
  wire [127:0]   i_rdata;
  generate
    if (TEXTURE != 0 && STORE_LOG != 0) begin : g_store
      texture_store #(.LOG(STORE_LOG)) store (
        .clk(clk), .reset(reset), .ask(i_ask), .ask_ready(i_ask_ready), .addr(i_addr), .out_valid(i_rvalid), .out_data(i_rdata), .ev_miss(store_miss),
        .m_ask(tex_ask), .m_ask_ready(tex_ask_ready), .m_addr(tex_addr), .m_rvalid(tex_rvalid), .m_rdata(tex_rdata));
    end else begin : g_no_store
      assign {tex_ask, tex_addr, i_ask_ready, i_rvalid, i_rdata, store_miss} = {i_ask, i_addr, tex_ask_ready, tex_rvalid, tex_rdata, 1'b0};
    end
    for (g = 0; g < PIPES; g = g + 1) begin : g_pipe
      wire            mine_valid, mine_ready, mine_quiet, idle;
      wire [63:0]     mine_mask;
      wire [6:0]      mine_x, mine_y;
      wire [3*EW-1:0] mine_e;
      wire [SL-1:0]   mine_slot;
      if (PIPES == 1) begin : g_direct
        assign mine_valid = tile_valid;
        assign p_ready[g] = mine_ready;
        assign mine_quiet = 1'b1;
        assign {mine_slot, mine_mask, mine_x, mine_y, mine_e} = {tile_slot, tile_mask, tile_x, tile_y, tile_e};
      end else begin : g_queue
        // so that one pipe's slow tile doesn't keep the other waiting
        wire full, empty;
        assign p_ready[g] = !full;
        assign mine_valid = !empty;
        sync_fifo #(.DW(SL+64+14+3*EW), .LOG(3), .ROOM(1)) tiles (
          .clk(clk), .reset(reset), .push(tile_valid && !full && owner == g[0]), .pop(mine_valid && mine_ready),
          .din({tile_slot, tile_mask, tile_x, tile_y, tile_e}), .head({mine_slot, mine_mask, mine_x, mine_y, mine_e}),
          .empty(empty), .quiet(mine_quiet), .nearly_full(full));
      end
      assign p_idle[g] = idle && mine_quiet;

      wire [BAW-1:0]  p_raddr, p_waddr;
      wire [55:0]     p_solid_d;
      wire [K*56-1:0] p_layers_d;
      pixel_pipe #(.SL(SL), .EW(EW), .DW(DW), .AW(BAW), .STRIDE(STRIDE), .PIPES(PIPES), .K(K), .MEM(MEM), .TEXTURE(TEXTURE)) pipe (
        .clk(clk), .reset(reset), .soft_on(soft_on), .coarse_log(rate_log), .light_log(light_log), .style(style[53:0]), .wide(TEXTURE != 0 && tone[0]), .squares(TEXTURE != 0 && tone[1]), .shade_clocks(shade_clocks),
        .dex(dex), .dey(dey), .area(area), .recip(recip), .band(band), .rband(rband), .z(z), .rgb(rgb),
        .u(tex_u), .v_tex(tex_v), .level(level), .lod(lod), .tex(tex), .light(light),
        .tex_base(tex_base), .tex_count_log(tex_count_log),
        .tex_ask(p_ask[g]), .tex_ask_ready(p_ask_ready[g]), .tex_addr(p_ask_addr[g*32 +: 32]), .tex_rvalid(p_rvalid[g]), .tex_rdata(i_rdata),
        .tile_valid(mine_valid), .tile_ready(mine_ready), .tile_mask(mine_mask),
        .tile_x(mine_x), .tile_y(mine_y), .tile_e(mine_e), .tile_slot(mine_slot), .tile_gone(gone[g]), .gone_slot(gone_slot[g*SL +: SL]),
        .tri_we(slot_we), .tri_slot(slot_filled), .idle(idle),
        .mem_raddr(p_raddr), .solid_q(d_solid[45:0]), .layers_q(d_layers),
        .solid_we(p_swe[g]), .solid_d(p_solid_d), .solid_only(map), .layers_we(p_lwe[g]), .layers_d(p_layers_d),
        .mem_waddr(p_waddr), .ev_ztest(ev_ztest[g]), .ev_color(ev_color[g]), .ev_merged(ev_merged[g]), .ev_miss(ev_miss[g*2 +: 2]));

      // The memory: a picture being drawn, and with two of them also one coming out.
      // Its inputs come from registers, which takes one of MEM's clocks.
      wire [55:0]     m_solid [0:BUFFERS-1];       // {how much light is the sun's, surface number, depth, rgb}
      wire [K*56-1:0] m_layers [0:BUFFERS-1];
      wire [55:0]     d_solid = m_solid[BUFFERS == 2 && front];
      wire [K*56-1:0] d_layers = m_layers[BUFFERS == 2 && front];
      assign b_solid[g*56 +: 56] = m_solid[BUFFERS == 2 && !front];
      assign b_layers[g*K*56 +: K*56] = m_layers[BUFFERS == 2 && !front];
      wire [31:0]     m_two [0:BUFFERS-1];         // for a map: the depths of two neighbours
      assign m_depths[g*32 +: 32] = m_two[BUFFERS == 2 && !front];
      for (h = 0; h < BUFFERS; h = h + 1) begin : g_picture
        reg             solid_we, layer_we;
        reg  [BAW-1:0]  waddr, raddr;
        reg  [55:0]     solid_d;
        reg  [K*56-1:0] layers_d;
        wire            drawing = BUFFERS == 1 || front == h[0], out = BUFFERS == 1 || !drawing;
        wire            wipe = state == S_CLEAR || (s_we && out);
        always @(posedge clk) begin
          solid_we <= wipe || (p_swe[g] && drawing);
          layer_we <= wipe || (p_lwe[g] && drawing);
          waddr    <= state == S_CLEAR ? clear_addr : wipe ? s_waddr : p_waddr;
          solid_d  <= wipe ? 56'd0 : p_solid_d;
          layers_d <= wipe ? {(K*56){1'b0}} : p_layers_d;
          raddr    <= out && (s_busy || BUFFERS == 2) ? s_raddr : p_raddr;
        end
        if (MAPS) begin : g_halves
          // even and odd columns apart, so that a map can read and clear two at once
          reg         both, odd1, odd2;
          reg  [55:0] q;
          wire [55:0] even_q, odd_q;
          always @(posedge clk) begin both <= m_we && out; odd1 <= raddr[0]; odd2 <= odd1; q <= odd2 ? odd_q : even_q; end
          pixel_ram #(.DW(56), .AW(BAW-1), .DEPTH(BANK/2), .DELAY(MEM-2)) even_ram (
            .clk(clk), .we(solid_we && (both || !waddr[0])), .waddr(waddr[BAW-1:1]), .wdata(solid_d), .raddr(raddr[BAW-1:1]), .rdata(even_q));
          pixel_ram #(.DW(56), .AW(BAW-1), .DEPTH(BANK/2), .DELAY(MEM-2)) odd_ram (
            .clk(clk), .we(solid_we && (both || waddr[0])), .waddr(waddr[BAW-1:1]), .wdata(solid_d), .raddr(raddr[BAW-1:1]), .rdata(odd_q));
          assign m_solid[h] = q;
          assign m_two[h] = {odd_q[45:30], even_q[45:30]};
        end else begin : g_whole
          pixel_ram #(.DW(56), .AW(BAW), .DEPTH(BANK), .DELAY(MEM-1)) solid_ram (
            .clk(clk), .we(solid_we), .waddr(waddr), .wdata(solid_d), .raddr(raddr), .rdata(m_solid[h]));
          assign m_two[h] = 32'd0;
        end
        pixel_ram #(.DW(K*56), .AW(BAW), .DEPTH(BANK), .DELAY(MEM-1)) layer_ram (
          .clk(clk), .we(layer_we), .waddr(waddr), .wdata(layers_d), .raddr(raddr), .rdata(m_layers[h]));
      end
    end
    if (PIPES == 1) begin : g_ask_direct
      assign i_ask = p_ask;
      assign i_addr = p_ask_addr;
      assign p_ask_ready = i_ask_ready;
      assign p_rvalid = i_rvalid;
    end else begin : g_ask_share
      ask_share share (
        .clk(clk), .reset(reset), .a_ask(p_ask[0]), .b_ask(p_ask[1]), .a_ready(p_ask_ready[0]), .b_ready(p_ask_ready[1]),
        .a_addr(p_ask_addr[31:0]), .b_addr(p_ask_addr[63:32]), .a_rvalid(p_rvalid[0]), .b_rvalid(p_rvalid[1]),
        .ask(i_ask), .ask_ready(i_ask_ready), .addr(i_addr), .rvalid(i_rvalid));
    end
  endgenerate

  // Everything must be quiet for a few clocks, so that the last counts get in too.
  reg  [2:0] still;
  wire       scan_start = state == S_FLUSH && (&still) && !s_busy;
  assign     frame_taken = scan_start;
  always @(posedge clk) begin
    still <= state == S_FLUSH && !scan_start ? {still[1:0], setup_idle && walker_idle && pipe_idle} : 3'd0;
    if (reset) front <= 1'b0; else if (scan_start) front <= BUFFERS == 2 && !front;
  end
  scan_out #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .STRIDE(STRIDE), .PIPES(PIPES), .BAW(BAW), .K(K), .MEM(MEM), .SHADOWS(TEXTURE), .MAP_W(MAP_W), .MAP_H(MAP_H)) scan (
    .tone(tone), .sun(sun), .sun_fresh(sun_fresh), .sun_ask(sun_ask), .sun_ask_ready(sun_ask_ready), .sun_addr(sun_addr), .sun_rvalid(sun_rvalid), .sun_rdata(sun_rdata),
    .clk(clk), .reset(reset), .start(scan_start && !map), .ink(style[110:54]), .sheet(style[140:111]), .x_first(x_first), .y_first(y_first), .hold(pix_hold), .busy(c_busy),
    .raddr(c_raddr), .solid_q(b_solid), .layers_q(b_layers),
    .we(c_we), .waddr(c_waddr), .out_valid(pix_valid), .out_addr(pix_addr),
    .out_rgb(pix_rgb), .out_back(pix_back), .done(c_done));
  assign frame_done = c_done || m_done;
  generate
    if (MAPS) begin : g_map
      map_out #(.PIPES(PIPES), .BAW(BAW), .MEM(MEM)) scan_map (
        .clk(clk), .reset(reset), .start(scan_start && map), .hold(pix_hold), .busy(m_busy), .raddr(m_raddr), .depths(m_depths), .we(m_we), .waddr(m_waddr),
        .out_valid(map_valid), .out_start(map_start), .out_row(map_row), .out_last(map_last), .out_data(map_data), .done(m_done));
    end else begin : g_no_map
      assign {m_busy, m_we, m_done, m_raddr, m_waddr, map_valid, map_start, map_last, map_row, map_data} = 0;
    end
  endgenerate

  // counts from every pipe, a clock later
  reg [31:0] c_triangles, c_tiles, c_ztests, c_colors, c_solid, c_layers, c_merged, c_misses, c_clocks;
  always @(posedge clk) if (scan_start) begin
    n_triangles <= c_triangles;
    n_tiles <= c_tiles;
    n_ztests <= c_ztests;
    n_colors <= c_colors;
    n_solid <= c_solid;
    n_layers <= c_layers;
    n_merged <= c_merged;
    n_misses <= c_misses;
    n_clocks <= c_clocks;
  end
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
    m_miss <= TEXTURE != 0 && STORE_LOG != 0 ? {2'd0, store_miss} : miss_sum;        // blocks read from memory
  end

  reg starts, taken;
  reg fresh_frame;   // the next triangle starts the counts again
  wire take = tri_valid && tri_ready;
  always @(posedge clk)
    if (reset) begin
      state <= S_CLEAR; clear_addr <= 0; fresh_frame <= 1'b1; starts <= 1'b0; taken <= 1'b0;
      c_triangles <= 0; c_tiles <= 0; c_ztests <= 0; c_colors <= 0;
      c_solid <= 0; c_layers <= 0; c_merged <= 0; c_misses <= 0; c_clocks <= 0;
    end else begin
      case (state)
        S_CLEAR: begin
          clear_addr <= clear_addr + 1'b1;
          if (clear_addr == LAST[BAW-1:0]) state <= S_DRAW;
        end
        S_DRAW:  if (end_frame) state <= S_FLUSH;
        S_FLUSH: if (scan_start) begin state <= BUFFERS == 2 ? S_DRAW : S_SCAN; fresh_frame <= 1'b1; end
        default: if (frame_done) state <= S_DRAW;
      endcase
      if (fresh_frame && (take || end_frame)) begin
        fresh_frame <= 1'b0;
      end
      // these start again a clock later, long before there is anything to count
      starts <= fresh_frame && (take || end_frame); taken <= take;
      c_triangles <= (starts ? 32'd0 : c_triangles) + {31'd0, taken};
      if (starts) begin
        c_clocks <= 32'd2;                      // this one and the one before
        c_tiles <= 0; c_ztests <= 0; c_colors <= 0;
        c_solid <= 0; c_layers <= 0; c_merged <= 0; c_misses <= 0;
      end else begin
        if (!fresh_frame && (state == S_DRAW || state == S_FLUSH)) c_clocks <= c_clocks + 32'd1;  // drawing only
        c_tiles     <= c_tiles     + {31'd0, tile_tested};
        c_ztests    <= c_ztests    + {30'd0, m_ztest};
        c_colors    <= c_colors    + {30'd0, m_color};
        c_solid     <= c_solid     + {30'd0, m_solid};
        c_layers    <= c_layers    + {30'd0, m_layer};
        c_merged   <= c_merged   + {30'd0, m_merged};
        c_misses    <= c_misses    + {29'd0, m_miss};
      end
    end
endmodule
