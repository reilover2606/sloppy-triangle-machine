// Colors pixels by recipes, see engine/recipe.h: pixels go in with their place in the triangle, and colors come out in the same order.
//
//   pixels -> a line for each cook -> what each brings along (the corners' numbers, blended) -> a thread of a cook -> in order again
//        or a new block -> the same                                                           cooks <-> cook_texture <-> memory
//
// With coarser colors, pixels of a tile share blocks. A recipe's first part then runs once for each of those, in a thread of its own, and its pixels go to
// the same cook, where they can read what it worked out.
//
// Before a triangle's pixels come, its corners must be in one of 64 slots, and its material in one of 16. Neither may change while pixels
// that go by it are inside: a slot is free again when the last pixel that goes by it is out. See pantry.
//
// Pixels can come from two sides, each with triangles, tiles and blocks of its own. For that there must be at least two cooks.
module kitchen #(
  parameter COOKS_LOG = 3,           // 0 to 3
  parameter LINE_LOG = 7,            // pixels in line for each cook, while their blocks are worked out: 128
  parameter LINES_LOG = 8            // see cook_texture
) (
  input              clk, reset,
  // recipes, materials and triangles. kind 0: a step at at (512 of them).
  // 1: a material's four numbers, at {material, which}: c0 to c7, then the recipe's own. 2: its images, 32 bits each as in a triangle's record.
  // 3: its recipe {own_sun, what a pixel needs, what a block needs, it has a part for blocks, where a pixel's part is, a block's}
  // 4: a triangle's corners, 3 times in3 to in0: a quarter at {triangle, which}, 128 bits each. And apart from that their colors, 3 times {sun, blue, green, red}
  // It's there for pixels that come two clocks later.
  input              load_in_valid,
  output             load_ready,
  input      [2:0]   load_in_kind,
  input      [8:0]   load_in_at,
  input      [127:0] load_in,
  input              color_we,
  input      [5:0]   color_at,
  input      [86:0]  color,
  // pixels
  input              in_valid,
  output             in_ready,
  input              in_side,
  input              in_new,         // the first of its triangle in this tile, or all pixels have their own color
  input      [3:0]   in_block,
  input      [5:0]   in_triangle,
  input      [3:0]   in_material,
  input      [16:0]  in_a, in_b,     // how much of corners 0 and 1 there is, of 65536: on the screen
  input      [16:0]  in_pa, in_pb,   // and in the triangle, if it's correct for distance
  input      [31:0]  in_uv,          // {v, u}, 1/16 texel
  input      [3:0]   in_smaller,     // the texture's halvings from 1024x1024
  input      [3:0]   in_level, in_block_level,       // and those that fit here, for a pixel and for its block
  input              in_glows, in_wide,
  input      [9:0]   in_x, in_y,
  input      [15:0]  in_z,
  // colors
  output             out_valid,
  input              out_ready,
  output             out_side,
  output     [5:0]   out_triangle,
  output     [38:0]  out,            // {there's nothing, the sun's share or how much it hides (8 bits), blue, green, red}
  output reg [3:0]   ev_steps,       // steps done in this clock
  output             ev_look, ev_miss,
  output reg [2:0]   ev_wait,        // why no pixel started: {no thread for any, too many on their way already; and whether there's no number left}
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  input              rvalid,
  input      [127:0] rdata
);
  localparam N = 1 << COOKS_LOG, CL = COOKS_LOG == 0 ? 1 : COOKS_LOG, GROUPS = COOKS_LOG == 0 ? 1 : 2;
  genvar g;
  integer i;

  // -------------------------------------------------------------- what's loaded
  reg          load_valid;
  reg  [2:0]   load_kind;
  reg  [8:0]   load_at;
  reg  [127:0] load;
  always @(posedge clk) begin load_valid <= !reset && load_in_valid; load_kind <= load_in_kind; load_at <= load_in_at; load <= load_in; end
  // wide and short: not worth memory blocks. A slot is never written while it's read
  localparam EN = GROUPS + 1;                // who reads corners: a new pixel, and the entrances
  wire [5:0]   read_at [0:EN-1];
  wire [566:0] corners [0:EN-1];
  generate for (g = 0; g < EN; g = g + 1) begin : g_corners
    (* no_rw_check, ram_style = "distributed" *) reg [127:0] in0 [0:63];
    (* no_rw_check, ram_style = "distributed" *) reg [127:0] in1 [0:63];
    (* no_rw_check, ram_style = "distributed" *) reg [127:0] in2 [0:63];
    (* no_rw_check, ram_style = "distributed" *) reg [95:0]  in3 [0:63];
    (* no_rw_check, ram_style = "distributed" *) reg [86:0]  colors [0:63];
    assign corners[g] = {colors[read_at[g]], in3[read_at[g]], in2[read_at[g]], in1[read_at[g]], in0[read_at[g]]};
    always @(posedge clk) begin
      if (load_valid && load_kind == 3'd4) case (load_at[1:0])
        2'd0: in0[load_at[7:2]] <= load;
        2'd1: in1[load_at[7:2]] <= load;
        2'd2: in2[load_at[7:2]] <= load;
        default: in3[load_at[7:2]] <= load[95:0];
      endcase
      if (color_we) colors[color_at] <= color;
    end
  end endgenerate
  assign       read_at[0] = in_triangle;
  (* no_rw_check *) reg [35:0] recipes [0:15];       // {own_sun, a pixel's needs, a block's, it has a block's part, a pixel's start, a block's}
  (* no_rw_check *) reg [30:0] images [0:63];
  always @(posedge clk) if (load_valid) case (load_kind)
    3'd2: images[load_at[5:0]] <= {load[31:6], load[4:0]};
    3'd3: recipes[load_at[3:0]] <= load[35:0];
    default: ;
  endcase

  // ------------------------------------------------------------ cooks, from outside
  wire [N-1:0] c_free, c_room, c_done, c_ask, c_step;
  wire [4:0]   c_thread [0:N-1];
  wire [31:0]  c_soon [0:N-1];
  wire [5:0]   c_count [0:N-1];
  wire [47:0]  c_answer [0:N-1];
  wire [65:0]  c_asked [0:N-1];
  // The one with the fewest pixels, in threads and in line, gets the next block, or pixel without one
  // It's a tournament: a round each clock. So it's a few clocks old, which only makes the choice a bit worse
  wire [CL-1:0] best;
  reg  [CL-1:0] quietest;
  reg  [9:0]   busy_with [0:N-1], held [0:N-1];
  generate for (g = 0; g < 2*N - 1; g = g + 1) begin : g_match      // the first is the final, and the last N are the cooks
    wire [9:0]    load_of;
    wire [CL-1:0] who;
    if (g >= N - 1) begin : g_cook
      localparam ME = g - (N - 1);
      assign load_of = busy_with[ME]; assign who = ME[CL-1:0];
    end else begin : g_two
      reg  [CL+9:0] won;
      wire          second = g_match[2*g+2].load_of < g_match[2*g+1].load_of;
      assign {who, load_of} = won;
      always @(posedge clk) won <= second ? {g_match[2*g+2].who, g_match[2*g+2].load_of} : {g_match[2*g+1].who, g_match[2*g+1].load_of};
    end
  end endgenerate
  assign       best = g_match[0].who;
  reg          quiet_free;                   // it has a thread for a block, and which
  reg  [4:0]   quiet_thread;
  wire [N-1:0] c_take;
  always @(posedge clk) begin quietest <= best; quiet_free <= !reset && c_free[best] && c_room[best] && !c_take[best]; quiet_thread <= c_thread[best]; end
  wire         load_put = load_valid && load_kind == 3'd1;       // goes first

  // ------------------------------------------- in: does its block have a thread yet?
  // A block starts as soon as its first pixel is here. The pixels themselves then wait in line, so that the block is done when they get a thread
  localparam PW = 160;                       // {triangle, material, glows, wide, smaller, level, block's level, x, y, z, v, u, pb, pa, b, a}
  reg          p_valid, p_side, p_new, p_have;       // p_have: its block has a thread
  reg  [3:0]   p_block;
  reg  [PW-1:0] p;
  reg  [566:0] p_corners;
  reg  [35:0]  p_recipe;
  reg  [31:0]  have;                         // for each side: blocks its triangle has colored in its tile
  reg  [CL+4:0] where [0:31];                // and in which cook's which thread
  // A new block gets what it needs from a copy of its first pixel, so that others can come in meanwhile
  reg          b_valid;
  reg  [7:0]   b_needs;
  reg  [CL+4:0] b_at;
  reg  [PW-1:0] b;
  reg  [566:0] b_corners;
  reg  [35:0]  b_recipe;
  reg  [9:0]   number, first_out;            // of pixels, so that they come out in order
  wire         no_number = number[9] != first_out[9] && number[8:0] == first_out[8:0];
  wire [N-1:0] line_full;
  wire         blocks = p_recipe[18];
  wire         fresh_block = p_valid && blocks && !p_have;
  wire         take_block = fresh_block && !load_put && quiet_free && (!b_valid || block_ends);
  wire         block_goes = b_valid && !load_put;                 // from the clock after
  wire [7:0]   block_left = b_needs;
  wire [7:0]   block_others = block_left & (block_left - 8'd1);  // without the one that goes now
  wire         block_ends = block_goes && block_others == 8'd0;
  wire [CL+4:0] block_at = b_at;
  wire [CL+4:0] home = blocks ? where[{p_side, p_block}] : {quietest, 5'd0};
  wire         enter = p_valid && !no_number && !line_full[home[CL+4:5]] && !fresh_block;
  wire         close = enter && p_new && !blocks || take_block && p_new;        // those of the last tile get no more pixels
  assign       in_ready = !p_valid || enter;
  assign       load_ready = 1'b1;
  always @(posedge clk) begin
    if (take_block) begin p_new <= 1'b0; p_have <= 1'b1; end
    if (in_valid && in_ready) begin
      p_have <= !in_new && have[{in_side, in_block}] && !(p_valid && p_side == in_side && p_new && !blocks); p_side <= in_side;
      p_new <= in_new; p_block <= in_block; p_corners <= corners[0]; p_recipe <= recipes[in_material];
      p <= {in_triangle, in_material, in_glows, in_wide, in_smaller, in_level, in_block_level, in_x, in_y, in_z, in_uv, in_pb, in_pa, in_b, in_a};
    end
    if (take_block) begin where[{p_side, p_block}] <= {quietest, quiet_thread}; b_at <= {quietest, quiet_thread}; b <= p; b_corners <= p_corners; b_recipe <= p_recipe; end
    if (take_block) b_needs <= p_recipe[26:19]; else if (block_goes) b_needs <= block_others;
    if (reset) begin p_valid <= 1'b0; have <= 32'd0; b_valid <= 1'b0; end
    else begin
      if (in_ready) p_valid <= in_valid;
      if (take_block) b_valid <= 1'b1; else if (block_ends) b_valid <= 1'b0;
      if (take_block) have[16*p_side +: 16] <= (p_new ? 16'd0 : have[16*p_side +: 16]) | 16'd1 << p_block;
      else if (enter && p_new && !blocks) have[16*p_side +: 16] <= 16'd0;
    end
  end

  // ------------------------------------------------------- out: a thread for itself
  // Pixels are kept by their numbers, and each cook has a line of those. One that has a thread for its first one is picked, and then the pixel is read
  reg  [PW-1:0] pixels_in [0:511];
  reg  [6:0]   whose [0:511];                // {side, triangle}, until they're out
  wire [N-1:0] c_waits;
  wire [14:0]  c_first [0:N-1];              // {of a block, its thread, number}
  wire [N-1:0] c_picked;
  wire [CL-1:0] pick;
  reg  [CL-1:0] picked;
  wire         any_pick;
  wire [N-1:0] c_can;
  wire [GROUPS-1:0] room;                    // at that cook's entrance
  next_of #(.N(N), .W(CL)) next_pick (.wants(c_can), .last(picked), .turn(pick), .any(any_pick));
  wire         take_self = any_pick && !take_block;
  reg          k1, k2;
  reg  [CL+4:0] at1, at2;
  reg  [14:0]  first1, first2;
  reg  [PW-1:0] read2;
  generate for (g = 0; g < N; g = g + 1) begin : g_line
    wire none;
    assign c_waits[g] = !none;
    assign c_can[g] = due && c_free[g] && room[g % GROUPS];
    // Waiting costs nothing in line, and a thread at the cook. So a pixel goes there when its block is about to be done
    reg  due;
    always @(posedge clk) due <= !reset && !none && !c_picked[g] && (!c_first[g][14] || c_soon[g][c_first[g][13:9]]);
    assign c_take[g] = c_picked[g] || (take_block && quietest == g[CL-1:0]);
    assign c_picked[g] = take_self && pick == g[CL-1:0];
    sync_fifo #(.DW(15), .LOG(LINE_LOG), .ROOM(2), .STYLE("distributed")) line (
      .clk(clk), .reset(reset), .push(enter && home[CL+4:5] == g[CL-1:0]), .pop(c_picked[g]), .din({blocks, home[4:0], number[8:0]}), .head(c_first[g]), .empty(none), .quiet(), .nearly_full(line_full[g]));
    always @(posedge clk) begin
      held[g] <= reset ? 10'd0 : held[g] + {9'd0, enter && home[CL+4:5] == g[CL-1:0]} - {9'd0, c_pop[g]};
      busy_with[g] <= {held[g][9] || !c_room[g], held[g][8:0]} + {4'd0, 6'd32 - c_count[g]};       // one that can't take a block comes last
    end
  end endgenerate
  always @(posedge clk) begin
    if (enter) begin pixels_in[number[8:0]] <= p; whose[number[8:0]] <= {p_side, p[PW-1 -: 6]}; end
    if (take_self) picked <= pick;
    ev_wait <= reset || take_self ? 3'd0 : {c_waits != {N{1'b0}} && !any_pick, any_pick, no_number};
    at1 <= {pick, c_thread[pick]}; first1 <= c_first[pick]; at2 <= at1; first2 <= first1; read2 <= pixels_in[first1[8:0]];
    if (reset) begin k1 <= 1'b0; k2 <= 1'b0; picked <= {CL{1'b0}}; number <= 10'd0; end
    else begin k1 <= take_self; k2 <= k1; number <= number + {9'd0, enter}; end
  end
  // Two entrances bring them in, each for every other cook. Something for a block goes first
  wire [GROUPS-1:0] e_put, e_start, e_pixel_we;
  wire [CL+8:0] e_at [0:GROUPS-1];
  wire [71:0]  e_value [0:GROUPS-1];
  wire [CL-1:0] e_cook [0:GROUPS-1];
  wire [41:0]  e_with [0:GROUPS-1];
  wire [CL+4:0] e_pixel_at [0:GROUPS-1];
  wire [40:0]  e_pixel [0:GROUPS-1];
  wire         load_put7;
  reg  [6:0]   load_puts;
  assign       load_put7 = load_puts[6];
  always @(posedge clk) load_puts <= reset ? 7'd0 : {load_puts[5:0], load_put};
  generate for (g = 0; g < GROUPS; g = g + 1) begin : g_entrance
    wire [5:0]   triangle;
    assign       read_at[g+1] = triangle;
    wire [3:0]   material;
    cook_entrance #(.CL(CL), .PW(PW)) entrance (
      .clk(clk), .reset(reset), .load_put(load_put), .load_at(load_at[7:0]), .load(load[71:0]),
      .block_goes(block_goes && block_at[5] == g[0] || block_goes && GROUPS == 1), .block_ends(block_ends), .block_at(block_at), .block_left(block_left), .block(b), .block_corners(b_corners), .block_recipe(b_recipe),
      .picked(k2 && (at2[5] == g[0] || GROUPS == 1)), .pick(take_self && (GROUPS == 1 || pick[0] == g[0])), .room(room[g]), .in({at2, first2, read2}),
      .triangle(triangle), .material(material), .corners(corners[g+1]), .recipe(recipes[material]),
      .put(e_put[g]), .put_at(e_at[g]), .value(e_value[g]), .start(e_start[g]), .start_cook(e_cook[g]), .start_with(e_with[g]),
      .pixel_we(e_pixel_we[g]), .pixel_at(e_pixel_at[g]), .pixel(e_pixel[g]));
  end endgenerate

  // ------------------------------------------------------------------- textures
  wire [40:0]  pixel_of [0:GROUPS-1];
  generate for (g = 0; g < GROUPS; g = g + 1) begin : g_pixels
    reg [40:0] pixels [0:(32<<CL)-1];        // {glows, halvings that fit, the texture's, v, u}, for each thread
    always @(posedge clk) if (e_pixel_we[g]) pixels[e_pixel_at[g]] <= e_pixel[g];
    assign pixel_of[g] = pixels[{x_cook, x_ask[65:61]}];
  end endgenerate
  wire         x_ready;
  reg          x_valid;
  reg  [CL-1:0] turn;
  wire [CL-1:0] turn_next;                   // the next cook that asks
  wire         any;
  reg  [65:0]  x_ask;
  reg  [CL-1:0] x_cook;
  wire         x_go = !x_valid || x_ready;
  next_of #(.N(N), .W(CL)) next_ask (.wants(c_ask), .last(turn), .turn(turn_next), .any(any));
  reg          y_valid;
  reg  [CL+6:0] y_who;                       // {cook, thread, image}
  reg  [30:0]  y_image;
  reg          y_first, y_at_uv;
  reg  [53:0]  y_place;
  reg  [40:0]  y_pixel;
  wire         y_ready;
  wire         y_go = !y_valid || y_ready;
  assign       x_ready = y_go;
  assign       ev_look = y_valid && y_ready;
  always @(posedge clk) begin
    if (x_go) begin x_ask <= c_asked[turn_next]; x_cook <= turn_next; if (any) turn <= turn_next; end
    if (y_go) begin
      y_who <= {x_cook, x_ask[65:61], x_ask[56:55]}; y_image <= images[{x_ask[60:57], x_ask[56:55]}]; y_first <= x_ask[56:55] == 2'd0; y_at_uv <= x_ask[54]; y_place <= x_ask[53:0];
      y_pixel <= pixel_of[GROUPS == 1 ? 0 : x_cook[0]];
    end
    if (reset) begin x_valid <= 1'b0; y_valid <= 1'b0; turn <= {CL{1'b0}}; end
    else begin if (x_go) x_valid <= any; if (y_go) y_valid <= x_valid; end
  end
  wire         back_valid;
  wire [CL+6:0] back_who;
  wire [51:0]  back_texel;
  cook_texture #(.TW(CL+7), .LINES_LOG(LINES_LOG)) texture (
    .clk(clk), .reset(reset), .in_valid(y_valid), .in_ready(y_ready), .in_who(y_who), .in_image(y_image), .in_first(y_first), .in_at_uv(y_at_uv), .in_place(y_place), .in_pixel(y_pixel),
    .out_valid(back_valid), .out_who(back_who), .out(back_texel), .ev_miss(ev_miss), .ask_valid(ask_valid), .ask_ready(ask_ready), .ask_addr(ask_addr), .rvalid(rvalid), .rdata(rdata));

  // ---------------------------------------------------------------------- cooks
  wire [N-1:0] c_pop;
  reg          step_we;
  reg  [8:0]   step_at;
  reg  [63:0]  step;
  always @(posedge clk) begin step_we <= load_valid && load_kind == 3'd0; step_at <= load_at; step <= load[63:0]; end
  generate for (g = 0; g < N; g = g + 1) begin : g_cook
    localparam H = g % GROUPS;
    cook one (
      .clk(clk), .reset(reset), .step_we(step_we), .step_at(step_at), .step_in(step),
      .put_we(load_put7 || (e_put[H] && e_at[H][CL+8:9] == g[CL-1:0])), .put_at(e_at[H][8:0]), .put(e_value[H]),
      .free(c_free[g]), .free_thread(c_thread[g]), .free_count(c_count[g]), .take(c_take[g]), .take_block(take_block), .room_for_block(c_room[g]),
      .another(enter && blocks && home[CL+4:5] == g[CL-1:0]), .soon(c_soon[g]), .another_parent(home[4:0]), .take_side(p_side), .close(close), .close_side(p_side),
      .start(e_start[H] && e_cook[H] == g[CL-1:0]), .start_thread(e_with[H][41:37]), .start_parent(e_with[H][36:32]), .start_block(e_with[H][31]), .start_child(e_with[H][30]),
      .start_material(e_with[H][29:26]), .start_pc(e_with[H][25:17]), .start_out(e_with[H][16:0]),
      .ask_valid(c_ask[g]), .ask(c_asked[g]), .ask_pop(x_go && any && turn_next == g[CL-1:0]),
      .back_valid(back_valid && back_who[CL+6:7] == g[CL-1:0]), .back_thread(back_who[6:0]), .back(back_texel),
      .done_valid(c_done[g]), .done(c_answer[g]), .done_pop(c_pop[g]), .ev_step(c_step[g]));
  end endgenerate
  reg  [3:0]   step_count;
  always @* begin step_count = 4'd0; for (i = 0; i < N; i = i + 1) step_count = step_count + {3'd0, c_step[i]}; end
  always @(posedge clk) ev_steps <= step_count;

  // -------------------------------------------------------------- in order again
  // Each number's answer has a bit that changes with every round, so an old one isn't taken for a new one
  reg  [38:0]  answers [0:511];
  (* ram_style = "distributed" *) reg rounds [0:511];
  reg  [CL-1:0] from;
  wire [CL-1:0] from_next;
  wire         any_done;
  reg          a_valid;
  reg  [47:0]  a_answer;
  reg          clearing;
  reg  [8:0]   clear_at;
  next_of #(.N(N), .W(CL)) next_done (.wants(c_done), .last(from), .turn(from_next), .any(any_done));
  generate for (g = 0; g < N; g = g + 1) begin : g_pop
    assign c_pop[g] = any_done && !clearing && from_next == g[CL-1:0];
  end endgenerate
  // a number belongs to this round if it isn't before the first one that's still inside
  wire         round = a_answer[47:39] >= first_out[8:0] ? !first_out[9] : first_out[9];
  reg          o_valid;
  reg  [38:0]  o_answer;
  reg  [6:0]   o_whose;
  wire         o_go = !o_valid || out_ready;
  wire         there = !clearing && first_out != number && rounds[first_out[8:0]] == !first_out[9];
  assign       out_valid = o_valid;
  assign       out = o_answer;
  assign       {out_side, out_triangle} = o_whose;
  always @(posedge clk) begin
    a_answer <= c_answer[from_next]; if (any_done) from <= from_next;
    if (a_valid) answers[a_answer[47:39]] <= a_answer[38:0];
    if (clearing || a_valid) rounds[clearing ? clear_at : a_answer[47:39]] <= clearing ? 1'b0 : round;
    if (o_go) begin o_answer <= answers[first_out[8:0]]; o_whose <= whose[first_out[8:0]]; end
    if (reset) begin a_valid <= 1'b0; from <= {CL{1'b0}}; o_valid <= 1'b0; first_out <= 10'd0; clearing <= 1'b1; clear_at <= 9'd0; end
    else begin
      a_valid <= any_done && !clearing;
      if (o_go) begin o_valid <= there; if (there) first_out <= first_out + 10'd1; end
      clear_at <= clear_at + 9'd1; if (&clear_at) clearing <= 1'b0;
    end
  end
endmodule
