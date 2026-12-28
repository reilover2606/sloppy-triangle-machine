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
// With coarser shading, the first visible pixel of each 2x2, 4x4 or 8x8 block
// calculates a color and the rest of the block reuses it. How far away the first
// visible pixel of a tile is limits how large its blocks may be.
//
// Two of these can work side by side, on tiles that alternate like a chessboard's
// squares. Each then has its own half of the memory, with every other tile left out.
//
// Pixels of several triangles can be in here at once, always in order. What the stages
// need to know about each triangle is in small tables, see tri_field. A tile has to wait
// only while one of its pixels is still in here for an earlier triangle.
module pixel_pipe #(
  parameter EW = 36, parameter DW = 21, parameter AW = 17,
  parameter STRIDE = 360,               // from one row to the next in memory
  parameter PIPES = 1,                  // with 2, each works on every other tile
  parameter K = 2,
  parameter TEXTURE = 0,
  parameter RECIPES = 0,                // 1: triangles can have a recipe, see recipe_desk
  parameter TICKETS_LOG = 13,
  parameter ES = 56 + RECIPES,          // a solid in memory, and a layer. With recipes there's a bit on top: its color is a ticket
  parameter E = 57 + RECIPES,
  parameter SL = 5,                     // 2^SL triangles can be in here at once
  parameter TL = 4,                     // and 2^TL tiles
  parameter MEM = 4                     // clocks from mem_raddr to solid_q and layers_q
) (
  input                  clk, reset,
  input                  soft_on,
  input  [1:0]           coarse_log,    // the largest blocks for colors: 0: 1x1, 1: 2x2, 2: 4x4, 3: 8x8
  input  [1:0]           light_log,     // the same for light
  input                  wide, squares, // see light, below
  input  [53:0]          style,         // {far 8x8, 4x4, 2x2, bands, flatten, smooth}: see software/sloppy.h
  input  [7:0]           shade_clocks,  // clocks one color takes, at least 1
  // a triangle, to put in the tables before its first tile
  input                  tri_we,
  input  [SL-1:0]        tri_slot,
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
  input  [63:0]          tex,           // which texture, how, how much glass hides, and how much light is the sun's: see texture_unit
  input  [91:0]          light,         // light map or shine: see light_unit, and bytes 52 to 63 in texture_unit
  // recipes: see recipe_desk
  input                  cooks,         // the triangle has one
  input  [5:0]           shelf,         // and its corners are there
  input  [7:0]           square,        // {row, column} of the picture's part being drawn, in 64 pixels
  output [11:0]          look,          // {the next pixel's shelf, this one's}
  output                 look_next,
  input  [6:0]           know,          // {a block's pixels are all alike, the shelf is ready, a pixel can turn out to be nothing, its material}
  output                 cook_valid,
  input                  cook_ready,
  output [164:0]         cook_pixel,
  input  [TICKETS_LOG:0] cook_done,     // how many of its tickets are finished,
  input                  cook_old,      // but still the last picture's
  output reg [8:0]       late_at,
  input  [38:0]          late,          // two clocks later: {nothing, the sun's share or how much it hides, blue, green, red}
  input                  turn,          // tickets start over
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
  input  [SL-1:0]        tile_slot,     // which triangle
  output reg             tile_gone,     // a tile is finished, and no longer needs its triangle
  output reg [SL-1:0]    gone_slot,
  output                 idle,
  // memory
  output [AW-1:0]        mem_raddr,
  input  [45:0]          solid_q,       // {z, rgb}
  input  [K*E-1:0]      layers_q,
  output                 solid_we,
  output [ES-1:0]        solid_d,       // {how much light is the sun's, surface number, z, rgb}
  input                  solid_only,        // a shadow map: glass and soft edges leave nothing
  output                 layers_we,
  output [K*E-1:0]      layers_d,
  output [AW-1:0]        mem_waddr,
  // events to count
  output reg             ev_ztest, ev_color,
  output                 ev_merged,
  output [1:0]           ev_miss
);
  integer i;
  genvar  k;
  wire    hold;      // the queue is nearly full
  wire        smooth  = style[0];
  wire [1:0]  flatten = style[2:1];
  wire [2:0]  bands   = style[5:3];

  // ------------------------------------------------ may the next tile come in?
  // The last 2^TL tiles that came in, and how many of their pixels are still here. They
  // leave this list in order.
  localparam TILES = 1 << TL;
  reg            c_valid, c_soon, c_known, c_clash;    // two clocks to find out, then it's known
  reg  [63:0]    c_mask;
  reg  [6:0]     c_x, c_y, c_count;
  reg  [3*EW-1:0] c_e;
  reg  [SL-1:0]  c_slot;
  reg  [TILES-1:0] in_use;
  reg  [63:0]    in_mask [0:TILES-1];
  reg  [13:0]    in_place [0:TILES-1];
  reg  [SL-1:0]  in_slot [0:TILES-1];
  reg  [3:0]     in_surface [0:TILES-1];     // its triangle's surface number
  reg  [3:0]     surface_of [0:(1<<SL)-1];
  reg  [6:0]     in_left [0:TILES-1];
  reg  [TL-1:0]  newest, oldest;             // where the next one goes, and the next to leave
  reg  [TILES-1:0] same;                     // the same tile of the picture
  reg  [TILES*8-1:0] both;                   // with pixels in common, by row
  reg  [TILES-1:0] clash;
  reg  [31:0]    row_count;
  reg  [6:0]     all_rows;
  always @* begin
    all_rows = 7'd0;
    for (i = 0; i < 8; i = i + 1) all_rows = all_rows + {3'd0, row_count[i*4 +: 4]};
    for (i = 0; i < TILES; i = i + 1) clash[i] = same[i] && both[i*8 +: 8] != 0;
  end
  function [3:0] ones(input [7:0] bits);
    integer b;
    begin ones = 4'd0; for (b = 0; b < 8; b = b + 1) ones = ones + {3'd0, bits[b]}; end
  endfunction
  integer j;
  wire           t_ready;
  wire           enter = c_valid && c_known && !c_clash && t_ready && !in_use[newest];
  assign         tile_ready = !c_valid;
  // a pixel is done for when it turns out to be hidden, or has its color. The rest of
  // its way is shorter than a new pixel's way to the memory.
  wire           drop, leave;
  wire [TL-1:0]  drop_tile, leave_tile;
  wire           retire = in_use[oldest] && in_left[oldest] == 0;
  always @(posedge clk) begin
    if (tri_we) surface_of[tri_slot] <= tex[39:36];
    if (tile_ready) begin c_mask <= tile_mask; c_x <= tile_x; c_y <= tile_y; c_e <= tile_e; c_slot <= tile_slot; end
    for (i = 0; i < TILES; i = i + 1) begin
      same[i] <= in_use[i] && in_place[i] == {c_y, c_x};
      for (j = 0; j < 8; j = j + 1) both[i*8+j] <= (in_mask[i][j*8 +: 8] & c_mask[j*8 +: 8]) != 0;
    end
    for (i = 0; i < 8; i = i + 1) row_count[i*4 +: 4] <= ones(c_mask[i*8 +: 8]);
    c_clash <= clash != 0; c_count <= all_rows;
    c_soon <= !reset && c_valid && !enter; c_known <= !reset && c_soon && !enter;
    c_valid <= !reset && (tile_ready ? tile_valid : !enter);
    for (i = 0; i < TILES; i = i + 1)
      if (enter && newest == i[TL-1:0]) begin
        in_mask[i] <= c_mask; in_place[i] <= {c_y, c_x}; in_slot[i] <= c_slot; in_surface[i] <= surface_of[c_slot]; in_left[i] <= c_count;
      end else in_left[i] <= in_left[i] - {6'd0, drop && drop_tile == i[TL-1:0]} - {6'd0, leave && leave_tile == i[TL-1:0]};
    tile_gone <= !reset && retire; gone_slot <= in_slot[oldest];
    if (reset) begin in_use <= 0; newest <= 0; oldest <= 0; end
    else begin
      if (enter) begin in_use[newest] <= 1'b1; newest <= newest + 1'b1; end
      if (retire) begin in_use[oldest] <= 1'b0; oldest <= oldest + 1'b1; end
    end
  end

  // --------------------------------------------- pick: a tile, a row, a pixel
  reg            t_valid, t_first;
  reg [63:0]     t_mask;
  reg [7:0]      t_rows;       // rows with pixels still to do
  reg [7:0]      t_single;     // rows with just one
  reg [6:0]      t_x, t_y;
  reg [3*EW-1:0] t_e;
  reg [TL+SL-1:0] t_who, r_who;              // {which of those tiles, which triangle}
  assign t_ready = !t_valid;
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
    if (t_ready) begin
      t_mask <= c_mask; t_x <= c_x; t_y <= c_y; t_e <= c_e; t_who <= {newest, c_slot};
      for (i = 0; i < 8; i = i + 1) begin
        t_rows[i] <= c_mask[i*8 +: 8] != 0; t_single[i] <= one(c_mask[i*8 +: 8]);
      end
    end else if (r_free) t_rows <= t_rest;
    if (r_free) begin
      r_bits <= t_mask[t_row*8 +: 8]; r_single <= t_single[t_row]; r_row <= t_row; r_x <= t_x; r_y <= t_y; r_e <= t_e; r_who <= t_who;
    end else if (pick) begin r_bits <= r_rest; r_single <= one(r_rest); end
    if (t_ready) t_first <= 1'b1; else if (r_free) t_first <= 1'b0;
    if (r_free) r_first <= t_first; else if (pick) r_first <= 1'b0;
    if (reset) begin
      t_valid <= 1'b0; r_valid <= 1'b0;
    end else begin
      if (t_ready) t_valid <= enter; else if (r_free && t_rest == 0) t_valid <= 1'b0;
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

  // Which triangle the pixel in each stage belongs to, and that triangle's numbers. The
  // number after a name is the stage that uses it.
  reg  [TL+SL-1:0] who [0:19];
  always @(posedge clk) begin
    who[0] <= r_who;
    for (i = 1; i < 20; i = i + 1) who[i] <= who[i-1];
  end
  wire [6*DW-1:0]  step0;
  wire [EW-1:0]    area3;
  wire [112:0]     size4;
  wire [98:0]      rband5;
  wire [119:0]     blend13;
  wire             fine17;
  wire [2:0]       owns3;
  wire [7:0]       opacity11;          // of glass; 0 is a solid triangle
  wire             shadow11;
  wire [1:0]       kind11;             // {its recipe says how much it hides, it only adds light}
  tri_field #(.SL(SL), .DW(6*DW)) f_step  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({dey, dex}),        .raddr(r_who[SL-1:0]),   .now(), .q(step0));
  tri_field #(.SL(SL), .DW(EW))   f_area  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(area),              .raddr(who[2][SL-1:0]),  .now(), .q(area3));
  tri_field #(.SL(SL), .DW(113))  f_size  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({band, recip}),     .raddr(who[3][SL-1:0]),  .now(), .q(size4));
  tri_field #(.SL(SL), .DW(99))   f_rband (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(rband),             .raddr(who[4][SL-1:0]),  .now(), .q(rband5));
  tri_field #(.SL(SL), .DW(120))  f_blend (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({rgb, z}),          .raddr(who[12][SL-1:0]), .now(), .q(blend13));
  tri_field #(.SL(SL), .DW(1))    f_fine  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(tex[34]),           .raddr(who[16][SL-1:0]), .now(), .q(fine17));
  tri_field #(.SL(SL), .DW(11))   f_glass (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(tex[50:40]),        .raddr(who[10][SL-1:0]), .now(), .q({kind11, shadow11, opacity11}));
  // which edges own the pixels right on them, as in triangle_setup
  reg              owns_we;
  reg  [SL-1:0]    owns_slot;
  reg  [2:0]       owns;
  always @(posedge clk) begin
    owns_we <= tri_we; owns_slot <= tri_slot;
    for (i = 0; i < 3; i = i + 1) owns[i] <= dex[i*DW +: DW] == 0 ? dey[i*DW+DW-1] : !dex[i*DW+DW-1];
  end
  tri_field #(.SL(SL), .DW(3))    f_owns  (.clk(clk), .we(owns_we), .waddr(owns_slot), .d(owns),            .raddr(who[2][SL-1:0]),  .now(), .q(owns3));
  wire [40:0]      recip4 = size4[40:0];
  wire [71:0]      band4 = size4[112:41], rgb13 = blend13[119:48];
  wire [47:0]      z13 = blend13[47:0];

  // ------------------------------------------------ stages 1 to TEST, no stops
  localparam TEST = 18;
  reg [TEST:1] v;
  always @(posedge clk) v <= reset ? {TEST{1'b0}} : {v[TEST-1:1], p_valid};

  // 1 to 3: edge values, by adding up the wanted powers of two
  wire [3*EW-1:0] edge3;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_e
      wire signed [EW-1:0] dx = {{(EW-DW){step0[k*DW+DW-1]}}, step0[k*DW +: DW]};
      wire signed [EW-1:0] dy = {{(EW-DW){step0[3*DW+k*DW+DW-1]}}, step0[3*DW+k*DW +: DW]};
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
  edge_share #(.EW(EW)) share_a (.clk(clk), .e(edge3[1*EW +: EW]), .whole(area3), .recip(recip4), .share(wa9));
  edge_share #(.EW(EW)) share_b (.clk(clk), .e(edge3[2*EW +: EW]), .whole(area3), .recip(recip4), .share(wb9));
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
  mix3 #(.N(16)) mix_z (.clk(clk), .a(z13[15:0]), .b(z13[31:16]), .c(z13[47:32]),
                        .wa(wa12), .wb(wb12), .wc(wc12), .value(z16_full));
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_mix
      wire [15:0] fraction;
      mix3 #(.N(8)) mix_c (.clk(clk), .a(rgb13[k*8 +: 8]), .b(rgb13[24+k*8 +: 8]), .c(rgb13[48+k*8 +: 8]),
                           .wa(wa12), .wb(wb12), .wc(wc12), .value({rgb16[k*8 +: 8], fraction}));
    end
  endgenerate

  // how much of the light is the sun's: 0 to 62, for 0 to 31/32
  wire [5:0] sun16;
  generate
    if (TEXTURE != 0) begin : g_sun
      wire [14:0] sun13, unused_fraction;
      tri_field #(.SL(SL), .DW(15)) f_sun (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(tex[63:49]), .raddr(who[12][SL-1:0]), .now(), .q(sun13));
      mix3 #(.N(5)) mix_sun (.clk(clk), .a(sun13[4:0]), .b(sun13[9:5]), .c(sun13[14:10]), .wa(wa12), .wb(wb12), .wc(wc12), .value({sun16, unused_fraction}));
    end else begin : g_no_sun
      assign sun16 = 6'd0;
    end
  endgenerate

  // 4 to 13: coverage, the three edges' shares multiplied together
  wire [8:0] c0, c1, c2;
  edge_ramp #(.EW(EW)) ramp0 (.clk(clk), .e(edge3[0*EW +: EW]), .width(band4[23:0]),  .recip(rband5[32:0]),  .amount(c0));
  edge_ramp #(.EW(EW)) ramp1 (.clk(clk), .e(edge3[1*EW +: EW]), .width(band4[47:24]), .recip(rband5[65:33]), .amount(c1));
  edge_ramp #(.EW(EW)) ramp2 (.clk(clk), .e(edge3[2*EW +: EW]), .width(band4[71:48]), .recip(rband5[98:66]), .amount(c2));
  reg [17:0] c01_10;
  reg [8:0]  c2_10, cov12;
  reg [26:0] c_all11;
  reg [11:0] cov13;           // {shadow, glass, opaque, coverage}; an opaque pixel's coverage isn't used
  // Glass always has hard edges: soft ones would show where a pane's triangles meet.
  reg [2:0]  in4;
  reg        in5, glass12, shadow12;
  wire       in11;
  always @(posedge clk) begin
    for (i = 0; i < 3; i = i + 1) in4[i] <= !edge3[i*EW+EW-1] && (edge3[i*EW +: EW] != 0 || owns3[i]);
    in5 <= in4 == 3'd7;
  end
  delay #(.DW(1), .N(6)) hold_in (.clk(clk), .d(in5), .q(in11));
  always @(posedge clk) begin
    c01_10  <= {9'd0, c0} * {9'd0, c1}; c2_10 <= c2;
    c_all11 <= {9'd0, c01_10} * {18'd0, c2_10};
    glass12 <= opacity11 != 0; shadow12 <= shadow11 && opacity11 != 0;
    cov12   <= opacity11 != 0 ? (in11 ? {1'b0, opacity11} : 9'd0) : soft_on ? c_all11[24:16] : 9'd256;
    cov13   <= {shadow12, glass12, !glass12 && cov12 >= 9'd255, cov12};
  end
  wire       opaque16, glass16, shadow16;
  wire [8:0] cov16;
  delay #(.DW(12), .N(3)) hold_cov (.clk(clk), .d(cov13), .q({shadow16, glass16, opaque16, cov16}));

  wire [1:0] kind16;
  delay #(.DW(2), .N(5)) hold_kind (.clk(clk), .d(kind11), .q(kind16));

  // 1 to 2: where the pixel is in memory. Reading is timed to finish at 16.
  reg  [9:0]    x1;
  reg  [31:0]   line1, addr2;
  wire [AW-1:0] addr16;
  always @(posedge clk) begin
    line1 <= {22'd0, p_y, p_row} * STRIDE; x1 <= PIPES == 2 ? {1'b0, p_x[6:1], p_col} : {p_x, p_col};
    addr2 <= line1 + {22'd0, x1};
  end
  delay #(.DW(AW), .N(14-MEM)) hold_raddr (.clk(clk), .d(addr2[AW-1:0]), .q(mem_raddr));
  delay #(.DW(AW), .N(MEM)) hold_addr (.clk(clk), .d(mem_raddr), .q(addr16));

  // where in the tile the pixel is, and whether it's the tile's first
  wire [5:0] at16;
  wire       first16;
  delay #(.DW(7), .N(16)) hold_block (.clk(clk), .d({p_row, p_col, p_first}), .q({at16, first16}));

  // 17: the depth test
  reg            visible, new_tile, opaque17;
  reg [2:0]      far17;               // far enough for blocks of 2x2, 4x4, 8x8
  reg [5:0]      at17;
  reg [AW-1:0]   addr17;
  reg [15:0]     z17, solid_z17;
  reg [9:0]      cov17;               // {shadow, glass, coverage}
  reg [5:0]      sun17;               // glass gets no shadows, so there it's what kind it is
  reg [23:0]     rgb17;
  reg [K*E-1:0] layers17;
  always @(posedge clk) begin
    visible  <= !reset && v[16] && cov16 != 0 && z16 > solid_q[45:30];
    ev_ztest <= v[16] && cov16 != 0;
    // if a tile's first pixel is hidden, the next visible one is its first
    if (reset) new_tile <= 1'b1;
    else if (v[16] && first16) new_tile <= 1'b1;
    else if (visible) new_tile <= 1'b0;
    for (i = 0; i < 3; i = i + 1) far17[i] <= z16 <= style[6+i*16 +: 16];
    at17 <= at16; addr17 <= addr16; z17 <= z16; solid_z17 <= solid_q[45:30];
    cov17 <= {shadow16, glass16, cov16[7:0]}; sun17 <= glass16 ? {4'd0, kind16} : sun16; opaque17 <= opaque16; rgb17 <= rgb16; layers17 <= layers_q;
  end

  // 18: how large blocks are in this tile, and which one the pixel is in
  function [3:0] block_of(input [1:0] size, input [2:0] row, input [2:0] col);
    case (size)
      2'd1:    block_of = {row[2:1], col[2:1]};
      2'd2:    block_of = {2'd0, row[2], col[2]};
      default: block_of = 4'd0;
    endcase
  endfunction
  function [1:0] lower(input [1:0] a, input [1:0] b);
    lower = a < b ? a : b;
  endfunction
  localparam PW = TL+1+4+AW+16+16+6+10+K*E;     // what a pixel carries besides its color
  localparam CW = RECIPES != 0 ? 57 : 1;         // and for a recipe: {it has one, shelf, correct for distance, x, y, how much smaller for itself, corners' parts}
  wire [CW-1:0]  cook18, n_cook;
  reg  [1:0]     tile_far;
  wire [1:0]     far_here = !new_tile ? tile_far : !far17[0] ? 2'd0 : !far17[1] ? 2'd1 : !far17[2] ? 2'd2 : 2'd3;
  wire [1:0]     rate = fine17 ? 2'd0 : lower(coarse_log, far_here), light_rate = lower(light_log, far_here);
  reg            visible18, new18, alone18, l_alone18;  // alone: each pixel is a block
  reg  [3:0]     l_block18;
  reg  [2:0]     shrink18;                   // how much smaller a texture to read
  reg  [23:0]    rgb18;
  reg  [PW-1:0]  data18;
  reg  [SL-1:0]  slot18;
  assign         drop = v[17] && !visible;
  assign         drop_tile = who[17][TL+SL-1:SL];
  always @(posedge clk) begin
    visible18 <= !reset && visible;
    if (visible) tile_far <= far_here;
    new18 <= new_tile; alone18 <= rate == 2'd0; l_alone18 <= light_rate == 2'd0;
    l_block18 <= block_of(light_rate, at17[5:3], at17[2:0]);
    shrink18 <= {1'b0, rate} + {1'b0, fine17 ? 2'd0 : lower(flatten, far_here)};
    rgb18 <= rgb17;
    slot18 <= who[17][SL-1:0];
    data18 <= {who[17][TL+SL-1:SL], opaque17, block_of(rate, at17[5:3], at17[2:0]), addr17, z17, solid_z17, sun17, cov17, layers17};
  end

  generate
    if (RECIPES != 0) begin : g_cook
      wire [6:0]  shelf17;
      wire        far17r;
      wire [11:0] place17;
      wire [33:0] parts17;
      reg  [CW-1:0] c;
      wire [1:0]  flat = fine17 ? 2'd0 : lower(flatten, far_here);
      tri_field #(.SL(SL), .DW(8)) f_shelf (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({cooks, shelf, tex[32]}), .raddr(who[16][SL-1:0]), .now(), .q({shelf17, far17r}));
      delay #(.DW(12), .N(17)) hold_place (.clk(clk), .d({p_x[2:0], p_col, p_y[2:0], p_row}), .q(place17));
      delay #(.DW(34), .N(5)) hold_shares (.clk(clk), .d({wb12, wa12}), .q(parts17));
      always @(posedge clk) c <= {shelf17, far17r, place17, 1'b0, flat, parts17};
      assign cook18 = c;
      assign n_flat = n_cook[35:34];
    end else begin : g_no_cook
      assign cook18 = 1'b0;
      assign n_flat = 2'd0;
    end
  endgenerate

  // ------------------------------------------------------------ queue and color
  wire            n_empty, n_quiet, n_take, n_new;
  wire [23:0]     n_rgb;
  wire [35:0]     n_uv;                      // place on the texture, and level
  wire [3:0]      n_own;
  wire [1:0]      n_flat;                    // how much smaller a texture may be read, without what blocks add
  wire [33:0]     n_parts;                   // {corner 1's, corner 0's}
  wire [3:0]      n_level;                   // no smaller than the texture gets
  wire            uv_empty;
  wire [PW-1:0]   n_data;
  wire            n_alone, n_l_alone;
  wire [3:0]      n_l_block;
  wire [2:0]      n_shrink;
  wire [SL-1:0]   n_slot;
  wire [TL-1:0]   q_tile;
  wire            q_any, q_add;              // there is a light map, and it's added
  wire [35:0]     shine18, n_shine;          // places on what's reflected
  wire            q_valid, q_quiet, q_pop;
  wire            q_opaque, q_fresh, q_hole, q_glow;
  wire [23:0]     q_light;
  wire [3:0]      q_block;
  wire [AW-1:0]   q_addr;
  wire [15:0]     q_z, q_solid_z;
  wire [9:0]      q_cov;
  wire [5:0]      q_sun;
  wire [29:0]     q_rgb;
  wire [K*E-1:0] q_layers;
  // up to 20 more pixels can arrive after hold goes high, and textured ones wait
  // here for 16 clocks
  sync_fifo #(.DW(CW+36+SL+10+24+PW), .LOG(6), .ROOM(21)) queue (
    .clk(clk), .reset(reset), .push(visible18), .pop(n_take),
    .din({cook18, shine18, slot18, new18, alone18, l_alone18, l_block18, shrink18, rgb18, data18}),
    .head({n_cook, n_shine, n_slot, n_new, n_alone, n_l_alone, n_l_block, n_shrink, n_rgb, n_data}),
    .empty(n_empty), .quiet(n_quiet), .nearly_full(hold));

  // The place on the texture has a queue of its own, in step with that one. It comes
  // straight from the blend, or with perspective a division later. Meanwhile the
  // pixel waits, but the memory of the pixels behind it is already being read.
  generate
    if (TEXTURE != 0) begin : g_uv
      wire [191:0] uv13;
      wire [4:0]   how17;
      wire [11:0]  lod20;
      tri_field #(.SL(SL), .DW(192)) f_uv  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({v_tex, u}),       .raddr(who[12][SL-1:0]), .now(), .q(uv13));
      tri_field #(.SL(SL), .DW(5))   f_how (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({tex[32], level}), .raddr(who[16][SL-1:0]), .now(), .q(how17));
      tri_field #(.SL(SL), .DW(12))  f_lod (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(lod),              .raddr(who[19][SL-1:0]), .now(), .q(lod20));
      // where it is on what's reflected: straight from the corners, as nobody will see the difference
      wire [59:0] shine13;
      wire [7:0]  finer_s, finer_t;
      wire [17:0] s16, t16;
      tri_field #(.SL(SL), .DW(60)) f_shine (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(light[91:32]),    .raddr(who[12][SL-1:0]), .now(), .q(shine13));
      mix3 #(.N(10)) mix_s (.clk(clk), .a(shine13[9:0]), .b(shine13[19:10]), .c(shine13[29:20]),
                            .wa(wa12), .wb(wb12), .wc(wc12), .value({s16, finer_s}));
      mix3 #(.N(10)) mix_t (.clk(clk), .a(shine13[39:30]), .b(shine13[49:40]), .c(shine13[59:50]),
                            .wa(wa12), .wb(wb12), .wc(wc12), .value({t16, finer_t}));
      delay #(.DW(36), .N(2)) hold_shine (.clk(clk), .d({t16, s16}), .q(shine18));
      wire [31:0] u_low16, u_high16, v_low16, v_high16;
      mix3 #(.N(16)) mix_ul (.clk(clk), .a(uv13[15:0]), .b(uv13[47:32]), .c(uv13[79:64]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(u_low16));
      mix3 #(.N(16)) mix_uh (.clk(clk), .a(uv13[31:16]), .b(uv13[63:48]), .c(uv13[95:80]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(u_high16));
      mix3 #(.N(16)) mix_vl (.clk(clk), .a(uv13[111:96]), .b(uv13[143:128]), .c(uv13[175:160]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(v_low16));
      mix3 #(.N(16)) mix_vh (.clk(clk), .a(uv13[127:112]), .b(uv13[159:144]), .c(uv13[191:176]),
                             .wa(wa12), .wb(wb12), .wc(wc12), .value(v_high16));
      reg  [47:0] u17, v17;
      reg  [31:0] d17;
      wire        divided;
      wire [15:0] u33, v33;
      always @(posedge clk) begin
        u17 <= {u_high16, 16'd0} + {16'd0, u_low16}; v17 <= {v_high16, 16'd0} + {16'd0, v_low16}; d17 <= z16_full;
      end
      perspective_divide divide (
        .clk(clk), .reset(reset), .in_valid(visible), .in_u(u17), .in_v(v17), .in_d(d17),
        .out_valid(divided), .out_u(u33), .out_v(v33));
      // meanwhile: how much to shrink the texture here
      wire [8:0] log19;
      log_steps #(.N(32)) logarithm (.clk(clk), .value(d17), .log(log19));
      reg  signed [11:0] three20, lod21;
      reg  [3:0]  level22;
      wire [3:0]  level33;
      wire [5:0]  wanted = lod21 < 0 ? 6'd0 : lod21[9:4];
      always @(posedge clk) begin
        three20 <= {2'd0, log19, 1'b0} + {3'd0, log19};
        lod21   <= $signed(lod20) + 12'sd384 - three20;
        level22 <= wanted > 6'd8 ? 4'd8 : wanted[3:0];
      end
      delay #(.DW(4), .N(11)) hold_level (.clk(clk), .d(level22), .q(level33));
      // those that need no division wait just as long, to stay in order
      wire [36:0] plain33;
      delay #(.DW(37), .N(16)) hold_plain (.clk(clk), .d({how17, v17[31:16], u17[31:16]}), .q(plain33));
      sync_fifo #(.DW(36), .LOG(6)) places (
        .clk(clk), .reset(reset), .push(divided), .pop(n_take),
        .din(plain33[36] ? {level33, v33, u33} : plain33[35:0]),
        .head(n_uv), .empty(uv_empty), .quiet(), .nearly_full());
      if (RECIPES != 0) begin : g_parts
        // how much of the triangle's corners 0 and 1 there is: right for the distance, so it's their part times z over all of those together
        wire [15:0] p33, q33;
        wire        whole_p33, whole_q33;
        reg  [16:0] wa13, wb13;
        reg  [32:0] az14, bz14, az15, bz15, az16, bz16, az17, bz17;
        always @(posedge clk) begin
          wa13 <= wa12; wb13 <= wb12;
          az14 <= wa13 * z13[15:0]; bz14 <= wb13 * z13[31:16];
          az15 <= az14; bz15 <= bz14; az16 <= az15; bz16 <= bz15; az17 <= az16; bz17 <= bz16;
        end
        perspective_divide parts (
          .clk(clk), .reset(reset), .in_valid(1'b0), .in_u({az17[31:0], 16'd0}), .in_v({bz17[31:0], 16'd0}), .in_d(d17), .out_valid(), .out_u(p33), .out_v(q33));
        // all of it is one more than fits
        reg         whole_p18, whole_q18;
        always @(posedge clk) begin whole_p18 <= az17[31:0] == d17; whole_q18 <= bz17[31:0] == d17; end
        delay #(.DW(2), .N(15)) hold_whole (.clk(clk), .d({whole_q18, whole_p18}), .q({whole_q33, whole_p33}));
        sync_fifo #(.DW(34), .LOG(6)) shares (
          .clk(clk), .reset(reset), .push(divided), .pop(n_take), .din({whole_q33 || whole_p33 ? {whole_q33, 16'd0} : {1'b0, q33}, whole_p33 ? 17'h10000 : whole_q33 ? 17'd0 : {1'b0, p33}}),
          .head(n_parts), .empty(), .quiet(), .nearly_full());
      end else begin : g_no_parts
        assign n_parts = 34'd0;
      end
      wire [3:0] shrunk = n_uv[35:32] + {1'b0, n_shrink};       // at most 8 + 6
      assign n_level = shrunk > n_look[37:34] ? n_look[37:34] : shrunk;
      wire [3:0] own_shrunk = n_uv[35:32] + {2'd0, n_flat};
      assign n_own = own_shrunk > n_look[37:34] ? n_look[37:34] : own_shrunk;
    end else begin : g_no_uv
      assign n_uv = 36'd0;
      assign n_parts = 34'd0;
      assign shine18 = 36'd0;
      assign n_level = 4'd0;
      assign n_own = 4'd0;
      assign uv_empty = 1'b0;
    end
  endgenerate

  // how its triangle is textured: {squeezed, light map, smallest size, glows, see-through, halvings, count, start}
  wire [106:0]    n_look;
  generate
    if (TEXTURE != 0) begin : g_look
      reg         look_we;
      reg  [SL-1:0] look_slot;
      reg  [106:0] about;
      always @(posedge clk) begin
        look_we <= tri_we; look_slot <= tri_slot;
        about <= {tex[4], light[79:62], light[49:0], 4'd8 - tex[3:0], tex[35], tex[33], tex[3:0],
                 tex[31:0] == 0 ? {tex_count_log, tex_base[31:6]} : {2'd0, tex[31:6]}};
      end
      tri_field #(.SL(SL), .DW(107)) f_look (.clk(clk), .we(look_we), .waddr(look_slot), .d(about), .raddr(n_slot), .now(n_look), .q());
    end else begin : g_no_look
      assign n_look = 107'd0;
    end
  endgenerate

  // Blocks this triangle has already colored in this tile. The first pixel of a
  // block gets a fresh color, and the ones after it reuse that.
  reg  [15:0] have, l_have;                  // and the same for light
  wire [3:0]  n_block = n_data[PW-TL-2 -: 4];
  wire        n_fresh = n_alone || n_new || !have[n_block];
  wire        n_l_fresh = n_l_alone || n_new || !l_have[n_l_block];
  always @(posedge clk)
    if (reset) begin have <= 16'd0; l_have <= 16'd0; end
    else if (n_take) begin
      have   <= (n_new ? 16'd0 : have) | (16'd1 << n_block);
      l_have <= (n_new ? 16'd0 : l_have) | (16'd1 << n_l_block);
    end

  // that decision is kept in a register along with the pixel
  wire          m_ready;
  reg  [106:0]  m_look;
  reg           m_valid, m_fresh, m_l_fresh;
  reg  [3:0]    m_l_block;
  reg  [23:0]   m_rgb;
  reg  [31:0]   m_uv;
  reg  [35:0]   m_shine;
  reg  [3:0]    m_level, m_own;              // m_own: for a pixel by itself
  reg  [PW-1:0] m_data;
  wire          m_go;                        // a recipe's pixel has to wait for its shelf, and for room at the desk
  reg           m_new;
  reg  [33:0]   m_parts;
  reg  [CW-1:0] m_cook;
  assign        n_take = !n_empty && !uv_empty && (!m_valid || m_ready);
  always @(posedge clk) begin
    if (!m_valid || m_ready) begin
      m_fresh <= n_fresh; m_rgb <= n_rgb; m_uv <= n_uv[31:0]; m_shine <= n_shine; m_data <= n_data;
      m_own <= n_own; m_new <= n_new || n_alone; m_parts <= n_parts; m_cook <= n_cook;
      m_level <= n_level; m_l_fresh <= n_l_fresh; m_l_block <= n_l_block; m_look <= n_look;
    end
    if (reset) m_valid <= 1'b0; else if (!m_valid || m_ready) m_valid <= !n_empty && !uv_empty;
  end
  // A recipe's pixel gets a ticket and goes to the desk. Its color is waited for, further on, if it may turn out to be nothing,
  // if it's glass, whose color is multiplied, or if there are no more tickets
  localparam AL = RECIPES != 0 ? TICKETS_LOG+4 : 1;     // {it has a recipe, it's like the first of its block, its color is waited for, the first of its block, ticket}
  wire [AL-1:0] m_along, q_along;
  wire [TICKETS_LOG-1:0] q_ticket;
  wire          x_fresh;
  assign        q_fresh = RECIPES != 0 && q_cooks ? q_along[AL > 4 ? AL-4 : 0] : x_fresh;
  wire          x_ready_l;                   // both of the units below take one
  wire          m_cooks, q_cooks, q_waits, q_there, q_alike;
  reg  [38:0]   q_late;
  wire [38:0]   q_same;                      // what the first of its block got
  generate
    if (RECIPES != 0) begin : g_cooks
      reg  [TICKETS_LOG:0] ticket;
      reg                  over;
      wire                 known = know[5];
      assign m_cooks = m_cook[CW-1];
      // Where a block's pixels are all alike, only the first goes to the desk. The others have its ticket, or its color
      wire        alike = know[6] && !m_fresh;
      wire [3:0]  m_block = m_data[PW-TL-2 -: 4];
      reg  [TICKETS_LOG:0] ticket_of [0:15];     // {it's waited for, ticket}
      wire        m_waits = know[4] || m_data[K*E+8] || over || ticket[TICKETS_LOG];
      assign m_go = !m_cooks || (known && (alike || cook_ready));
      assign look = {n_cook[CW-2 -: 6], m_cook[CW-2 -: 6]};
      assign look_next = n_take;
      assign cook_valid = m_valid && m_cooks && known && !alike && x_ready_l;
      assign m_along = {m_cooks, alike, alike ? ticket_of[m_block][TICKETS_LOG] : m_waits, m_fresh, alike ? ticket_of[m_block][TICKETS_LOG-1:0] : ticket[TICKETS_LOG-1:0]};
      always @(posedge clk) if (cook_valid && cook_ready && m_fresh) ticket_of[m_block] <= {m_waits, ticket[TICKETS_LOG-1:0]};
      wire [3:0] own = m_own + m_look[31:28];
      assign cook_pixel = {m_cook[CW-2 -: 6], know[3:0], m_look[33], wide, m_new, m_data[PW-TL-2 -: 4], m_look[31:28], own, m_level + m_look[31:28],
                           square[3:0], m_cook[CW-9 -: 6], square[7:4], m_cook[CW-15 -: 6], m_data[K*E+32 +: 16], m_uv,
                           m_cook[CW-8] ? m_parts : m_cook[33:0], m_cook[33:0]};
      always @(posedge clk)
        if (reset || turn) begin ticket <= 0; over <= 1'b0; end
        else if (cook_valid && cook_ready) begin ticket <= ticket + 1'b1; over <= over || ticket[TICKETS_LOG]; end
      // The other end. Colors come in the same order as pixels, so up to 8 are fetched before their pixels get here: a pixel that has to wait
      // for its color then only does when that isn't finished. Those that don't wait go past theirs, fetched or not.
      reg  [TICKETS_LOG:0] f;                // the next to fetch
      reg  [3:0]  first, got;                // the next pixel's, and the next to arrive. Just their last bits
      reg  [38:0] some [0:7];
      reg  [2:0]  going;
      reg  [11:0] going_tag;
      reg         there;
      wire [TICKETS_LOG:0] ahead = cook_done - f - 1'b1;
      wire [3:0]  second = first + 4'd1, room = f[3:0] - first;
      wire        fetch = !ahead[TICKETS_LOG] && !cook_old && !room[3];
      wire        gone = q_pop && q_cooks && !q_alike, came = going[2] && going_tag[11:8] == got;
      assign q_cooks = q_along[AL-1];
      assign q_ticket = q_along[TICKETS_LOG-1:0];
      assign q_alike = q_along[AL-1] && q_along[AL-2];
      assign q_waits = q_along[AL-1] && q_along[AL-3];
      reg  [38:0] late_of [0:15];
      assign q_same = late_of[q_block];
      always @(posedge clk) if (gone && q_fresh) late_of[q_block] <= q_late;
      assign q_there = there;
      always @(posedge clk) begin
        late_at <= f[8:0]; going_tag <= {going_tag[7:0], f[3:0]};
        if (going[2]) some[going_tag[10:8]] <= late;
        q_late <= gone ? some[second[2:0]] : some[first[2:0]];
        if (reset || turn) begin f <= 0; first <= 4'd0; got <= 4'd0; going <= 3'd0; there <= 1'b0; end
        else begin
          going <= {going[1:0], fetch};
          if (fetch || (gone && f[3:0] == first)) f <= f + 1'b1;
          if (came || (gone && got == first)) got <= got + 4'd1;
          if (gone) first <= second;
          there <= got != first && !(gone && got == second);
        end
      end
    end else begin : g_no_cooks
      assign {m_cooks, m_along, m_go, look, look_next, cook_valid, cook_pixel, q_cooks, q_waits, q_there, q_alike, q_same, q_ticket} = {1'b0, {AL{1'b0}}, 1'b1, {(222+TICKETS_LOG){1'b0}}};
      always @(posedge clk) begin q_late <= 39'd0; late_at <= 9'd0; end
    end
  endgenerate
  generate
    if (TEXTURE != 0) begin : g_texture
      assign x_ready_l = x_ready && l_ready;
      wire        x_ready, x_valid, x_ask, x_ask_ready, x_rvalid, l_ready, l_valid, l_ask, l_ask_ready, l_rvalid, x_miss, l_miss;
      wire [31:0] x_addr, l_addr;
      // a pixel goes to both at once, and comes out of both at once
      assign m_ready = x_ready && l_ready && m_go;
      assign q_valid = x_valid && l_valid;
      light_unit lights (
        .clk(clk), .reset(reset), .in_light(m_look[105:38]),
        .in_valid(m_valid && x_ready && m_go), .in_ready(l_ready), .in_fresh(m_l_fresh), .in_block(m_l_block),
        .in_u(m_uv[15:0]), .in_v(m_uv[31:16]), .in_shine(m_shine), .in_level(m_level), .in_smaller(m_look[31:28]), .out_valid(l_valid), .out_ready(q_pop), .out_light(q_light), .ev_miss(l_miss),
        .ask_valid(l_ask), .ask_ready(l_ask_ready), .ask_addr(l_addr), .rvalid(l_rvalid), .rdata(tex_rdata));
      ask_share share (
        .clk(clk), .reset(reset), .a_ask(l_ask), .b_ask(x_ask), .a_ready(l_ask_ready), .b_ready(x_ask_ready),
        .a_addr(l_addr), .b_addr(x_addr), .a_rvalid(l_rvalid), .b_rvalid(x_rvalid),
        .ask(tex_ask), .ask_ready(tex_ask_ready), .addr(tex_addr), .rvalid(tex_rvalid));
      reg [1:0] misses;
      always @(posedge clk) misses <= {1'b0, x_miss} + {1'b0, l_miss};
      assign ev_miss = misses;
      texture_unit #(.PW(PW+2+AL)) texture (
        .clk(clk), .reset(reset), .in_start(m_look[25:0]), .in_squeezed(m_look[106]), .in_count_log(m_look[27:26]), .in_smaller(m_look[31:28]),
        .in_see_through(m_look[32]), .in_glows(m_look[33]),
        .in_level(m_level), .smooth(smooth), .in_block(m_data[PW-TL-2 -: 4]),
        .in_valid(m_valid && l_ready && m_go), .in_ready(x_ready), .in_skip(m_cooks), .in_fresh(m_fresh), .in_u(m_uv[15:0]), .in_v(m_uv[31:16]),
        .wide(wide), .in_rgb(m_rgb), .in_data({m_along, m_look[43], m_look[69:38] != 0, m_data}),
        .out_valid(x_valid), .out_ready(q_pop), .out_fresh(x_fresh), .out_hole(q_hole), .out_glow(q_glow), .out_rgb(q_rgb),
        .out_data({q_along, q_add, q_any, q_tile, q_opaque, q_block, q_addr, q_z, q_solid_z, q_sun, q_cov, q_layers}),
        .quiet(q_quiet), .ev_miss(x_miss),
        .ask_valid(x_ask), .ask_ready(x_ask_ready), .ask_addr(x_addr),
        .rvalid(x_rvalid), .rdata(tex_rdata));
    end else begin : g_plain
      assign x_ready_l = 1'b1;
      assign q_valid = m_valid;
      assign m_ready = q_pop;
      assign q_along = {AL{1'b0}};
      assign x_fresh = m_fresh;
      assign q_rgb   = {2'd0, m_rgb[23:16], 2'd0, m_rgb[15:8], 2'd0, m_rgb[7:0]};
      assign q_hole  = 1'b0;
      assign q_glow  = 1'b0;
      assign q_light = 24'd0;
      assign q_any   = 1'b0;
      assign q_add   = 1'b0;
      assign {q_tile, q_opaque, q_block, q_addr, q_z, q_solid_z, q_sun, q_cov, q_layers} = m_data;
      assign q_quiet = 1'b1;
      assign ev_miss = 2'd0;
      assign tex_ask = 1'b0;
      assign tex_addr = 32'd0;
    end
  endgenerate

  reg  [31:0] kept [0:15];           // the color, whether it's a hole instead, and whether it glows
  reg  [7:0]  extra;                 // clocks a color takes after its first
  reg         any_extra;
  reg  [7:0]  left;                  // clocks until this color is done
  reg         slow;                  // left isn't 0
  wire        reuse = !q_fresh;
  wire        fresh = q_valid && q_fresh;
  assign      q_pop = q_valid && (reuse || !slow) && (!q_waits || q_there || q_alike);

  wire [38:0]    q_color = q_alike ? q_same : q_late;
  reg            s_valid, s_opaque, s_hole, s_glow, s_any, s_add;
  reg [TL-1:0]   s_tile;
  reg [23:0]     s_light;
  reg [AW-1:0]   s_addr;
  reg [15:0]     s_z, s_solid_z;
  reg [3:0]      s_surface;
  wire [3:0]     t_surface4;
  delay #(.DW(4), .N(LIGHT)) hold_surface (.clk(clk), .d(s_surface), .q(t_surface4));
  reg [9:0]      s_cov;
  reg [5:0]      s_sun;
  reg [29:0]     s_rgb;
  reg            s_ticket;                   // the color is one
  reg [K*E-1:0] s_layers;
  reg            s_own, s_adds;              // glass: its recipe says how much it hides; it hides nothing
  reg [7:0]      s_hides;
  always @(posedge clk) begin
    s_valid <= !reset && q_pop;
    s_opaque <= q_opaque; s_tile <= q_tile; s_any <= q_any; s_add <= q_add; s_addr <= q_addr; s_z <= q_z; s_solid_z <= q_solid_z; s_cov <= q_cov; s_sun <= q_sun;
    {s_glow, s_hole, s_rgb} <= reuse && !(smooth && TEXTURE != 0) ? kept[q_block] : {q_glow, q_hole, q_rgb}; s_layers <= q_layers; s_light <= q_light;
    s_surface <= in_surface[q_tile];
    s_ticket <= q_cooks && !q_waits;
    if (q_cooks) begin
      s_any <= 1'b0; s_add <= 1'b0; s_glow <= 1'b0;
      {s_hole, s_sun, s_rgb} <= q_waits ? {q_color[38], q_color[37:32], q_color[29:0]} : {7'd0, {(30-TICKETS_LOG){1'b0}}, q_ticket};
    end
    s_own <= q_cooks && q_sun[1]; s_adds <= q_sun[0]; s_hides <= q_color[37:30];
    ev_color <= q_pop && fresh;
    if (q_pop && fresh) kept[q_block] <= {q_glow, q_hole, q_rgb};
    extra <= shade_clocks == 0 ? 8'd0 : shade_clocks - 8'd1; any_extra <= shade_clocks > 8'd1;
    if (fresh && slow) begin left <= left - 8'd1; slow <= left != 8'd1; end
    else begin left <= extra; slow <= any_extra; end
  end

  // --------------------------------------------------------------------- light
  // The color times the light, or with gloss the color plus the light, kept within 255. With bands, the brightest of the light's
  // three colors is first moved to the middle of its step, and the others along with it.
  //
  // With wide, colors come here with 510 for white, and are only kept within 1023. With squares, adding should be the root of
  // both squares together. That's close to the most of: either of them, and 7/8 of either with half of the other.
  localparam LIGHT = TEXTURE != 0 ? 6 : 3;          // clocks. Without light it only waits for how much glass hides, below
  localparam LW = 1+30+1+AW+16+6+2;                 // what goes along
  wire            t_valid4, t_opaque4, t_ticket4;
  wire [AW-1:0]   t_addr4;
  wire [15:0]     t_z4;
  wire            t_shadow4, t_glass4;
  wire [5:0]      t_sun4;
  wire [29:0]     t_rgb4;
  wire            lighting;
  generate
    if (TEXTURE != 0) begin : g_light
      reg  [6:1]  on;
      reg         glowA, glowB, addA, addB, add1, add2, add3;
      reg  [23:0] lightA, lightB, light1;
      reg  [29:0] rgbA, rgbB, rgb1, rgb4;
      reg  [7:0]  topA;
      reg  signed [8:0] byB;
      wire [7:0]  step = 8'd1 << bands, middle = (topA & ~(step - 8'd1)) | {1'b0, step[7:1]};
      function [7:0] move(input [7:0] c, input signed [8:0] by);
        reg signed [9:0] sum;
        begin sum = $signed({2'd0, c}) + {by[8], by}; move = sum[9] ? 8'd0 : sum[8] ? 8'd255 : sum[7:0]; end
      endfunction
      function [7:0] higher(input [7:0] a, input [7:0] b);
        higher = a > b ? a : b;
      endfunction
      function [9:0] upto(input [10:0] c);
        upto = wide ? (c[10] ? 10'd1023 : c[9:0]) : c[10:8] != 3'd0 ? 10'd255 : c[9:0];
      endfunction
      always @(posedge clk) begin
        on <= reset ? 6'd0 : {on[5:1], s_valid && !s_hole};
        topA <= higher(higher(s_light[7:0], s_light[15:8]), s_light[23:16]);
        rgbA <= s_rgb; lightA <= s_light; glowA <= s_glow || !s_any; addA <= s_add && s_any;
        byB <= bands == 3'd0 || addA ? 9'sd0 : $signed({1'b0, middle}) - $signed({1'b0, topA});
        rgbB <= rgbA; lightB <= lightA; glowB <= glowA; addB <= addA; add1 <= addB; add2 <= add1 && squares; add3 <= add2;
        for (j = 0; j < 3; j = j + 1) light1[j*8 +: 8] <= glowB ? {!addB, 7'd0} : move(lightB[j*8 +: 8], byB);
        rgb1 <= rgbB;
      end
      for (k = 0; k < 3; k = k + 1) begin : g_color
        wire [9:0]  c = rgb1[k*10 +: 10], l = wide ? {1'b0, light1[k*8 +: 8], 1'b0} : {2'd0, light1[k*8 +: 8]};
        reg  [17:0] lit2;
        reg  [10:0] a2, b2, lit3, most3;
        reg  [9:0]  more2, more3;
        always @(posedge clk) begin
          lit2 <= add1 ? {{1'b0, c} + {1'b0, l}, 7'd0} : {8'd0, c} * {10'd0, light1[k*8 +: 8]};
          a2 <= {1'b0, c} - {4'd0, c[9:3]} + {2'd0, l[9:1]}; b2 <= {1'b0, l} - {4'd0, l[9:3]} + {2'd0, c[9:1]};
          more2 <= c > l ? c : l; more3 <= more2;
          lit3 <= lit2[17:7]; most3 <= a2 > b2 ? a2 : b2;
          rgb4[k*10 +: 10] <= upto(!add3 ? lit3 : most3 > {1'b0, more3} ? most3 : {1'b0, more3});
        end
      end
      assign t_valid4 = on[6];
      wire [29:0] kept4;
      assign t_rgb4   = t_ticket4 ? kept4 : rgb4;         // tickets go around the light
      assign lighting = on != 0;
      delay #(.DW(LW), .N(LIGHT)) along (.clk(clk), .d({s_ticket, RECIPES != 0 ? s_rgb : 30'd0, s_opaque, s_addr, s_z, s_glow ? 6'd0 : s_sun, s_cov[9:8]}),
        .q({t_ticket4, kept4, t_opaque4, t_addr4, t_z4, t_sun4, t_shadow4, t_glass4}));
    end else begin : g_no_light
      reg  [LIGHT:1] on;
      always @(posedge clk) on <= reset ? {LIGHT{1'b0}} : {on[LIGHT-1:1], s_valid && !s_hole};
      assign t_valid4 = on[LIGHT];
      assign lighting = on != 0;
      delay #(.DW(LW), .N(LIGHT)) along (.clk(clk), .d({1'b0, s_rgb, s_opaque, s_addr, s_z, s_sun, s_cov[9:8]}),
        .q({t_ticket4, t_rgb4, t_opaque4, t_addr4, t_z4, t_sun4, t_shadow4, t_glass4}));
    end
  endgenerate

  // ----------------------------------------------------------------- how much
  // How much a see-through pixel hides, during the light. And after that, glass's color times its part: that's what it adds. Then a part of
  // it may be hidden, or something may come out on top of it, without the machine having to know what was multiplied by what.
  //   glass          adds its color times its opacity          hides that much
  //   added light    adds its color times its strength         hides nothing
  //   with a recipe  adds what the recipe says, times that     hides what the recipe says, times that
  // Something that adds and hides nothing isn't there.
  wire [8:0]      share1, share4;
  reg  [8:0]      part1;
  reg  [7:0]      hides1, cov1, cov2, cov3;
  reg             own1, own2, adds1, adds2;
  reg  [16:0]     hides2;
  share_of part_of_color (.clk(clk), .squares(squares), .amount(s_cov[7:0]), .share(share1));
  delay #(.DW(9), .N(LIGHT-1)) hold_share (.clk(clk), .d(share1), .q(share4));
  always @(posedge clk) begin
    part1 <= {1'b0, s_cov[7:0]} + {8'd0, s_cov[7]}; hides1 <= s_hides; cov1 <= s_cov[7:0]; own1 <= s_own && s_cov[8]; adds1 <= s_adds && s_cov[8];
    hides2 <= {9'd0, hides1} * {8'd0, part1}; cov2 <= cov1; own2 <= own1; adds2 <= adds1;
    cov3 <= own2 ? hides2[15:8] : adds2 ? 8'd0 : cov2;
  end
  reg  [2:1]      on6;
  reg  [29:0]     rgb5, rgb6;
  reg  [56:0]     product5;
  wire [56:0]     rounded5 = product5 + {3{19'd128}};
  reg             glass5;
  wire            ticket6, shadow6, glass6;
  wire [15:0]     z6, solid_z6;
  wire [7:0]      cov6;
  wire [K*E-1:0]  layers6;
  always @(posedge clk) begin
    on6 <= reset ? 2'd0 : {on6[1], t_valid4};
    rgb5 <= t_rgb4; glass5 <= t_glass4; rgb6 <= rgb5;
    for (i = 0; i < 3; i = i + 1) begin
      product5[i*19 +: 19] <= {9'd0, t_rgb4[i*10 +: 10]} * {10'd0, share4};
      if (glass5) rgb6[i*10 +: 10] <= rounded5[i*19+8 +: 10];
    end
  end
  delay #(.DW(8), .N(LIGHT-1)) hold_hides (.clk(clk), .d(cov3), .q(cov6));
  delay #(.DW(19), .N(2)) hold_z (.clk(clk), .d({t_ticket4, t_shadow4, t_glass4, t_z4}), .q({ticket6, shadow6, glass6, z6}));
  delay #(.DW(16+K*E), .N(LIGHT+2)) hold_layers (.clk(clk), .d({s_solid_z, s_layers}), .q({solid_z6, layers6}));

  // ----------------------------------------------------------- layers and write
  localparam INSERT = 11;   // layer_insert's delay
  // a tile's pixels are done for a while before they are written: see above
  delay #(.DW(1+TL), .N(LIGHT+2+INSERT-11)) hold_leave (.clk(clk), .d({s_valid, s_tile}), .q({leave, leave_tile}));
  reg  [INSERT:1] w;
  reg             w_opaque;
  wire            opaque_near;
  wire            merged;
  always @(posedge clk) w <= reset ? {INSERT{1'b0}} : {w[INSERT-1:1], on6[2] && !(glass6 && cov6 == 0 && rgb6 == 0)};
  wire [57:0]     item = { ticket6, shadow6, glass6, glass6, z6, cov6, rgb6};
  wire [56:0]     solid = { t_ticket4, t_sun4, t_surface4, t_z4, t_rgb4};
  layer_insert #(.K(K), .E(E)) insert (
    .clk(clk), .wide(wide), .squares(squares), .old_list(layers6), .solid_z(solid_z6),
    .item(item[E-1:0]), .new_list(layers_d), .merged(merged));
  delay #(.DW(1), .N(INSERT+1)) hold_opaque (.clk(clk), .d(t_opaque4), .q(opaque_near));
  always @(posedge clk) w_opaque <= opaque_near;
  delay #(.DW(AW+ES), .N(INSERT+2)) hold_write (
    .clk(clk), .d({t_addr4, solid[ES-1:0]}), .q({mem_waddr, solid_d}));
  assign solid_we  = w[INSERT] && w_opaque;
  assign layers_we = w[INSERT] && !w_opaque && !solid_only;
  assign ev_merged = layers_we && merged;

  assign idle = !(c_valid || t_valid || r_valid || p_valid || v != 0 || !n_quiet || m_valid || !q_quiet || s_valid || lighting || on6 != 0 || w != 0);
endmodule
