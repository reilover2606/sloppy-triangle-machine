// The sloppy triangle machine with outside memory: any picture up to 1024x1024
// with the same small memory on the chip.
//
//   triangles in memory -> record_reader -> sorter -> for each 64x64 square, a list of addresses, in memory
//   lists -> square_reader -> record_reader -> sloppy_machine (one square)
//         -> pixel_writer -> picture in memory
//
// Depth and see-through layers never leave the chip; only triangles and finished
// pixels do.
//
// How to use it: put triangles in memory, 32 bytes each: x and y of the corners
// (three of 16 bits, a first), then the colors (blue of a first, 9 bytes), then
// the depths (three of 16 bits, a first), then zeros. With textures they are 64
// bytes: the same 32, then u and v of the corners (three of 16 bits each, a first),
// then which texture to use and how (7 bytes, or zeros for the frame's), then zeros.
// See texture_unit for that, and for how textures are stored. Hand over draws while
// ready_for_frame is high, then raise end_frame for one clock. frame_done is high
// for one clock once the whole picture is in memory. Settings and addresses must
// not change in between, and neither must the triangles: they are read again to draw them.
module tiled_machine #(
  parameter WIDTH  = 360,    // both must be multiples of 8, at most 1024
  parameter HEIGHT = 240,
  parameter K      = 2,      // see-through layers kept per pixel
  parameter TEXTURE = 0,     // 1 to multiply colors by textures
  parameter PIPES  = 1,      // pixels per clock, 1 or 2
  parameter RECIPES = 0, parameter COOKS_LOG = 3, parameter TICKETS_LOG = 13,     // see recipe_desk
  parameter STORE_LOG = 11,  // texture blocks kept: 11 is 128 KB, 0 for none. See texture_store
  parameter CHUNKS = 65536   // memory for sorted triangles, in chunks of 16 with 4 bytes each, at most 2^18
) (
  input              clk, reset,
  // settings: see sloppy_machine
  input      [6:0]   budget,
  input              use_lod, use_coarse, use_soft, use_coarse_light,
  input      [152:0]  style,
  input      [377:0] sun,              // shadows, only with textures: see control
  input      [22:0]  tone,             // colors, the same
  input      [7:0]   shade_clocks,
  input      [15:0]  obj_err0, obj_err1, obj_err2,
  input      [15:0]  obj_focal_scale,
  input      [19:0]  obj_distance,
  output     [1:0]   obj_level,
  // where things go in memory, multiples of 4096
  input      [31:0]  sort_base,        // CHUNKS * 64 bytes
  input      [31:0]  picture_base,     // whole 64x64 squares, 4 bytes per pixel
  // textures, not used if TEXTURE is 0. Reset the machine after changing them.
  input      [31:0]  tex_base,
  input      [1:0]   tex_count_log,
  // draws
  input              draw_valid,
  output             draw_ready,
  input      [31:0]  draw_addr,        // a multiple of 32, or 64 with textures
  input      [23:0]  draw_count,
  input              end_frame,
  output             ready_for_frame,
  output reg         frame_done,
  output             out_of_room,      // sorted triangles didn't fit; some are missing
  // AXI4 memory port, 128 bits. Bursts are INCR, 16 bytes a beat, one ID.
  output             arvalid,
  input              arready,
  output     [31:0]  araddr,
  output     [7:0]   arlen,
  input              rvalid,
  output             rready,
  input      [127:0] rdata,
  output             awvalid,
  input              awready,
  output     [31:0]  awaddr,
  output     [7:0]   awlen,
  output             wvalid,
  input              wready,
  output     [127:0] wdata,
  output             wlast,
  input              bvalid,
  output             bready,
  // counts since the frame began
  output reg [31:0]  n_triangles, n_copies, n_tiles, n_ztests, n_colors,
                     n_solid, n_layers, n_merged, n_misses, n_sort_clocks, n_clocks
);
  localparam COLS = (WIDTH + 63) / 64, ROWS = (HEIGHT + 63) / 64, SLOG = 8;
  localparam SIZE_LOG = TEXTURE != 0 ? 6 : 5, BEATS = 1 << (SIZE_LOG - 4), RW = 8 << SIZE_LOG;
  localparam [31:0] XLAST = WIDTH - 1, YLAST = HEIGHT - 1, CLAST = COLS - 1, RLAST = ROWS - 1;

  // emptying the table after reset, sorting, waiting for the last writes, drawing
  localparam S_CLEAR = 2'd0, S_SORT = 2'd1, S_SETTLE = 2'd2, S_DRAW = 2'd3;
  reg [1:0] state;
  reg       ending;                    // no more draws are coming
  assign ready_for_frame = state == S_SORT && !ending;
  wire      sorting = state == S_SORT;

  reg soft_on;
  always @(posedge clk) soft_on <= use_soft && budget != 0;

  // ------------------------------------------------------------ memory, shared
  // Sorting and drawing take turns, so the two halves of the port need no referee.
  wire         l_ask, q_ask, ask_ready, rec_valid, s_ready, q_ready, r_quiet;
  wire [31:0]  l_addr, q_addr;
  wire [4:0]   l_count;
  wire [31:0]  rec_addr, chunk_addr;
  wire         chunk_ask, chunk_ready, chunk_rvalid;
  wire [RW-1:0] rec;
  wire         r_arvalid, r_arready, r_rvalid, tex_ask, tex_ask_ready, tex_rvalid;
  wire [31:0]  r_araddr, tex_addr, sun_addr;
  wire         sun_ask, sun_ask_ready, sun_rvalid;
  reg          q_start;
  wire [7:0]   r_arlen;
  // whole blocks together: addresses, the shadow map and textures. Then those and the triangles
  wire         b_ask, b_ready, b_rvalid, t_ask, t_ready, t_rvalid;
  wire [31:0]  b_addr, t_addr;
  generate
    if (TEXTURE != 0) begin : g_share
      ask_share blocks (
        .clk(clk), .reset(reset), .a_ask(sun_ask), .b_ask(tex_ask), .a_ready(sun_ask_ready), .b_ready(tex_ask_ready),
        .a_addr(sun_addr), .b_addr(tex_addr), .a_rvalid(sun_rvalid), .b_rvalid(tex_rvalid),
        .ask(t_ask), .ask_ready(t_ready), .addr(t_addr), .rvalid(t_rvalid));
    end else begin : g_alone
      assign {t_ask, t_addr, tex_ask_ready, tex_rvalid, sun_ask_ready, sun_rvalid} = 37'd0;
    end
  endgenerate
  ask_share lists_first (
    .clk(clk), .reset(reset), .a_ask(chunk_ask), .b_ask(t_ask), .a_ready(chunk_ready), .b_ready(t_ready),
    .a_addr(chunk_addr), .b_addr(t_addr), .a_rvalid(chunk_rvalid), .b_rvalid(t_rvalid),
    .ask(b_ask), .ask_ready(b_ready), .addr(b_addr), .rvalid(b_rvalid));
  read_share share (
    .clk(clk), .reset(reset), .a_valid(b_ask), .a_ready(b_ready), .a_addr(b_addr), .a_len(8'd3),
    .a_rvalid(b_rvalid), .b_valid(r_arvalid), .b_ready(r_arready), .b_addr(r_araddr), .b_len(r_arlen),
    .b_rvalid(r_rvalid), .arvalid(arvalid), .arready(arready), .araddr(araddr), .arlen(arlen), .rvalid(rvalid));
  record_reader #(.BEATS(BEATS)) reader (
    .clk(clk), .reset(reset), .ask_valid(sorting ? l_ask : q_ask), .ask_ready(ask_ready),
    .ask_addr(sorting ? l_addr : q_addr), .ask_count(sorting ? l_count : 5'd1), .brief(sorting),       // where the corners are is all the sorter needs
    .rec_valid(rec_valid), .rec_ready(sorting ? s_ready : q_ready), .rec(rec), .rec_addr(rec_addr), .quiet(r_quiet),
    .arvalid(r_arvalid), .arready(r_arready), .araddr(r_araddr), .arlen(r_arlen),
    .rvalid(r_rvalid), .rready(rready), .rdata(rdata));

  wire         s_apush, s_dpush, s_last, p_apush, p_dpush, p_last, w_hold, w_quiet;
  wire [31:0]  s_addr, p_addr;
  wire [127:0] s_data, p_data;
  burst_writer writer (
    .clk(clk), .reset(reset),
    .addr_push(s_apush || p_apush), .addr(s_apush ? s_addr : p_addr), .len(s_apush ? 8'd3 : 8'd15),
    .data_push(s_dpush || p_dpush), .data(s_dpush ? s_data : p_data), .data_last(s_dpush ? s_last : p_last),
    .hold(w_hold), .quiet(w_quiet),
    .awvalid(awvalid), .awready(awready), .awaddr(awaddr), .awlen(awlen),
    .wvalid(wvalid), .wready(wready), .wdata(wdata), .wlast(wlast), .bvalid(bvalid), .bready(bready));

  // --------------------------------------------------------------------- sort
  wire l_idle, s_idle, draw_ok;
  assign draw_ready = ready_for_frame && draw_ok;
  list_reader #(.SIZE_LOG(SIZE_LOG)) lists (
    .clk(clk), .reset(reset), .draw_valid(draw_valid && ready_for_frame), .draw_ready(draw_ok),
    .draw_addr(draw_addr), .draw_count(draw_count),
    .ask_valid(l_ask), .ask_ready(sorting && ask_ready), .ask_addr(l_addr), .ask_count(l_count), .idle(l_idle));

  reg         t_start;
  reg  [SLOG-1:0] clear_at;
  reg  [39:0] tab_q;
  reg  [39:0] table_mem [0:(1<<SLOG)-1];
  wire [SLOG-1:0] s_raddr, s_waddr, q_raddr;
  wire [SLOG+1:0] look_at;
  wire [127:0] look_q;
  wire        s_we, q_we, ev_copy;
  wire [39:0] s_d;
  wire [SLOG-1:0] tab_raddr = sorting ? s_raddr : q_raddr;
  always @(posedge clk) begin
    tab_q <= table_mem[tab_raddr];
    if (state == S_CLEAR || s_we || q_we)
      table_mem[state == S_CLEAR ? clear_at : s_we ? s_waddr : q_raddr] <= s_we ? s_d : 40'd0;
  end
  sorter #(.COLS(COLS), .ROWS(ROWS), .SLOG(SLOG), .SIZE_LOG(SIZE_LOG), .CHUNKS(CHUNKS)) sort (
    .clk(clk), .reset(reset), .start(t_start), .soft_on(soft_on), .budget(budget), .sway(style[152:141]),
    .x_last(XLAST[9:0]), .y_last(YLAST[9:0]), .base(sort_base),
    .rec_valid(rec_valid && sorting), .rec_ready(s_ready), .rec_x(rec[47:0]), .rec_y(rec[95:48]), .rec_addr(rec_addr), .idle(s_idle),
    .out_of_room(out_of_room), .ev_copy(ev_copy),
    .tab_raddr(s_raddr), .tab_q(tab_q), .tab_we(s_we), .tab_waddr(s_waddr), .tab_d(s_d),
    .look(!sorting), .look_at(look_at), .look_q(look_q),
    .addr_push(s_apush), .addr(s_addr), .data_push(s_dpush), .data(s_data), .data_last(s_last), .hold(w_hold));

  // --------------------------------------------------------------------- draw
  wire         q_valid, q_take, q_tri, q_last;
  wire [255:0] q_uv;
  generate
    if (TEXTURE != 0) begin : g_uv
      assign q_uv = rec[511:256];
    end else begin : g_no_uv
      assign q_uv = 256'd0;
    end
  endgenerate
  square_reader #(.SQUARES(COLS*ROWS), .SLOG(SLOG), .SIZE_LOG(SIZE_LOG)) squares (
    .clk(clk), .reset(reset), .start(q_start), .base(sort_base),
    .tab_raddr(q_raddr), .tab_q(tab_q), .tab_we(q_we), .look_at(look_at), .look_q(look_q),
    .chunk_ask(chunk_ask), .chunk_ready(chunk_ready), .chunk_addr(chunk_addr), .chunk_rvalid(chunk_rvalid), .rdata(rdata),
    .ask_valid(q_ask), .ask_ready(!sorting && ask_ready), .ask_addr(q_addr),
    .rec_valid(rec_valid && !sorting), .rec_ready(q_ready),
    .out_valid(q_valid), .out_ready(q_take), .out_triangle(q_tri), .out_last(q_last));

  // the square being drawn, and the one coming out
  reg  [3:0]  col, row, out_col, out_row;
  wire [9:0]  x_far = {col, 6'd63}, y_far = {row, 6'd63};
  wire        m_ready, m_tri_ready, m_taken, m_done;
  wire [PIPES-1:0]    m_valid;
  wire [PIPES*20-1:0] m_addr;
  wire [PIPES*24-1:0] m_rgb;
  wire [PIPES*9-1:0]  m_back;
  wire         d_valid, d_start, d_last;         // a shadow map's depths
  wire [5:0]   d_row;
  wire [127:0] d_data;
  wire [31:0] m_tiles, m_ztests, m_colors, m_solid, m_layers, m_merged, m_misses;
  assign q_take = q_tri ? m_tri_ready : m_ready;
  sloppy_machine #(.WIDTH(64), .HEIGHT(64), .K(K), .TEXTURE(TEXTURE), .PIPES(PIPES), .BUFFERS(2), .STORE_LOG(STORE_LOG), .RECIPES(RECIPES), .COOKS_LOG(COOKS_LOG), .TICKETS_LOG(TICKETS_LOG), .MAP_W(WIDTH), .MAP_H(HEIGHT)) machine (
    .tone(tone), .sun(sun), .sun_fresh(q_start), .sun_ask(sun_ask), .sun_ask_ready(sun_ask_ready), .sun_addr(sun_addr), .sun_rvalid(sun_rvalid), .sun_rdata(rdata),
    .clk(clk), .reset(reset), .budget(budget), .use_lod(use_lod), .use_coarse(use_coarse), .use_soft(use_soft), .use_coarse_light(use_coarse_light),
    .style(style),
    .shade_clocks(shade_clocks), .obj_err0(obj_err0), .obj_err1(obj_err1), .obj_err2(obj_err2),
    .obj_focal_scale(obj_focal_scale), .obj_distance(obj_distance), .obj_level(obj_level),
    .x_first({col, 6'd0}), .x_last(x_far > XLAST[9:0] ? XLAST[9:0] : x_far),
    .y_first({row, 6'd0}), .y_last(y_far > YLAST[9:0] ? YLAST[9:0] : y_far),
    .tri_valid(q_valid && q_tri), .tri_ready(m_tri_ready),
    .tri_x(rec[47:0]), .tri_y(rec[95:48]), .tri_rgb(rec[167:96]), .tri_z(rec[215:168]),
    .tri_u(q_uv[47:0]), .tri_v(q_uv[95:48]), .tri_tex(q_uv[159:96]),
    .tri_light({q_uv[253:224], q_uv[221:192], q_uv[191:160]}), .tex_base(tex_base), .tex_count_log(tex_count_log),
    .tex_ask(tex_ask), .tex_ask_ready(tex_ask_ready), .tex_addr(tex_addr), .tex_rvalid(tex_rvalid), .tex_rdata(rdata),
    .end_frame(q_valid && q_take && q_last), .ready_for_frame(m_ready),
    .pix_hold(w_hold), .pix_valid(m_valid), .pix_addr(m_addr), .pix_rgb(m_rgb), .pix_back(m_back),
    .map_valid(d_valid), .map_start(d_start), .map_row(d_row), .map_last(d_last), .map_data(d_data),
    .frame_taken(m_taken), .frame_done(m_done), .n_triangles(), .n_tiles(m_tiles), .n_ztests(m_ztests), .n_colors(m_colors),
    .n_solid(m_solid), .n_layers(m_layers), .n_merged(m_merged), .n_misses(m_misses), .n_clocks());

  wire p_idle;
  pixel_writer #(.COLS(COLS), .PIPES(PIPES)) pixels (
    .clk(clk), .reset(reset), .base(picture_base), .col(out_col), .row(out_row),
    .pix_valid(m_valid), .pix_addr(m_addr[11:0]), .pix_rgb(m_rgb), .pix_back(m_back), .idle(p_idle),
    .map_valid(d_valid), .map_start(d_start), .map_row(d_row), .map_last(d_last), .map_data(d_data),
    .addr_push(p_apush), .addr(p_addr), .data_push(p_dpush), .data(p_data), .data_last(p_last));

  // ------------------------------------------------------------ taking turns
  reg  drawn;                          // every square is done; its last pixels may not be
  reg  fresh_frame, sort_done, all_done;
  reg  take_rec;
  always @(posedge clk) take_rec <= sorting && rec_valid && s_ready;
  wire begins   = fresh_frame && ((draw_valid && draw_ready) || (end_frame && ready_for_frame));
  always @(posedge clk) begin
    t_start <= 1'b0; q_start <= 1'b0; frame_done <= 1'b0;
    sort_done <= sorting && ending && l_idle && r_quiet && s_idle;
    all_done  <= drawn && p_idle && w_quiet;
    if (reset) begin
      state <= S_CLEAR; clear_at <= 0; ending <= 1'b0; drawn <= 1'b0; fresh_frame <= 1'b1;
      sort_done <= 1'b0; all_done <= 1'b0; col <= 4'd0; row <= 4'd0; out_col <= 4'd0; out_row <= 4'd0;
    end else case (state)
      S_CLEAR: begin
        clear_at <= clear_at + 1'b1;
        if (&clear_at) begin state <= S_SORT; t_start <= 1'b1; end
      end
      S_SORT: begin
        if (end_frame && ready_for_frame) ending <= 1'b1;
        if (begins) fresh_frame <= 1'b0;
        if (sort_done) state <= S_SETTLE;
      end
      S_SETTLE: if (w_quiet) begin
        state <= S_DRAW; q_start <= 1'b1; col <= 4'd0; row <= 4'd0; out_col <= 4'd0; out_row <= 4'd0; drawn <= 1'b0;
      end
      default: begin
        if (m_taken) begin
          col <= col == CLAST[3:0] ? 4'd0 : col + 4'd1;
          if (col == CLAST[3:0]) row <= row + 4'd1;
        end
        if (m_done) begin
          out_col <= out_col == CLAST[3:0] ? 4'd0 : out_col + 4'd1;
          if (out_col == CLAST[3:0]) begin
            out_row <= out_row + 4'd1;
            if (out_row == RLAST[3:0]) drawn <= 1'b1;
          end
        end
        if (all_done) begin
          state <= S_SORT; t_start <= 1'b1; frame_done <= 1'b1;
          ending <= 1'b0; drawn <= 1'b0; all_done <= 1'b0; fresh_frame <= 1'b1;
        end
      end
    endcase
  end

  always @(posedge clk)
    if (reset || begins) begin
      n_triangles <= 0; n_copies <= 0; n_tiles <= 0; n_ztests <= 0; n_colors <= 0;
      n_solid <= 0; n_layers <= 0; n_merged <= 0; n_misses <= 0; n_sort_clocks <= 0; n_clocks <= 0;
    end else if (!fresh_frame) begin
      n_triangles <= n_triangles + {31'd0, take_rec};
      n_copies    <= n_copies    + {31'd0, ev_copy};
      n_clocks    <= n_clocks    + 32'd1;
      if (state != S_DRAW) n_sort_clocks <= n_sort_clocks + 32'd1;
      if (m_done) begin
        n_tiles  <= n_tiles  + m_tiles;  n_ztests <= n_ztests + m_ztests; n_colors <= n_colors + m_colors;
        n_solid  <= n_solid  + m_solid;  n_layers <= n_layers + m_layers; n_merged <= n_merged + m_merged;
        n_misses <= n_misses + m_misses;
      end
    end
endmodule
