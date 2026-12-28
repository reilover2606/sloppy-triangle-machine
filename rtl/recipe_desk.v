// Where recipes meet the rest of the machine. It gives each triangle that has one a shelf (see pantry), takes pixels from the pixel pipes to the
// kitchen, and keeps the finished colors.
//
// A pixel is in the kitchen for hundreds of clocks. The pipes can't wait that long: a tile may not come in while there's a pixel at the same place
// ahead of it. But nothing ever looks at a color until the picture goes out, layers are only sorted by depth and one of two is kept. So a pipe
// leaves a ticket in the pixel memory, a number where the color goes later, and goes on. On the way out, tickets are turned into colors.
//
//   pixel pipe -> kitchen -> colors, by ticket -.
//       '-> pixel memory, with tickets ----------'-> scan_out
//
// Each pipe has 2^TICKETS_LOG tickets for each picture (a square of 64x64). Where they run out, its pixels wait for their colors after all. So do
// those of recipes that can say there's nothing, because what's behind them counts then, and glass, whose colors are multiplied and added up. The 512 last answers are kept for these.
module recipe_desk #(
  parameter PIPES = 2, parameter K = 2, parameter COOKS_LOG = 3, parameter TICKETS_LOG = 13,
  parameter PW = 165                         // a pixel, see below
) (
  input                 clk, reset,
  input                 forget,              // see pantry
  // triangles and shelves
  input                 tri_we, tri_cooks,
  input      [4:0]      tri_slot,
  input      [25:0]     tri_extras,
  input      [86:0]     tri_colors,          // 3 times {the sun's share, blue, green, red}
  output     [5:0]      shelf,
  output                room,
  input                 walking,
  input      [4:0]      walking_slot,
  input      [31:0]     slot_empty,
  input      [PIPES*12-1:0] look,
  input      [PIPES-1:0]    look_next,
  output     [PIPES*6-1:0]  know,
  // pixels: {shelf, material, glows, wide, first of its tile, block, halvings of the texture, that fit, for the block, x, y, z, v, u, pb, pa, b, a}
  input      [PIPES-1:0]    in_valid,
  output     [PIPES-1:0]    in_ready,
  input      [PIPES*PW-1:0] in,
  // colors for those that wait: how many of a pipe's are finished, and what each is, two clocks after its number
  output     [PIPES*(TICKETS_LOG+1)-1:0] finished,
  output     [PIPES-1:0]    old,             // that's still the last picture's
  input      [PIPES*9-1:0]  late_at,
  output     [PIPES*39-1:0] late,
  // the picture turns: another one is drawn from now on, and this one can go out when its last color is there
  input                 turn,
  output reg            waiting,
  output reg            all_there,           // for one clock
  // pixels on their way out, 3 clocks. {it's a ticket, 56 bits as in the pixel pipe}
  input      [PIPES*57-1:0]   solid_in,
  input      [PIPES*K*57-1:0] layers_in,
  output     [PIPES*56-1:0]   solid_out,
  output     [PIPES*K*56-1:0] layers_out,
  // memory, for the triangles and for textures: 64 bytes at a time
  output                 tri_ask, tex_ask,
  input                  tri_ask_ready, tex_ask_ready,
  output     [31:0]      tri_addr, tex_addr,
  input                  tri_rvalid, tex_rvalid,
  input      [127:0]     tri_rdata, tex_rdata,
  output                 ev_miss
);
  localparam TW = TICKETS_LOG + 1;
  genvar g, h;
  wire         load_valid;
  wire [2:0]   load_kind;
  wire [8:0]   load_at;
  wire [127:0] load;
  wire         k_ready, k_out, k_side, k_take;
  wire [5:0]   k_shelf;
  wire [38:0]  k_answer;

  // ------------------------------------------------- pixels wait here, and take turns
  wire [1:0]      f_valid, f_pop;
  wire [2*PW-1:0] f;
  reg             x_valid, x_side, last;
  reg  [PW-1:0]   x;
  wire            x_go = !x_valid || k_ready;
  wire            other = f_valid[1] && (!f_valid[0] || !last);          // the second pipe's goes
  assign          f_pop = {f_valid[1] && other && x_go, f_valid[0] && !other && x_go};
  wire [1:0]      came = {PIPES == 2 && in_valid[PIPES-1] && in_ready[PIPES-1], in_valid[0] && in_ready[0]};
  reg  [1:0]      came1;
  reg  [11:0]     came_shelf1;
  wire [23:0]  look2;
  wire [1:0]   look_next2;
  wire [11:0]  know2;
  assign       know = know2[PIPES*6-1:0];
  assign       look_next2 = {PIPES == 2 && look_next[PIPES-1], look_next[0]};
  generate for (g = 0; g < 2; g = g + 1) begin : g_door
    if (g < PIPES) begin : g_pipe
      wire none, full;
      assign f_valid[g] = !none;
      assign look2[g*12 +: 12] = look[g*12 +: 12];
      assign in_ready[g] = !full;
      sync_fifo #(.DW(PW), .LOG(3), .ROOM(1)) door (
        .clk(clk), .reset(reset), .push(in_valid[g] && !full), .pop(f_pop[g]), .din(in[g*PW +: PW]), .head(f[g*PW +: PW]), .empty(none), .quiet(), .nearly_full(full));
      always @(posedge clk) came_shelf1[g*6 +: 6] <= in[g*PW+PW-6 +: 6];
    end else begin : g_none
      assign f_valid[g] = 1'b0;
      assign look2[g*12 +: 12] = 12'd0;
      assign f[g*PW +: PW] = {PW{1'b0}};
      always @(posedge clk) came_shelf1[g*6 +: 6] <= 6'd0;
    end
  end endgenerate
  always @(posedge clk) begin
    came1 <= reset ? 2'd0 : came;
    if (x_go) begin x <= other ? f[PW +: PW] : f[0 +: PW]; x_side <= other; if (f_valid != 2'd0) last <= other; end
    if (reset) begin x_valid <= 1'b0; last <= 1'b0; end else if (x_go) x_valid <= f_valid != 2'd0;
  end

  pantry fetch (
    .clk(clk), .reset(reset), .forget(forget), .tri_we(tri_we), .tri_slot(tri_slot), .tri_cooks(tri_cooks), .tri_extras(tri_extras), .shelf(shelf), .room(room),
    .walking(walking), .walking_slot(walking_slot), .slot_empty(slot_empty), .came(came1), .came_shelf(came_shelf1), .went(k_out && k_take), .went_shelf(k_shelf),
    .look(look2), .look_next(look_next2), .know(know2), .load_valid(load_valid), .load_kind(load_kind), .load_at(load_at), .load(load),
    .ask_valid(tri_ask), .ask_ready(tri_ask_ready), .ask_addr(tri_addr), .rvalid(tri_rvalid), .rdata(tri_rdata));
  kitchen #(.COOKS_LOG(COOKS_LOG)) cooks (
    .clk(clk), .reset(reset), .load_in_valid(load_valid), .load_ready(), .load_in_kind(load_kind), .load_in_at(load_at), .load_in(load),
    .color_we(tri_we && tri_cooks), .color_at(shelf), .color(tri_colors),
    .in_valid(x_valid), .in_ready(k_ready), .in_side(x_side), .in_triangle(x[PW-1 -: 6]), .in_material(x[158:155]), .in_glows(x[154]), .in_wide(x[153]), .in_new(x[152]), .in_block(x[151:148]),
    .in_smaller(x[147:144]), .in_level(x[143:140]), .in_block_level(x[139:136]), .in_x(x[135:126]), .in_y(x[125:116]), .in_z(x[115:100]), .in_uv(x[99:68]),
    .in_pb(x[67:51]), .in_pa(x[50:34]), .in_b(x[33:17]), .in_a(x[16:0]),
    .out_valid(k_out), .out_ready(k_take), .out_side(k_side), .out_triangle(k_shelf), .out(k_answer), .ev_steps(), .ev_look(), .ev_miss(ev_miss), .ev_wait(),
    .ask_valid(tex_ask), .ask_ready(tex_ask_ready), .ask_addr(tex_addr), .rvalid(tex_rvalid), .rdata(tex_rdata));

  // --------------------------------------------------------------------- colors
  // They come out in the order their pixels went in, so each pipe's tickets are just counted. When the picture turns, a pipe's tickets start
  // over, and answers for the old ones still come.
  reg  [1:0]        closed;                  // the old picture's last ticket is known
  wire [1:0]        ends;
  assign            k_take = !ends[k_side];
  reg               page;                    // which half of the memory goes out
  always @(posedge clk) begin
    if (reset) begin waiting <= 1'b0; page <= 1'b1; all_there <= 1'b0; end
    else begin
      if (turn) begin waiting <= 1'b1; page <= !page; end else if (closed == 2'd0) waiting <= 1'b0;
      all_there <= waiting && !turn && closed == 2'd0;
    end
  end
  generate for (g = 0; g < 2; g = g + 1) begin : g_side
    if (g < PIPES) begin : g_pipe
      reg  [TW-1:0]   given, total, done;    // tickets
      reg             half, over;            // answers go there; there are more than fit
      assign          ends[g] = closed[g] && done == total;
      assign          finished[g*TW +: TW] = done;
      assign          old[g] = closed[g];
      wire            answer = k_out && k_take && k_side == g[0];
      reg             we, we_late, rest;     // rest: the picture's last ticket is the first of two
      reg  [TW-1:0]   at;
      reg  [38:0]     d;
      reg  [35:0]     first;
      // Two colors go into memory at a time, because that's how wide a large memory block is. They come in order, so the first just waits
      wire            put = (we && at[0]) || rest;
      wire [35:0]     mine = {d[37:32], d[29:0]};        // how much it hides only matters to those that wait
      wire [71:0]     pair = {mine, first};
      always @(posedge clk) begin
        if (we && !at[0]) first <= mine;
        rest <= !reset && ends[g] && !over && !done[TICKETS_LOG] && done[0];
        we <= answer && !over && !done[TICKETS_LOG]; we_late <= answer; at <= {half, done[TICKETS_LOG-1:0]}; d <= {k_answer[38:30], k_answer[9:0], k_answer[19:10], k_answer[29:20]};     // red on top, as in the pipes
        if (reset) begin given <= 0; total <= 0; done <= 0; half <= 1'b0; over <= 1'b0; closed[g] <= 1'b0; end
        else begin
          given <= turn ? 0 : given + {{TICKETS_LOG{1'b0}}, came[g]};
          if (turn) begin total <= given; closed[g] <= 1'b1; end else if (ends[g]) closed[g] <= 1'b0;
          if (ends[g]) begin done <= 0; half <= !half; over <= 1'b0; end
          else if (answer) begin done <= done + 1'b1; over <= over || done[TICKETS_LOG]; end
        end
      end
      reg  [38:0]     last_ones [0:511];
      reg  [38:0]     late1, late2;
      assign          late[g*39 +: 39] = late2;
      reg  [8:0]      late_to;
      always @(posedge clk) begin
        late_to <= done[8:0];
        if (we_late) last_ones[late_to] <= d;
        late1 <= last_ones[late_at[g*9 +: 9]]; late2 <= late1;
      end
      // a copy for each thing that a pixel can have
      for (h = 0; h <= K; h = h + 1) begin : g_copy
        wire [56:0]   one = h == K ? solid_in[g*57 +: 57] : layers_in[(g*K+h%K)*57 +: 57];
`ifndef YOSYS
        (* ram_style = "ultra" *)
`endif
        reg  [71:0]   colors [0:(1<<TICKETS_LOG)-1];
        reg  [71:0]   both2;
        reg  [TW-1:0] from;
        reg           which2;
        wire [35:0]   q2 = which2 ? both2[71:36] : both2[35:0];
        reg  [56:0]   one1, one2;
        reg  [55:0]   one3;
        always @(posedge clk) begin
          if (put) colors[at[TW-1:1]] <= pair;
          from <= {page, one[TICKETS_LOG-1:0]}; one1 <= one;
          both2 <= colors[from[TW-1:1]]; which2 <= from[0]; one2 <= one1;
          one3 <= !one2[56] ? one2[55:0] : h == K ? {q2[35:30], one2[49:30], q2[29:0]} : {one2[55:30], q2[29:0]};
        end
        if (h == K) begin : g_solid assign solid_out[g*56 +: 56] = one3; end
        else begin : g_layer assign layers_out[(g*K+h)*56 +: 56] = one3; end
      end
    end else begin : g_none
      assign ends[g] = 1'b0;
      always @(posedge clk) closed[g] <= 1'b0;
    end
  end endgenerate
endmodule
