// Works through a tile's covered pixels, one per clock:
//
//   pick a pixel -> its edge values -> blending weights and coverage
//     -> depth and color -> depth test against memory -> queue
//     -> color (new or reused) -> light -> layers -> write
//
// Everything before the queue never stops once a pixel is in it. Only the color
// step waits, for as long as a color takes, and when the queue is nearly full no
// new pixels are picked.
//
// With coarser shading, the first visible pixel of each 2x2 or 4x4 block
// calculates a color and the rest of the block reuses it.
module pixel_pipe #(
  parameter EW = 36, parameter DW = 21, parameter AW = 17,
  parameter WIDTH = 360, parameter K = 2,
  parameter TEXTURE = 0,
  parameter MEM = 4                     // clocks from mem_raddr to solid_q and layers_q
) (
  input                  clk, reset,
  input                  soft_on,
  input  [1:0]           coarse_log,    // 0: 1x1, 1: 2x2, 2: 4x4
  input  [1:0]           light_log,     // the same for light, and 3: 8x8
  input  [7:0]           shade_clocks,  // clocks one color takes, at least 1
  // triangle, constant while the pipe is busy
  input  [3*DW-1:0]      dex, dey,
  input  [EW-1:0]        area,
  input  [40:0]          recip,
  input  [71:0]          band,
  input  [98:0]          rband,
  input  [47:0]          z,
  input  [71:0]          rgb,
  input  [95:0]          u, v_tex,      // times z, for perspective
  input  [3:0]           level,         // without perspective
  input  signed [11:0]   lod,           // with: see triangle_setup
  input  [39:0]          tex,           // which texture, and how: see texture_unit
  input  [67:0]          light,         // light map: see light_unit
  // textures: see texture_unit. Only used if TEXTURE is 1.
  input  [31:0]          tex_base,
  input  [1:0]           tex_count_log,
  output                 tex_ask,
  input                  tex_ask_ready,
  output [31:0]          tex_addr,
  input                  tex_rvalid,
  input  [127:0]         tex_rdata,
  // tiles in
  input                  tile_valid,
  output                 tile_ready,
  input  [63:0]          tile_mask,
  input  [6:0]           tile_x, tile_y,
  input  [3*EW-1:0]      tile_e,
  output                 idle,
  // memory
  output [AW-1:0]        mem_raddr,
  input  [39:0]          solid_q,       // {z, rgb}
  input  [K*48-1:0]      layers_q,
  output                 solid_we,
  output [39:0]          solid_d,
  output                 layers_we,
  output [K*48-1:0]      layers_d,
  output [AW-1:0]        mem_waddr,
  // events to count
  output reg             ev_ztest, ev_color,
  output                 ev_merged,
  output [1:0]           ev_miss
);
  integer i;
  genvar  k;
  wire    hold;      // the queue is nearly full
  wire    perspective = tex[32], see_through = tex[33], fine = tex[34];
  wire [1:0] rate_log = fine ? 2'd0 : coarse_log;

  // --------------------------------------------- pick: a tile, a row, a pixel
  reg            t_valid, t_first;
  reg [63:0]     t_mask;
  reg [7:0]      t_rows;       // rows with pixels still to do
  reg [7:0]      t_single;     // rows with just one
  reg [6:0]      t_x, t_y;
  reg [3*EW-1:0] t_e;
  assign tile_ready = !t_valid;
  reg [2:0] t_row;
  always @* begin
    t_row = 3'd0;
    for (i = 7; i >= 0; i = i - 1) if (t_rows[i]) t_row = i[2:0];
  end
  wire [7:0] t_rest = t_rows & (t_rows - 8'd1);

  reg            r_valid, r_first;
  reg [7:0]      r_bits;       // pixels still to do in this row
  reg            r_single;     // just one
  reg [2:0]      r_row;
  reg [6:0]      r_x, r_y;
  reg [3*EW-1:0] r_e;
  reg [2:0] r_col;
  always @* begin
    r_col = 3'd0;
    for (i = 7; i >= 0; i = i - 1) if (r_bits[i]) r_col = i[2:0];
  end
  wire [7:0] r_rest = r_bits & (r_bits - 8'd1);
  wire       pick   = r_valid && !hold;
  wire       r_free = !r_valid || (pick && r_single);
  function one(input [7:0] bits);
    one = bits != 0 && (bits & (bits - 8'd1)) == 0;
  endfunction

  always @(posedge clk) begin
    if (tile_ready) begin
      t_mask <= tile_mask; t_x <= tile_x; t_y <= tile_y; t_e <= tile_e;
      for (i = 0; i < 8; i = i + 1) begin
        t_rows[i] <= tile_mask[i*8 +: 8] != 0; t_single[i] <= one(tile_mask[i*8 +: 8]);
      end
    end else if (r_free) t_rows <= t_rest;
    if (r_free) begin
      r_bits <= t_mask[t_row*8 +: 8]; r_single <= t_single[t_row]; r_row <= t_row; r_x <= t_x; r_y <= t_y; r_e <= t_e;
    end else if (pick) begin r_bits <= r_rest; r_single <= one(r_rest); end
    if (tile_ready) t_first <= 1'b1; else if (r_free) t_first <= 1'b0;
    if (r_free) r_first <= t_first; else if (pick) r_first <= 1'b0;
    if (reset) begin
      t_valid <= 1'b0; r_valid <= 1'b0;
    end else begin
      if (tile_ready) t_valid <= tile_valid; else if (r_free && t_rest == 0) t_valid <= 1'b0;
      if (r_free) r_valid <= t_valid;
    end
  end

  // the chosen pixel. Choosing it takes most of a clock, so the sums start afresh.
  reg            p_valid, p_first;
  reg [2:0]      p_row, p_col;
  reg [6:0]      p_x, p_y;
  reg [3*EW-1:0] p_e;
  always @(posedge clk) begin
    p_valid <= !reset && pick;
    p_first <= r_first; p_row <= r_row; p_col <= r_col; p_x <= r_x; p_y <= r_y; p_e <= r_e;
  end

  // ------------------------------------------------ stages 1 to TEST, no stops
  localparam TEST = 17;
  reg [TEST:1] v;
  always @(posedge clk) v <= reset ? {TEST{1'b0}} : {v[TEST-1:1], p_valid};

  // 1 to 3: edge values, by adding up the wanted powers of two
  wire [3*EW-1:0] edge3;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_e
      wire signed [EW-1:0] dx = {{(EW-DW){dex[k*DW+DW-1]}}, dex[k*DW +: DW]};
      wire signed [EW-1:0] dy = {{(EW-DW){dey[k*DW+DW-1]}}, dey[k*DW +: DW]};
      reg signed [EW-1:0] a1, b1, c1, d1, ab2, cd2, e;
      always @(posedge clk) begin
        a1 <= p_e[k*EW +: EW] + (p_col[0] ? dx : {EW{1'b0}});
        b1 <= (p_col[1] ? dx <<< 1 : {EW{1'b0}}) + (p_col[2] ? dx <<< 2 : {EW{1'b0}});
        c1 <= (p_row[0] ? dy : {EW{1'b0}}) + (p_row[1] ? dy <<< 1 : {EW{1'b0}});
        d1 <= p_row[2] ? dy <<< 2 : {EW{1'b0}};
        ab2 <= a1 + b1; cd2 <= c1 + d1;
        e   <= ab2 + cd2;
      end
      assign edge3[k*EW +: EW] = e;
    end
  endgenerate

  // 4 to 9: two of the corner shares. 10 to 12: the third, so they add up to 1.
  wire [16:0] wa9, wb9;
  edge_share #(.EW(EW)) share_a (.clk(clk), .e(edge3[1*EW +: EW]), .whole(area), .recip(recip), .share(wa9));
  edge_share #(.EW(EW)) share_b (.clk(clk), .e(edge3[2*EW +: EW]), .whole(area), .recip(recip), .share(wb9));
  reg [16:0] wa10, wb10, left10, wa11, wb11, left11, wa12, wb12, wc12;
  always @(posedge clk) begin
    wa10 <= wa9;  wb10 <= wb9; left10 <= 17'd65536 - wa9;
    wa11 <= wa10; wb11 <= wb10 > left10 ? left10 : wb10; left11 <= left10;
    wa12 <= wa11; wb12 <= wb11; wc12 <= left11 - wb11;
  end

  // 13 to 16: depth and color
  wire [31:0] z16_full;                 // 16 of these are a fraction
  wire [15:0] z16 = z16_full[31:16];
  wire [23:0] rgb16;
  mix3 #(.N(16)) mix_z (.clk(clk), .a(z[15:0]), .b(z[31:16]), .c(z[47:32]),
                        .wa(wa12), .wb(wb12), .wc(wc12), .value(z16_full));
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_mix
      wire [15:0] fraction;
      mix3 #(.N(8)) mix_c (.clk(clk), .a(rgb[k*8 +: 8]), .b(rgb[24+k*8 +: 8]), .c(rgb[48+k*8 +: 8]),
                           .wa(wa12), .wb(wb12), .wc(wc12), .value({rgb16[k*8 +: 8], fraction}));
    end
  endgenerate

  // 4 to 13: coverage, the three edges' shares multiplied together
  wire [8:0] c0, c1, c2;
  edge_ramp #(.EW(EW)) ramp0 (.clk(clk), .e(edge3[0*EW +: EW]), .width(band[23:0]),  .recip(rband[32:0]),  .amount(c0));
  edge_ramp #(.EW(EW)) ramp1 (.clk(clk), .e(edge3[1*EW +: EW]), .width(band[47:24]), .recip(rband[65:33]), .amount(c1));
  edge_ramp #(.EW(EW)) ramp2 (.clk(clk), .e(edge3[2*EW +: EW]), .width(band[71:48]), .recip(rband[98:66]), .amount(c2));
  reg [17:0] c01_10;
  reg [8:0]  c2_10, cov12;
  reg [26:0] c_all11;
  reg [9:0]  cov13;           // {opaque, coverage}; an opaque pixel's coverage isn't used
  always @(posedge clk) begin
    c01_10  <= {9'd0, c0} * {9'd0, c1}; c2_10 <= c2;
    c_all11 <= {9'd0, c01_10} * {18'd0, c2_10};
    cov12   <= soft_on ? c_all11[24:16] : 9'd256;
    cov13   <= {cov12 >= 9'd255, cov12};
  end
  wire       opaque16;
  wire [8:0] cov16;
  delay #(.DW(10), .N(3)) hold_cov (.clk(clk), .d(cov13), .q({opaque16, cov16}));

  // 1 to 2: where the pixel is in memory. Reading is timed to finish at 16.
  reg  [9:0]    x1;
  reg  [31:0]   line1, addr2;
  wire [AW-1:0] addr16;
  always @(posedge clk) begin
    line1 <= {22'd0, p_y, p_row} * WIDTH; x1 <= {p_x, p_col};
    addr2 <= line1 + {22'd0, x1};
  end
  delay #(.DW(AW), .N(14-MEM)) hold_raddr (.clk(clk), .d(addr2[AW-1:0]), .q(mem_raddr));
  delay #(.DW(AW), .N(MEM)) hold_addr (.clk(clk), .d(mem_raddr), .q(addr16));

  // which block of the tile the pixel is in, and whether it's the tile's first
  wire [3:0] block  = rate_log[1] ? {2'd0, p_row[2], p_col[2]} : {p_row[2:1], p_col[2:1]};
  wire [3:0] block16;
  wire [5:0] at16;           // and where in the tile
  wire       first16;
  delay #(.DW(11), .N(16)) hold_block (.clk(clk), .d({p_row, p_col, p_first, block}), .q({at16, first16, block16}));

  // 17: the depth test
  reg            visible, new_tile, opaque17;
  reg [3:0]      block17;
  reg [5:0]      at17;
  reg [AW-1:0]   addr17;
  reg [15:0]     z17, solid_z17;
  reg [7:0]      cov17;
  reg [23:0]     rgb17;
  reg [K*48-1:0] layers17;
  always @(posedge clk) begin
    visible  <= !reset && v[16] && cov16 != 0 && z16 > solid_q[39:24];
    ev_ztest <= v[16] && cov16 != 0;
    // if a tile's first pixel is hidden, the next visible one is its first
    if (reset) new_tile <= 1'b1;
    else if (v[16] && first16) new_tile <= 1'b1;
    else if (visible) new_tile <= 1'b0;
    block17 <= block16; at17 <= at16; addr17 <= addr16; z17 <= z16; solid_z17 <= solid_q[39:24];
    cov17 <= cov16[7:0]; opaque17 <= opaque16; rgb17 <= rgb16; layers17 <= layers_q;
  end

  // ------------------------------------------------------------ queue and color
  localparam PW = 1+4+AW+16+16+8+K*48;       // what a pixel carries besides its color
  wire            n_empty, n_quiet, n_take, n_new;
  wire [23:0]     n_rgb;
  wire [35:0]     n_uv;                      // place on the texture, and level
  wire [3:0]      n_level;                   // no smaller than the texture gets
  wire            uv_empty;
  wire [PW-1:0]   n_data;
  wire [5:0]      n_at;
  wire            q_valid, q_quiet, q_pop;
  wire            q_opaque, q_fresh, q_hole, q_glow;
  wire [23:0]     q_light;
  wire [3:0]      q_block;
  wire [AW-1:0]   q_addr;
  wire [15:0]     q_z, q_solid_z;
  wire [7:0]      q_cov;
  wire [23:0]     q_rgb;
  wire [K*48-1:0] q_layers;
  // up to 19 more pixels can arrive after hold goes high
  sync_fifo #(.DW(6+1+24+PW), .LOG(5), .ROOM(20)) queue (
    .clk(clk), .reset(reset), .push(visible), .pop(n_take),
    .din({at17, new_tile, rgb17, opaque17, block17, addr17, z17, solid_z17, cov17, layers17}),
    .head({n_at, n_new, n_rgb, n_data}),
    .empty(n_empty), .quiet(n_quiet), .nearly_full(hold));

  // The place on the texture has a queue of its own, in step with that one. It comes
  // straight from the blend, or with perspective a division later. Meanwhile the
  // pixel waits, but the memory of the pixels behind it is already being read.
  generate
    if (TEXTURE != 0) begin : g_uv
      wire [31:0] u_low16, u_high16, v_low16, v_high16;
      mix3 #(.N(16)) mix_ul (.clk(clk), .a(u[15:0]), .b(u[47:32]), .c(u[79:64]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(u_low16));
      mix3 #(.N(16)) mix_uh (.clk(clk), .a(u[31:16]), .b(u[63:48]), .c(u[95:80]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(u_high16));
      mix3 #(.N(16)) mix_vl (.clk(clk), .a(v_tex[15:0]), .b(v_tex[47:32]), .c(v_tex[79:64]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(v_low16));
      mix3 #(.N(16)) mix_vh (.clk(clk), .a(v_tex[31:16]), .b(v_tex[63:48]), .c(v_tex[95:80]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(v_high16));
      reg  [47:0] u17, v17;
      reg  [31:0] d17;
      wire        divided;
      wire [15:0] u33, v33;
      always @(posedge clk) begin
        u17 <= {u_high16, 16'd0} + {16'd0, u_low16}; v17 <= {v_high16, 16'd0} + {16'd0, v_low16}; d17 <= z16_full;
      end
      perspective_divide divide (
        .clk(clk), .reset(reset), .in_valid(visible && perspective), .in_u(u17), .in_v(v17), .in_d(d17),
        .out_valid(divided), .out_u(u33), .out_v(v33));
      // meanwhile: how much to shrink the texture here
      wire [8:0] log19;
      log_steps #(.N(32)) logarithm (.clk(clk), .value(d17), .log(log19));
      reg  signed [11:0] three20, lod21;
      reg  [3:0]  level22;
      wire [3:0]  level33;
      wire [5:0]  wanted = (lod21 < 0 ? 6'd0 : lod21[9:4]) + {4'd0, rate_log};
      always @(posedge clk) begin
        three20 <= {2'd0, log19, 1'b0} + {3'd0, log19};
        lod21   <= lod + 12'sd384 - three20;
        level22 <= wanted > 6'd8 ? 4'd8 : wanted[3:0];
      end
      delay #(.DW(4), .N(11)) hold_level (.clk(clk), .d(level22), .q(level33));
      sync_fifo #(.DW(36), .LOG(5)) places (
        .clk(clk), .reset(reset), .push(perspective ? divided : visible), .pop(n_take),
        .din(perspective ? {level33, v33, u33} : {level, v17[31:16], u17[31:16]}),
        .head(n_uv), .empty(uv_empty), .quiet(), .nearly_full());
      wire [3:0] smallest = 4'd8 - tex[3:0];
      assign n_level = n_uv[35:32] > smallest ? smallest : n_uv[35:32];
    end else begin : g_no_uv
      assign n_uv = 36'd0;
      assign n_level = 4'd0;
      assign uv_empty = 1'b0;
    end
  endgenerate

  // Blocks this triangle has already colored in this tile. The first pixel of a
  // block gets a fresh color, and the ones after it reuse that.
  reg  [15:0] have;
  wire [3:0]  n_block = n_data[PW-2 -: 4];
  wire        n_fresh = rate_log == 0 || n_new || !have[n_block];
  always @(posedge clk)
    if (reset) have <= 16'd0;
    else if (n_take) have <= (n_new ? 16'd0 : have) | (16'd1 << n_block);

  // that decision is kept in a register along with the pixel
  wire          t_ready;
  reg           m_valid, m_fresh, m_new;
  reg  [5:0]    m_at;
  reg  [23:0]   m_rgb;
  reg  [31:0]   m_uv;
  reg  [3:0]    m_level;
  reg  [PW-1:0] m_data;
  assign        n_take = !n_empty && !uv_empty && (!m_valid || t_ready);
  always @(posedge clk) begin
    if (!m_valid || t_ready) begin
      m_fresh <= n_fresh; m_rgb <= n_rgb; m_uv <= n_uv[31:0]; m_data <= n_data;
      m_level <= n_level; m_new <= n_new; m_at <= n_at;
    end
    if (reset) m_valid <= 1'b0; else if (!m_valid || t_ready) m_valid <= !n_empty && !uv_empty;
  end
  generate
    if (TEXTURE != 0) begin : g_texture
      // settled long before the triangle's first pixel gets here
      reg  [25:0] start;
      reg  [1:0]  count_log;
      always @(posedge clk) begin
        start     <= tex[31:0] == 0 ? tex_base[31:6] : tex[31:6];
        count_log <= tex[31:0] == 0 ? tex_count_log : 2'd0;
      end
      wire        x_ready, x_valid, x_ask, x_ask_ready, x_rvalid, l_ready, l_valid, l_ask, l_ask_ready, l_rvalid, x_miss, l_miss;
      wire [31:0] x_addr, l_addr;
      // a pixel goes to both at once, and comes out of both at once
      assign t_ready = x_ready && l_ready;
      assign q_valid = x_valid && l_valid;
      light_unit lights (
        .clk(clk), .reset(reset), .light(light), .rate_log(light_log),
        .in_valid(m_valid && x_ready), .in_ready(l_ready), .in_new(m_new), .in_row(m_at[5:3]), .in_col(m_at[2:0]),
        .in_u(m_uv[15:0]), .in_v(m_uv[31:16]), .out_valid(l_valid), .out_ready(q_pop), .out_light(q_light), .ev_miss(l_miss),
        .ask_valid(l_ask), .ask_ready(l_ask_ready), .ask_addr(l_addr), .rvalid(l_rvalid), .rdata(tex_rdata));
      ask_share share (
        .clk(clk), .reset(reset), .a_ask(l_ask), .b_ask(x_ask), .a_ready(l_ask_ready), .b_ready(x_ask_ready),
        .a_addr(l_addr), .b_addr(x_addr), .a_rvalid(l_rvalid), .b_rvalid(x_rvalid),
        .ask(tex_ask), .ask_ready(tex_ask_ready), .addr(tex_addr), .rvalid(tex_rvalid));
      reg [1:0] misses;
      always @(posedge clk) misses <= {1'b0, x_miss} + {1'b0, l_miss};
      assign ev_miss = misses;
      texture_unit #(.PW(PW)) texture (
        .clk(clk), .reset(reset), .start(start), .count_log(count_log), .smaller(tex[3:0]), .see_through(see_through), .glows(tex[35]),
        .in_level(m_level),
        .in_valid(m_valid && l_ready), .in_ready(x_ready), .in_fresh(m_fresh), .in_u(m_uv[15:0]), .in_v(m_uv[31:16]),
        .in_rgb(m_rgb), .in_data(m_data),
        .out_valid(x_valid), .out_ready(q_pop), .out_fresh(q_fresh), .out_hole(q_hole), .out_glow(q_glow), .out_rgb(q_rgb),
        .out_data({q_opaque, q_block, q_addr, q_z, q_solid_z, q_cov, q_layers}),
        .quiet(q_quiet), .ev_miss(x_miss),
        .ask_valid(x_ask), .ask_ready(x_ask_ready), .ask_addr(x_addr),
        .rvalid(x_rvalid), .rdata(tex_rdata));
    end else begin : g_plain
      assign q_valid = m_valid;
      assign t_ready = q_pop;
      assign q_fresh = m_fresh;
      assign q_rgb   = m_rgb;
      assign q_hole  = 1'b0;
      assign q_glow  = 1'b0;
      assign q_light = 24'd0;
      assign {q_opaque, q_block, q_addr, q_z, q_solid_z, q_cov, q_layers} = m_data;
      assign q_quiet = 1'b1;
      assign ev_miss = 2'd0;
      assign tex_ask = 1'b0;
      assign tex_addr = 32'd0;
    end
  endgenerate

  reg  [25:0] kept [0:15];           // the color, whether it's a hole instead, and whether it glows
  reg  [7:0]  extra;                 // clocks a color takes after its first
  reg         any_extra;
  reg  [7:0]  left;                  // clocks until this color is done
  reg         slow;                  // left isn't 0
  wire        reuse = !q_fresh;
  wire        fresh = q_valid && q_fresh;
  assign      q_pop = q_valid && (reuse || !slow);

  reg            s_valid, s_opaque, s_hole, s_glow;
  reg [23:0]     s_light;
  reg [AW-1:0]   s_addr;
  reg [15:0]     s_z, s_solid_z;
  reg [7:0]      s_cov;
  reg [23:0]     s_rgb;
  reg [K*48-1:0] s_layers;
  always @(posedge clk) begin
    s_valid <= !reset && q_pop;
    s_opaque <= q_opaque; s_addr <= q_addr; s_z <= q_z; s_solid_z <= q_solid_z; s_cov <= q_cov;
    {s_glow, s_hole, s_rgb} <= reuse ? kept[q_block] : {q_glow, q_hole, q_rgb}; s_layers <= q_layers; s_light <= q_light;
    ev_color <= q_pop && fresh;
    if (q_pop && fresh) kept[q_block] <= {q_glow, q_hole, q_rgb};
    extra <= shade_clocks == 0 ? 8'd0 : shade_clocks - 8'd1; any_extra <= shade_clocks > 8'd1;
    if (fresh && slow) begin left <= left - 8'd1; slow <= left != 8'd1; end
    else begin left <= extra; slow <= any_extra; end
  end

  // --------------------------------------------------------------------- light
  // the color times the light, kept within 255
  localparam LW = 1+AW+16+16+8+K*48;         // what goes along
  wire            t_valid4, t_opaque4;
  wire [AW-1:0]   t_addr4;
  wire [15:0]     t_z4, t_solid_z4;
  wire [7:0]      t_cov4;
  wire [23:0]     t_rgb4;
  wire [K*48-1:0] t_layers4;
  wire            lighting;
  generate
    if (TEXTURE != 0) begin : g_light
      reg  [3:1]  on;
      reg  [23:0] rgb1, light1, rgb3;
      reg  [47:0] lit2;                      // three of 16 bits
      integer     j;
      always @(posedge clk) begin
        on <= reset ? 3'd0 : {on[2:1], s_valid && !s_hole};
        rgb1 <= s_rgb; light1 <= s_glow ? {3{8'd128}} : s_light;
        for (j = 0; j < 3; j = j + 1) begin
          lit2[j*16 +: 16] <= {8'd0, rgb1[j*8 +: 8]} * {8'd0, light1[j*8 +: 8]};
          rgb3[j*8 +: 8]   <= lit2[j*16+15] ? 8'd255 : lit2[j*16+7 +: 8];
        end
      end
      assign t_valid4 = on[3];
      assign t_rgb4   = rgb3;
      assign lighting = on != 0;
      delay #(.DW(LW), .N(3)) along (.clk(clk), .d({s_opaque, s_addr, s_z, s_solid_z, s_cov, s_layers}),
        .q({t_opaque4, t_addr4, t_z4, t_solid_z4, t_cov4, t_layers4}));
    end else begin : g_no_light
      assign t_valid4 = s_valid && !s_hole;
      assign t_rgb4   = s_rgb;
      assign lighting = 1'b0;
      assign {t_opaque4, t_addr4, t_z4, t_solid_z4, t_cov4, t_layers4} = {s_opaque, s_addr, s_z, s_solid_z, s_cov, s_layers};
    end
  endgenerate

  // ----------------------------------------------------------- layers and write
  localparam INSERT = 5;    // layer_insert's delay
  reg  [INSERT:1] w;
  reg             w_opaque;
  wire            opaque_near;
  wire            merged;
  always @(posedge clk) w <= reset ? {INSERT{1'b0}} : {w[INSERT-1:1], t_valid4};
  layer_insert #(.K(K)) insert (
    .clk(clk), .old_list(t_layers4), .solid_z(t_solid_z4),
    .item({t_z4, t_cov4, t_rgb4}), .new_list(layers_d), .merged(merged));
  delay #(.DW(1), .N(INSERT-1)) hold_opaque (.clk(clk), .d(t_opaque4), .q(opaque_near));
  always @(posedge clk) w_opaque <= opaque_near;
  delay #(.DW(AW+40), .N(INSERT)) hold_write (
    .clk(clk), .d({t_addr4, t_z4, t_rgb4}), .q({mem_waddr, solid_d}));
  assign solid_we  = w[INSERT] && w_opaque;
  assign layers_we = w[INSERT] && !w_opaque;
  assign ev_merged = layers_we && merged;

  assign idle = !(t_valid || r_valid || p_valid || v != 0 || !n_quiet || m_valid || !q_quiet || s_valid || lighting || w != 0);
endmodule
