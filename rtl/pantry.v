// Fetches what the kitchen needs for a triangle that has a recipe: its corners' numbers, and its material and program if those aren't there yet.
// See engine/recipe.h for how they are stored.
//
// Each of those triangles gets one of 64 shelves, in turn, as soon as it goes to the pixel pipes. Its corners are asked for at once, and it's
// matched with one of 16 materials when they're there. Then its shelf is ready and its pixels can go to the kitchen.
// A shelf is free again when the pipes have no more pixels of its triangle, and the kitchen is done with those it had.
//
// There's room for 512 steps. When a program doesn't fit, or a new frame begins, everything is forgotten: once nobody uses it any more.
module pantry (
  input              clk, reset,
  input              forget,         // a new frame: programs and materials may be different ones
  // a triangle gets a slot in the pixel pipes
  input              tri_we,
  input      [4:0]   tri_slot,
  input              tri_cooks,      // it has a recipe
  input      [25:0]  tri_extras,     // where its corners are, in blocks
  output     [5:0]   shelf,          // what it gets
  output reg         room,           // for a few more
  // when is a triangle finished? When its slot is used again, or has no tiles left and nobody makes more
  input              walking,
  input      [4:0]   walking_slot,
  input      [31:0]  slot_empty,
  input      [1:0]   came,           // a pixel went to the kitchen, from each pipe
  input      [11:0]  came_shelf,
  input              went,           // and one came out
  input      [5:0]   went_shelf,
  // what each pipe's next pixel may need to know, a clock later: {a block's pixels are all alike, its shelf is ready, a pixel can turn out to be nothing, its material}.
  // For two of them each: the one behind, and the one that's there
  input      [23:0]  look,
  input      [1:0]   look_next,
  output reg [13:0]  know,
  // to the kitchen, see there
  output reg         load_valid,
  output reg [2:0]   load_kind,
  output reg [8:0]   load_at,
  output reg [127:0] load,
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  input              rvalid,
  input      [127:0] rdata
);
  integer i;
  // ----------------------------------------------------------------- shelves
  reg  [6:0]   head, tail, matched;          // the next to give, the oldest one in use, the next to get a material
  assign       shelf = head[5:0];
  reg  [63:0]  ready, closed, waits, alikes;
  reg  [3:0]   material_of [0:63];
  reg  [4:0]   slot_of [0:63];
  reg  [6:0]   last_of [0:31];               // {it has one, which}: the last triangle's in each slot
  reg  [9:0]   came0 [0:63], came1 [0:63], gone [0:63];
  reg          clearing;
  reg  [5:0]   clear_at;
  wire [5:0]   s0 = came_shelf[5:0], s1 = came_shelf[11:6], t = tail[5:0];
  wire [6:0]   last = last_of[tri_slot];
  // the oldest one: looked at for a few clocks
  reg          settled, all_out, ended, quiet;
  reg  [3:0]   still;
  wire         release_it = settled && all_out && (ended || still == 4'd12);
  reg  [3:0]   freed;                        // the material it had
  reg          frees;
  wire         match_done;
  wire [3:0]   match_material;
  wire         match_waits, match_alike;
  always @(posedge clk) begin
    room <= !reset && !clearing && head - tail < 7'd56;
    if (tri_we && tri_cooks) slot_of[head[5:0]] <= tri_slot;
    if (clearing || tri_we) last_of[clearing ? clear_at[4:0] : tri_slot] <= clearing ? 7'd0 : {tri_cooks, head[5:0]};
    if (clearing || came[0]) came0[clearing ? clear_at : s0] <= clearing ? 10'd0 : came0[s0] + 10'd1;
    if (clearing || came[1]) came1[clearing ? clear_at : s1] <= clearing ? 10'd0 : came1[s1] + 10'd1;
    if (clearing || went)    gone[clearing ? clear_at : went_shelf] <= clearing ? 10'd0 : gone[went_shelf] + 10'd1;
    settled <= !reset && head != tail && !release_it && ready[t];
    ended <= closed[t]; all_out <= came0[t] + came1[t] == gone[t] && ready[t];
    quiet <= slot_empty[slot_of[t]] && !(walking && walking_slot == slot_of[t]);
    still <= !settled || release_it || !quiet ? 4'd0 : still == 4'd12 ? still : still + 4'd1;
    frees <= !reset && release_it; freed <= material_of[t];
    if (match_done) begin material_of[matched[5:0]] <= match_material; waits[matched[5:0]] <= match_waits; alikes[matched[5:0]] <= match_alike; end
    if (reset) begin head <= 7'd0; tail <= 7'd0; matched <= 7'd0; ready <= 64'd0; closed <= 64'd0; clearing <= 1'b1; clear_at <= 6'd0; end
    else begin
      clear_at <= clear_at + 6'd1; if (&clear_at) clearing <= 1'b0;
      if (tri_we && last[6]) closed[last[5:0]] <= 1'b1;
      if (tri_we && tri_cooks) begin head <= head + 7'd1; ready[head[5:0]] <= 1'b0; closed[head[5:0]] <= 1'b0; end
      if (match_done) begin matched <= matched + 7'd1; ready[matched[5:0]] <= 1'b1; end
      if (release_it) begin tail <= tail + 7'd1; ready[t] <= 1'b0; end
    end
  end
  genvar g;
  generate for (g = 0; g < 2; g = g + 1) begin : g_look
    wire [5:0] behind = look[12*g+6 +: 6], here = look[12*g +: 6];
    wire [6:0] now_behind = {alikes[behind], ready[behind], waits[behind], material_of[behind]}, now_here = {alikes[here], ready[here], waits[here], material_of[here]};
    always @(posedge clk) know[7*g +: 7] <= look_next[g] ? now_behind : now_here;
  end endgenerate

  // -------------------------------------------------- asking, and what comes back
  wire         e_empty, k_empty, k_what, m_empty, b_empty, b_pop;
  wire [25:0]  e_block, m_block;
  wire [127:0] b;
  reg          more;                         // a material or a program wants blocks
  reg  [25:0]  more_at;
  reg  [1:0]   more_left;
  reg  [1:0]   beat;
  reg  [5:0]   filled;                       // the shelf that the next corners go to
  wire         mine = rvalid && k_what;      // for the material; otherwise corners
  wire         corner_beat = rvalid && !k_what;
  assign       ask_valid = more || !e_empty;
  assign       ask_addr = {more ? more_at : e_block, 6'd0};
  wire         asked = ask_valid && ask_ready;
  sync_fifo #(.DW(26), .LOG(6)) extras (
    .clk(clk), .reset(reset), .push(tri_we && tri_cooks), .pop(asked && !more), .din(tri_extras), .head(e_block), .empty(e_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(1), .LOG(7)) kinds (       // corners for 64 shelves, and 3 more
    .clk(clk), .reset(reset), .push(asked), .pop(rvalid && beat == 2'd3), .din(more), .head(k_what), .empty(k_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(26), .LOG(6)) to_match (   // each shelf's material, in turn
    .clk(clk), .reset(reset), .push(corner_beat && beat == 2'd3), .pop(match_done), .din(rdata[127:102]), .head(m_block), .empty(m_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(128), .LOG(4)) beats (
    .clk(clk), .reset(reset), .push(mine), .pop(b_pop), .din(rdata), .head(b), .empty(b_empty), .quiet(), .nearly_full());

  // --------------------------------------------------------------- materials
  reg  [25:0]  tags [0:15];
  reg  [25:0]  wanted;
  reg  [15:0]  valid, may_wait, all_alike, hit, unused;
  reg  [6:0]   users [0:15];
  reg  [3:0]   hand, slot;                   // whose turn it is to go, and the one that's being loaded
  reg  [25:0]  books [0:7];               // and where their steps are
  reg  [18:0]  info [0:7];                   // {it has a part for blocks, a pixel's start, a block's}
  reg  [7:0]   has;
  reg  [2:0]   next_book;
  reg  [7:0]   same;
  reg  [9:0]   used;                         // steps
  reg  [3:0]   which;                        // which one was hit
  always @* begin which = 4'd0; for (i = 0; i < 16; i = i + 1) if (hit[i]) which = i[3:0]; end
  reg  [2:0]   found;
  always @* begin found = 3'd0; for (i = 0; i < 8; i = i + 1) if (same[i]) found = i[2:0]; end

  localparam S_LOOK = 4'd0, S_MATCH = 4'd1, S_MAKE_ROOM = 4'd2, S_IMAGES = 4'd3, S_NUMBERS = 4'd4, S_REST = 4'd5, S_HEAD = 4'd6, S_OWN = 4'd7,
             S_PLACE = 4'd8, S_STEPS = 4'd9, S_SKIP = 4'd10, S_END = 4'd11, S_FORGET = 4'd12, S_WAIT = 4'd13, S_WAIT2 = 4'd14;
  reg  [3:0]   state;
  reg          forgets;                      // a new frame has begun
  reg  [2:0]   n;                            // of the four numbers, or of a beat's parts
  reg  [25:0]  book;
  reg  [9:0]   steps_left;
  reg  [18:0]  place;
  reg  [16:0]  needs;                        // {own sun, a pixel's, a block's}
  reg          kills, alike;
  reg  [9:0]   block_steps, all_steps;
  reg          upper;                        // of two steps
  reg  [1:0]   left_in_block;                // beats of the block that's here or was asked for; 0 is all four
  reg          asked_more, placing;
  wire         puts = !corner_beat;          // corners go first
  assign       match_done = state == S_MATCH && hit != 16'd0;
  assign       match_material = which;
  assign       match_waits = may_wait[which];
  assign       match_alike = all_alike[which];
  wire [71:0]  four = {b[113:96], b[81:64], b[49:32], b[17:0]};
  wire         idle = unused == 16'hffff;
  reg          b_pops;
  assign       b_pop = b_pops && !b_empty;
  always @* begin
    b_pops = 1'b0;
    case (state)
      S_IMAGES:  b_pops = puts && (n == 3'd2 || n == 3'd3);
      S_NUMBERS: b_pops = puts;
      S_REST:    b_pops = 1'b1;
      S_HEAD:    b_pops = 1'b1;
      S_OWN:     b_pops = puts;
      S_STEPS:   b_pops = puts && (upper || steps_left == 10'd1) && !(left_in_block == 2'd0 && !upper && !asked_more);
      S_SKIP:    b_pops = 1'b1;
      default: ;
    endcase
  end
  always @(posedge clk) begin
    // corners as they come, and the rest when there's a clock without any
    load_valid <= !reset && corner_beat; load_kind <= 3'd4; load_at <= {1'b0, filled, beat}; load <= rdata;
    wanted <= m_block;
    if (rvalid) beat <= beat + 2'd1;
    if (corner_beat && beat == 2'd3) filled <= filled + 6'd1;
    if (asked && more) begin more_at <= more_at + 26'd1; more_left <= more_left - 2'd1; more <= more_left != 2'd1; end
    for (i = 0; i < 16; i = i + 1) begin
      hit[i] <= valid[i] && tags[i] == wanted; unused[i] <= users[i] == 7'd0 && !(match_done && which == i[3:0]);
      users[i] <= reset ? 7'd0 : users[i] + {6'd0, match_done && which == i[3:0]} - {6'd0, frees && freed == i[3:0]};
    end
    for (i = 0; i < 8; i = i + 1) same[i] <= has[i] && books[i] == book;
    if (forget) forgets <= 1'b1;
    case (state)
      S_LOOK: if (forgets) state <= S_FORGET; else if (!m_empty) state <= S_WAIT;       // some clocks, so that hit is right
      S_WAIT: state <= S_WAIT2;
      S_WAIT2: state <= S_MATCH;
      S_MATCH: state <= hit != 16'd0 ? S_LOOK : S_MAKE_ROOM;
      S_MAKE_ROOM: if (unused[hand]) begin
        slot <= hand; valid[hand] <= 1'b0; more <= 1'b1; more_at <= m_block; more_left <= 2'd3; state <= S_IMAGES; n <= 3'd0; hand <= hand + 4'd1;
      end else hand <= hand + 4'd1;
      // a material: {images 2 to 0, its program}, {nothing, image 3}, c0 to c7, and two beats of nothing
      S_IMAGES: if (!b_empty && puts) begin
        load_valid <= 1'b1; load_kind <= 3'd2; load_at <= {3'd0, slot, n[1:0]}; n <= n + 3'd1;
        case (n[1:0]) 2'd0: load[31:0] <= b[63:32]; 2'd1: load[31:0] <= b[95:64]; 2'd2: load[31:0] <= b[127:96]; default: load[31:0] <= b[31:0]; endcase
        if (n == 3'd0) book <= b[31:6];
        if (n == 3'd3) begin n <= 3'd0; state <= S_NUMBERS; end
      end
      S_NUMBERS: if (!b_empty && puts) begin
        load_valid <= 1'b1; load_kind <= 3'd1; load_at <= {1'b0, slot, 1'b0, n}; load[71:0] <= four; n <= n + 3'd1;
        if (n == 3'd7) state <= S_REST;
      end
      S_REST: if (!b_empty) begin
        n <= n + 3'd1;
        if (n == 3'd1) begin n <= 3'd0; state <= S_HEAD; more <= 1'b1; more_at <= book; more_left <= 2'd3; end
      end
      // its program: {nothing, what it needs, how many steps}, its own numbers, then the steps
      S_HEAD: if (!b_empty) begin
        block_steps <= b[9:0]; all_steps <= b[9:0] + b[25:16]; needs <= b[48:32]; kills <= b[49]; alike <= b[50]; state <= S_OWN;
      end
      S_OWN: if (!b_empty && puts) begin
        load_valid <= 1'b1; load_kind <= 3'd1; load_at <= {1'b0, slot, 1'b1, n}; load[71:0] <= four; n <= n + 3'd1;
        if (n == 3'd7) state <= S_PLACE;
      end
      S_PLACE: begin
        left_in_block <= 2'd3; upper <= 1'b0; steps_left <= all_steps; asked_more <= 1'b0; placing <= 1'b1;
        if (same != 8'd0) begin place <= info[found]; state <= S_SKIP; end
        else if (used + all_steps > 10'd512 || has[next_book]) state <= S_FORGET;
        else begin
          place <= {block_steps != 10'd0, used[8:0] + block_steps[8:0], used[8:0]};
          books[next_book] <= book; info[next_book] <= {block_steps != 10'd0, used[8:0] + block_steps[8:0], used[8:0]};
          has[next_book] <= 1'b1; next_book <= next_book + 3'd1;
          more_at <= book + 26'd3; state <= S_STEPS;
        end
      end
      S_STEPS: if (steps_left == 10'd0) state <= left_in_block == 2'd0 ? S_END : S_SKIP;
      else if (left_in_block == 2'd0 && !upper && !asked_more) begin more <= 1'b1; more_left <= 2'd1; asked_more <= 1'b1; end
      else if (!b_empty && puts) begin
        load_valid <= 1'b1; load_kind <= 3'd0; load_at <= used[8:0]; load[63:0] <= upper ? b[127:64] : b[63:0];
        used <= used + 10'd1; steps_left <= steps_left - 10'd1; upper <= !upper && steps_left != 10'd1;
        if (b_pop) begin left_in_block <= left_in_block - 2'd1; asked_more <= 1'b0; end
      end
      S_SKIP: if (!b_empty) begin left_in_block <= left_in_block - 2'd1; if (left_in_block == 2'd1) state <= S_END; end
      S_END: if (puts) begin
        load_valid <= 1'b1; load_kind <= 3'd3; load_at <= {5'd0, slot}; load[35:0] <= {needs, place};
        tags[slot] <= m_block; valid[slot] <= 1'b1; may_wait[slot] <= kills; all_alike[slot] <= alike; placing <= 1'b0; state <= S_LOOK;
      end
      // once nobody uses any. If that was to make room for a program, it goes on with that one
      default: if (idle && !frees) begin
        valid <= 16'd0; has <= 8'd0; used <= 10'd0; next_book <= 3'd0; if (!placing) forgets <= 1'b0; state <= placing ? S_PLACE : S_LOOK;
      end
    endcase
    if (reset) begin
      state <= S_FORGET; placing <= 1'b0; forgets <= 1'b1; more <= 1'b0; beat <= 2'd0; filled <= 6'd0; hand <= 4'd0; valid <= 16'd0; has <= 8'd0; hit <= 16'd0;
    end
  end
endmodule
