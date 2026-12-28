// The machine, for a piece of 64x64 pixels of the picture: shapes, depth, see-through layers, textures, light and the corrector.
//
//   corners -> triangle_setup -> tile_walker (tests 8x8 pixels a clock) -> two pixel_lines, each with every second block -> memory -> pixel_finish
//
// How to use it: wait for ready_for_frame, then send triangles. Raise end_frame for a clock after the last one. While that piece comes out, the next
// one's triangles can be sent: frame_taken is high for a clock when one starts to come out, and the next one's x_first and y_first must be there then.
module square_machine #(parameter LW = 10) (
  input              clk, reset,
  input              single,          // no budget: every pixel gets a color of its own
  input              blend,           // textures are blended between texels, and not the nearest one
  input      [2:0]   wobbly,          // how far a triangle's corners may be off, see corner_snap
  input      [7:0]   colors,          // the budget: how far off a color may be, of 255, before the corrector goes there. From 1
  input      [9:0]   x_first, y_first,    // multiples of 64
  input      [9:0]   x_last, y_last,      // up to 63 more
  input              tri_valid,
  output             tri_ready,
  input      [47:0]  tri_x, tri_y, tri_z, // {c, b, a}
  input      [71:0]  tri_rgb,
  input      [LW-1:0] tri_look,           // {it only adds light, it's a shadow, how much it hides, or 0 for solid}
  input      [47:0]  tri_u, tri_v,    // texels, 4 fraction bits
  input      [35:0]  tri_tex,         // {glows, fine, has holes, correct for distance, which texture: see chip/sloppy.h, or 0}
  input      [91:0]  tri_light,       // {v, u, which light map, shine or veil, or 0}: 30, 30 and 32 bits of a triangle's record, see chip/sloppy.h
  input              end_frame,
  output             ready_for_frame,
  output             frame_taken,
  // the picture: each line has two pixels next to each other, every clock
  output     [1:0]   pix_valid,
  output     [23:0]  pix_at,          // {y, x} of the first of them
  output     [95:0]  pix_rgb,
  output     [35:0]  pix_back,        // see pixel_finish
  output             frame_done,
  input              pix_hold,        // a row of blocks, 64x8 pixels in 128 clocks, only starts when this is low,
  output             pix_row,         // and then this is high for a clock
  // textures: memory, 64 bytes at a time in 4 beats. Answers in order, and never refused. A reset forgets what was read
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  input              rvalid,
  input      [127:0] rdata,
  // what happened, for counting
  output             ev_tile,
  output     [1:0]   ev_visit, ev_skip, ev_merge, ev_wait, ev_back, ev_clash,
  output     [3:0]   ev_miss,
  output             ev_read,
  output             drawing
);
  localparam EW = 36, DW = 21, SL = 5, L = 49, BITS = 12;
  localparam BW = 40 + 6*EW + 6*DW + EW + 61 + 84 + 100 + 192 + 32 + 92 + 36 + LW + 120;
  localparam S_DRAW = 2'd0, S_FLUSH = 2'd1, S_WIPE = 2'd2;
  reg  [1:0] state;
  reg        front;
  assign     ready_for_frame = state == S_DRAW;
  assign     drawing = state != S_WIPE;

  wire setup_ready, setup_idle, q_empty, q_pop;
  wire [BW-1:0] t;
  assign tri_ready = setup_ready && state == S_DRAW;
  triangle_setup #(.EW(EW), .DW(DW), .LW(LW), .BW(BW)) setup (
    .clk(clk), .reset(reset), .wobbly(wobbly), .x_first(x_first), .x_last(x_last), .y_first(y_first), .y_last(y_last),
    .in_valid(tri_valid && state == S_DRAW), .in_ready(setup_ready), .in_x(tri_x), .in_y(tri_y), .in_z(tri_z), .in_rgb(tri_rgb), .in_look(tri_look), .in_u(tri_u), .in_v(tri_v), .in_tex(tri_tex), .in_light(tri_light),
    .out_empty(q_empty), .out_pop(q_pop), .out_data(t), .idle(setup_idle));
  wire [9:0]      x0, x1, y0, y1;
  wire [3*EW-1:0] e_first, bias;
  wire [3*DW-1:0] dex, dey;
  wire [EW-1:0]   area;
  wire [40:0]     recip;
  wire [41:0]     slopes, uvz_slopes;
  wire [19:0]     size;
  wire [99:0]     uv_slopes;
  wire [191:0]    uv;
  wire [35:0]     tex;
  wire [91:0]     light;
  wire [31:0]     ends;
  wire [LW-1:0]   look;
  wire [47:0]     z;
  wire [71:0]     rgb;
  assign {x0, x1, y0, y1, e_first, bias, dex, dey, area, size, recip, uvz_slopes, slopes, uv_slopes, uv, ends, light, tex, look, z, rgb} = t;

  wire            tile_valid, tile_ready, walker_idle, slot_we, tile_added;
  wire [SL-1:0]   slot, slot_filled, slot_added, tile_slot;
  reg             slot_free;
  wire [63:0]     tile_mask;
  wire [6:0]      tile_x, tile_y;
  wire [3*EW-1:0] tile_e;
  tile_walker #(.EW(EW), .DW(DW), .SL(SL)) walker (
    .clk(clk), .reset(reset), .tri_empty(q_empty), .tri_pop(q_pop), .x0(x0), .x1(x1), .y0(y0), .y1(y1), .e_first(e_first), .bias(bias), .dex(dex), .dey(dey),
    .tile_valid(tile_valid), .tile_ready(tile_ready), .tile_mask(tile_mask), .tile_x(tile_x), .tile_y(tile_y), .tile_e(tile_e),
    .tile_slot(tile_slot), .slot(slot), .slot_we(slot_we), .slot_filled(slot_filled), .slot_free(slot_free),
    .tile_added(tile_added), .slot_added(slot_added), .idle(walker_idle), .walking(), .walking_slot(), .tile_tested(ev_tile));

  // Its numbers go to both lines, which can be far away, so they get a clock for that. Each line has its own copy of where to put them. See tri_field
  (* keep *) reg [1:0]    line_we;
  (* keep *) reg [SL-1:0] line_slot0, line_slot1;
  reg  [3*DW-1:0] far_dex;
  reg  [3*DW-1:0] far_dey;
  reg  [EW-1:0] far_area;
  reg  [41-1:0] far_recip;
  reg  [42-1:0] far_slopes;
  reg  [32-1:0] far_ends;
  reg  [48-1:0] far_z;
  reg  [72-1:0] far_rgb;
  reg  [LW-1:0] far_look;
  reg  [36-1:0] far_tex;
  reg  [192-1:0] far_uv;
  reg  [100-1:0] far_uv_slopes;
  reg  [42-1:0] far_uvz_slopes;
  reg  [92-1:0] far_light;
  reg  [20-1:0] far_size;
  always @(posedge clk) begin
    line_we <= {2{slot_we}}; line_slot0 <= slot_filled; line_slot1 <= slot_filled;
    far_dex <= dex; far_dey <= dey; far_area <= area; far_recip <= recip; far_slopes <= slopes; far_ends <= ends; far_z <= z; far_rgb <= rgb; far_look <= look; far_tex <= tex; far_uv <= uv; far_uv_slopes <= uv_slopes; far_uvz_slopes <= uvz_slopes; far_light <= light; far_size <= size;
  end

  // How many blocks of each slot's triangle aren't finished. A slot is free again at 0.
  reg  [6:0]      left_of [0:(1<<SL)-1];
  wire [3:0]      gone;
  wire [4*SL-1:0] gone_slot;
  integer j;
  always @(posedge clk) begin
    for (j = 0; j < (1 << SL); j = j + 1)
      left_of[j] <= reset ? 7'd0 : left_of[j] + {6'd0, tile_added && slot_added == j[SL-1:0]}
        - {6'd0, gone[0] && gone_slot[0 +: SL] == j[SL-1:0]} - {6'd0, gone[1] && gone_slot[SL +: SL] == j[SL-1:0]}
        - {6'd0, gone[2] && gone_slot[2*SL +: SL] == j[SL-1:0]} - {6'd0, gone[3] && gone_slot[3*SL +: SL] == j[SL-1:0]};
    slot_free <= !reset && left_of[slot] == 0;
  end

  // ------------------------------------------------ the lines, and the way out: every square of the other picture, two pixels at a time
  wire            owner = tile_x[0] ^ tile_y[0];
  wire [1:0]      l_ready, l_idle;
  assign          tile_ready = l_ready[owner];
  wire            turn;
  reg             out_busy, muted;
  reg  [9:0]      out_count;                // {square, its lower half}
  reg  [8:0]      v_out;
  wire            out_go = out_busy && (out_count[6:0] != 7'd0 || muted || !pix_hold);
  assign          pix_row = out_go && out_count[6:0] == 7'd0 && !muted;
  reg             all_out;
  wire [9:0]      out_late;                 // when its pixels are here
  wire [9:0]      out_end;                  // and when they're finished
  delay #(.DW(10), .N(2)) out_1 (.clk(clk), .d(out_count), .q(out_late));
  delay #(.DW(10), .N(6)) out_2 (.clk(clk), .d(out_late), .q(out_end));
  // the lines' own small stores ask a larger one, and that asks memory
  wire [3:0]      l_ask, l_ask_ready, l_rvalid;            // {the second line's light, textures, the first one's}
  wire [127:0]    l_addr;
  wire [511:0]    l_data, s_data;
  wire            s_ask, s_ready, s_valid;
  wire [31:0]     s_addr;
  store_share share (
    .clk(clk), .reset(reset), .asks(l_ask), .ready(l_ask_ready), .addrs(l_addr), .valid(l_rvalid), .data(l_data),
    .ask(s_ask), .ask_ready(s_ready), .addr(s_addr), .s_valid(s_valid), .s_data(s_data));
  texture_store store (
    .clk(clk), .reset(reset), .ask(s_ask), .ask_ready(s_ready), .addr(s_addr), .out_valid(s_valid), .out_data(s_data), .ev_miss(ev_read),
    .m_ask(ask_valid), .m_ask_ready(ask_ready), .m_addr(ask_addr), .m_rvalid(rvalid), .m_rdata(rdata));
  genvar g, h;
  generate
    for (g = 0; g < 2; g = g + 1) begin : g_line
      wire [63:0]    out_depths;
      wire [95:0]    out_rgb;
      wire [8*L-1:0] out_layers;
      pixel_line #(.EW(EW), .DW(DW), .SL(SL), .LW(LW), .L(L), .BITS(BITS)) line (
        .clk(clk), .reset(reset), .single(single), .blend(blend), .colors(colors), .tile_valid(tile_valid && owner == g[0]), .tile_ready(l_ready[g]), .tile_mask(tile_mask),
        .tile_x(tile_x[2:0]), .tile_y(tile_y[2:0]), .tile_e(tile_e), .tile_slot(tile_slot), .gone(gone[2*g +: 2]), .gone_slot(gone_slot[2*SL*g +: 2*SL]),
        .tri_we(line_we[g]), .tri_slot(g == 0 ? line_slot0 : line_slot1), .dex(far_dex), .dey(far_dey), .area(far_area), .recip(far_recip), .slopes(far_slopes), .ends(far_ends), .z(far_z), .rgb(far_rgb), .look(far_look),
        .tex(far_tex), .uv(far_uv), .uv_slopes(far_uv_slopes), .uvz_slopes(far_uvz_slopes), .light(far_light), .size(far_size),
        .ask_valid(l_ask[2*g +: 2]), .ask_ready(l_ask_ready[2*g +: 2]), .ask_addr(l_addr[g*64 +: 64]), .rvalid(l_rvalid[2*g +: 2]), .rdata(l_data),
        .fresh(turn), .front(front), .out_wipe(v_out[1] && out_late[0]), .out_waddr(out_late[9:1]), .out_raddr(out_count[9:1]),
        .out_depths(out_depths), .out_rgb(out_rgb), .out_layers(out_layers), .idle(l_idle[g]),
        .ev_visit(ev_visit[g]), .ev_merge(ev_merge[g]), .ev_wait(ev_wait[g]), .ev_skip(ev_skip[g]), .ev_back(ev_back[g]), .ev_clash(ev_clash[g]), .ev_miss(ev_miss[2*g +: 2]));
      for (h = 0; h < 2; h = h + 1) begin : g_finish
        localparam UP = 32 + 16*h, UC = 48 + 24*h, UL = 4*L + 2*L*h;
        pixel_finish #(.L(L)) finish (.clk(clk), .z(out_late[0] ? out_depths[UP +: 16] : out_depths[16*h +: 16]), .rgb(out_late[0] ? out_rgb[UC +: 24] : out_rgb[24*h +: 24]),
          .layers(out_late[0] ? out_layers[UL +: 2*L] : out_layers[2*L*h +: 2*L]), .out_rgb(pix_rgb[(2*g+h)*24 +: 24]), .out_back(pix_back[(2*g+h)*9 +: 9]));
      end
      // {block row 3, block column / 2, square row, square column, half}. Which of the two columns it is goes by the row and the line
      assign pix_at[g*12 +: 12] = {out_end[9:7], out_end[4:3], out_end[0], out_end[6:5], out_end[7] ^ g[0], out_end[2:1], 1'b0};
      assign pix_valid[g] = v_out[7] && !muted;
    end
  endgenerate
  assign frame_done = all_out;

  // A piece starts to come out when everything's quiet for a few clocks and the last one is out
  reg  [3:0] still;
  reg  [1:0] wipes;                         // after a reset both pictures come out once without being shown, which empties them
  wire       quiet = setup_idle && walker_idle && (&l_idle) && !out_busy && v_out == 9'd0;
  assign     turn = state != S_DRAW && (&still);
  assign     frame_taken = turn && state == S_FLUSH;
  always @(posedge clk) begin
    still <= reset || turn || state == S_DRAW || !quiet ? 4'd0 : {still[2:0], 1'b1};
    v_out <= reset ? 9'd0 : {v_out[7:0], out_go};
    all_out <= !reset && v_out[7] && (&out_end) && !muted;
    if (turn) begin out_count <= 10'd0; muted <= state == S_WIPE; end else if (out_go) out_count <= out_count + 10'd1;
    if (reset) begin state <= S_WIPE; wipes <= 2'd0; front <= 1'b0; out_busy <= 1'b0; muted <= 1'b1; end
    else begin
      if (turn) begin front <= !front; out_busy <= 1'b1; end else if (out_go && (&out_count)) out_busy <= 1'b0;
      case (state)
        S_DRAW:  if (end_frame) state <= S_FLUSH;
        S_FLUSH: if (turn) state <= S_DRAW;
        default: if (turn) begin wipes <= wipes + 2'd1; if (wipes == 2'd1) state <= S_DRAW; end
      endcase
    end
  end
endmodule
