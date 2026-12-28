// A small processor that works out pixels' colors from recipes, see engine/recipe.h. Kitchen has several, and gives them their work.
//
// It keeps 32 threads, each a pixel, or what a block of pixels shares. Every clock one of those that can go on does one step, so a
// thread that waits for a texture costs nothing as long as there are others. A step's result is there 18 clocks after the step was picked,
// but its thread can be picked again after 14. Or after 5, if the step says that the next ones don't need its result. It can also say so for
// textures, up to four at a time, and the last of those then waits for all. Nothing in here ever has to stop: there's room for all that can be on its way.
//
// A pixel reads what its block worked out from the block's own registers. So the block's thread stays until its last pixel is done,
// and until close says that no more will come.
module cook (
  input              clk, reset,
  // the same for all cooks: the recipes' steps
  input              step_we,
  input      [8:0]   step_at,
  input      [63:0]  step_in,
  // threads' inputs {0, thread, which}, and materials' numbers {1, material, which}
  input              put_we,
  input      [8:0]   put_at,
  input      [71:0]  put,
  // a free thread, and who takes it
  output reg         free,
  output reg [4:0]   free_thread,
  output reg [5:0]   free_count,
  input              take,
  input              take_block,     // for a block
  output reg         room_for_block, // not so many that pixels don't find a thread
  input              another,         // a pixel of the block in another_parent will come
  input      [4:0]   another_parent,
  output reg [31:0]  soon,            // blocks whose last step has begun: it's time to bring their pixels
  input              take_side,      // which of the two it's for
  input              close,          // that one's blocks so far get no more pixels
  input              close_side,
  // its inputs are there: off it goes
  input              start,
  input      [4:0]   start_thread, start_parent,
  input              start_block, start_child,
  input      [3:0]   start_material,
  input      [8:0]   start_pc,
  input      [16:0]  start_out,      // what comes along with the answer: {the pixel's number, white is 510, the recipe has its own sun, the sun's share}
  // textures: {thread, material, image, at u and v, three numbers}
  output             ask_valid,
  output     [65:0]  ask,
  input              ask_pop,
  input              back_valid,     // never refused
  input      [6:0]   back_thread,    // {thread, image}
  input      [51:0]  back,           // four numbers from 0 to 1
  // answers: {number, there's nothing, the sun's share or how much it hides (8 bits), blue, green, red}
  output             done_valid,
  output reg [47:0]  done,
  input              done_pop,
  output reg         ev_step
);
  localparam KILL = 4'd15, TEX = 4'd14;
  genvar g;
  integer i;

  // ------------------------------------------------------------------ threads
  reg  [31:0] busy, ready, waits, open, side, finished, gone, is_block, fresh, parked;     // parked: waits for all its texels
  reg  [4:0]  parent_of [0:31];
  // Two counts whose difference is what's still inside. A thread that's free has none, so they never need to go back to 0
  reg  [8:0]  came [0:31], went [0:31];      // pixels of a block
  reg  [2:0]  sent [0:31], back_of [0:31];   // textures
  reg  [4:0]  round;                         // one thread after the other: does anybody still need that block?
  reg         clearing;
  wire [8:0]  came_now = came[another_parent] + 9'd1;
  wire [8:0]  went_now;
  wire        end_pixel, leave, leave_child;
  wire [4:0]  leave_thread, leave_parent;

  // which one is offered next
  wire [31:0] others = ~busy & ~(32'd1 << free_thread);
  reg  [4:0]  other;
  reg  [5:0]  count, blocks;
  always @* begin
    other = 5'd0; count = 6'd0; blocks = 6'd0;
    for (i = 31; i >= 0; i = i - 1) if (others[i]) other = i[4:0];
    for (i = 0; i < 32; i = i + 1) begin count = count + {5'd0, !busy[i]}; blocks = blocks + {5'd0, busy[i] && is_block[i]}; end
  end
  always @(posedge clk) begin
    free_count <= count; room_for_block <= blocks < 6'd22;
    if (reset) begin free <= 1'b0; free_thread <= 5'd0; end
    else if (clearing) free <= 1'b0;
    else if (take || !free) begin free <= others != 32'd0; free_thread <= other; end
  end

  // pick: the next one after the last that can go on
  reg         v0, v1, v2, v3, v4, v5, v6, v7, v8, v9, v10, v11, v12, v13, v14, v15, v16, v17;
  reg  [4:0]  who0;
  reg  [31:0] later;
  reg  [4:0]  pick_any, pick_later;
  always @* begin
    for (i = 0; i < 32; i = i + 1) later[i] = ready[i] && who0 < i[4:0];
    pick_any = 5'd0; pick_later = 5'd0;
    for (i = 31; i >= 0; i = i - 1) begin if (ready[i]) pick_any = i[4:0]; if (later[i]) pick_later = i[4:0]; end
  end
  wire [4:0]  pick = later != 32'd0 ? pick_later : pick_any;

  // ------------------------------------------------------------------- the step
  // 1: where it is. 2, 3: what it is. 4: where its sources are. 5, 6: those. 7: which parts of them. 8: with their signs
  reg  [23:0] info [0:31];                   // {child, parent, material, where it starts, and nothing}
  reg  [8:0]  next_pc [0:31];
  reg  [23:0] info1;
  reg  [8:0]  pc1;
  reg  [4:0]  who1;
  (* no_rw_check *) reg [63:0] steps [0:511];          // never read where it's being written
  reg  [63:0] step2, step3;
  wire [8:0]  who_parent3;                   // {parent, material}
  wire [4:0]  who3;
  delay #(.DW(9), .N(2)) hold_from (.clk(clk), .d({info1[22:18], info1[17:14]}), .q(who_parent3));
  delay #(.DW(5), .N(2)) hold_who3 (.clk(clk), .d(who1), .q(who3));
  always @(posedge clk) begin
    if (start) info[start_thread] <= {start_child, start_parent, start_material, start_pc, 5'd0};
    info1 <= info[who0]; pc1 <= fresh[who0] ? info[who0][13:5] : next_pc[who0]; who1 <= who0;
    if (v1) next_pc[who1] <= pc1 + 9'd1;
    if (step_we) steps[step_at] <= step_in;
    step2 <= steps[pc1]; step3 <= step2;
  end
  // {the next one doesn't wait, kind, last, scale, sat, target, mask, image, u and v, offset, material, thread}
  wire        at_uv3 = step3[22:18] == 5'd9 && !step3[61];
  wire        hurry3 = step3[3:0] == TEX ? step3[46] : step3[60];
  wire [29:0] op3 = {hurry3, step3[3:0], step3[4], step3[8:7], step3[9], step3[13:10], step3[17:14], step3[6:5], at_uv3, step3[60], who_parent3[3:0], who3};
  wire [29:0] op8, op11, op12, op15, op17;
  delay #(.DW(30), .N(5)) hold_op8 (.clk(clk), .d(op3), .q(op8));
  delay #(.DW(30), .N(3)) hold_op11 (.clk(clk), .d(op8), .q(op11));
  delay #(.DW(30), .N(1)) hold_op12 (.clk(clk), .d(op11), .q(op12));
  delay #(.DW(30), .N(3)) hold_op15 (.clk(clk), .d(op12), .q(op15));
  wire        writes15 = v15 && op15[28:25] != TEX && op15[28:25] != KILL;

  // registers: {thread, which}, the last one is out. And inputs and constants
  wire [71:0] operand [0:2];
  reg         we17;
  reg  [3:0]  mask17;
  reg  [8:0]  at17;
  wire [71:0] result17;
  generate
    for (g = 0; g < 3; g = g + 1) begin : g_source
      wire [13:0] from = step3[18+14*g +: 14];
      reg  [71:0] regs [0:511];
      (* no_rw_check *) reg [71:0] puts [0:511];
      reg  [8:0]  reg_at, put_from;
      reg  [71:0] reg5, reg6, put5, put6;
      wire [9:0]  how6;                      // {from the inputs, minus, picks}
      delay #(.DW(10), .N(3)) hold_how (.clk(clk), .d({from[4:3] != 2'd0 && !step3[61+g], from[13], from[12:5]}), .q(how6));
      wire [71:0] all = how6[9] ? put6 : reg6;
      reg  [71:0] some, signs;
      reg         minus7;
      assign      operand[g] = signs;
      always @(posedge clk) begin
        reg_at <= {step3[61+g] ? who_parent3[8:4] : who3, from[3:0]};
        put_from <= from[4] ? {1'b1, who_parent3[3:0], from[3:0]} : {1'b0, who3, from[2:0]};
        if (we17 && mask17[0]) regs[at17][17:0]  <= result17[17:0];
        if (we17 && mask17[1]) regs[at17][35:18] <= result17[35:18];
        if (we17 && mask17[2]) regs[at17][53:36] <= result17[53:36];
        if (we17 && mask17[3]) regs[at17][71:54] <= result17[71:54];
        if (put_we) puts[put_at] <= put;
        reg5 <= regs[reg_at]; put5 <= puts[put_from]; reg6 <= reg5; put6 <= put5;
        minus7 <= how6[8];
        for (i = 0; i < 4; i = i + 1) begin
          case (how6[2*i +: 2])
            2'd0: some[18*i +: 18] <= all[17:0];
            2'd1: some[18*i +: 18] <= all[35:18];
            2'd2: some[18*i +: 18] <= all[53:36];
            default: some[18*i +: 18] <= all[71:54];
          endcase
          signs[18*i +: 18] <= minus7 ? 18'd0 - some[18*i +: 18] : some[18*i +: 18];
        end
      end
    end
  endgenerate

  // ------------------------------------------------------------ what it does
  // texels on their way back wait for a clock in which no other result is written. A texture's own step has none, so there is one for each
  wire        t_empty;
  wire [58:0] t_first;
  reg         t_valid;
  reg  [58:0] t_head;                        // {thread, image, four numbers}
  wire        late = t_valid && !writes15;
  wire        t_next = !t_valid || late;
  always @(posedge clk) begin if (t_next) t_head <= t_first; t_valid <= !reset && (!t_next || !t_empty); end
  reg  [10:0] places [0:127];                // where the texel of each of a thread's images goes: {scale, sat, target, mask}
  wire [10:0] place = places[t_head[58:52]];
  wire [4:0]  late_who = t_head[58:54];
  wire [2:0]  back_now = back_of[late_who] + 3'd1;
  wire        less10;
  reg         dies11, dies12;
  cook_math math (
    .clk(clk), .kind(op8[28:25]), .scale(op8[23:22]), .sat(op8[21]), .a(operand[0]), .b(operand[1]), .c(operand[2]), .less(less10),
    .late(late), .late_value({5'd0, t_head[51:39], 5'd0, t_head[38:26], 5'd0, t_head[25:13], 5'd0, t_head[12:0]}), .late_scale(place[10:9]), .late_sat(place[8]),
    .result(result17));
  sync_fifo #(.DW(59), .LOG(7)) texels (
    .clk(clk), .reset(reset), .push(back_valid), .pop(t_next && !t_empty), .din({back_thread, back}), .head(t_first), .empty(t_empty), .quiet(), .nearly_full());
  reg         we16;
  reg  [12:0] to16;
  always @(posedge clk) begin
    we16 <= !reset && (late || writes15);
    to16 <= late ? {late_who, place[7:0]} : {op15[4:0], op15[20:13]};
    we17 <= we16; mask17 <= to16[3:0]; at17 <= {to16[12:8], to16[7:4]};
    if (asks8) places[{op8[4:0], op8[12:11]}] <= {op8[23:21], op8[20:17], op8[16:13]};
  end
  // textures
  wire        asks8 = v8 && op8[28:25] == TEX;
  reg         ask9;
  reg  [65:0] asked9;
  wire        ask_empty;
  assign      ask_valid = !ask_empty;
  always @(posedge clk) begin
    ask9 <= !reset && asks8;
    asked9 <= {op8[4:0], op8[8:5], op8[12:11], op8[10], !op8[10] ? operand[0][53:0] : op8[9] ? operand[1][53:0] : 54'd0};
  end
  sync_fifo #(.DW(66), .LOG(7)) asks (
    .clk(clk), .reset(reset), .push(ask9), .pop(ask_pop), .din(asked9), .head(ask), .empty(ask_empty), .quiet(), .nearly_full());

  // -------------------------------------------------------------- what's next
  wire [4:0]  who12 = op12[4:0];
  wire        over12 = v12 && op12[28:25] != TEX && !op12[29], last12 = op12[24] || dies12;
  wire        end_block = over12 && last12 && is_block[who12];
  assign      end_pixel = over12 && last12 && !is_block[who12];
  wire        parent_done = !start_child || finished[start_parent] || (end_block && who12 == start_parent);
  wire        over = busy[round] && is_block[round] && finished[round] && !open[round] && came[round] == went[round];
  wire        all_back = late && parked[late_who] && back_now == sent[late_who] && !(asks8 && op8[4:0] == late_who);
  always @(posedge clk) begin
    v0 <= !reset && ready != 32'd0; who0 <= reset ? 5'd0 : pick;
    {v17, v16, v15, v14, v13, v12, v11, v10, v9, v8, v7, v6, v5, v4, v3, v2, v1} <= reset ? 17'd0 : {v16, v15, v14, v13, v12, v11, v10, v9, v8, v7, v6, v5, v4, v3, v2, v1, v0};
    dies11 <= less10; dies12 <= dies11 && op11[28:25] == KILL;
    ev_step <= !reset && v1;
    if (start) parent_of[start_thread] <= start_parent;
    if (take) is_block[free_thread] <= take_block;
    for (i = 0; i < 32; i = i + 1) begin
      if (v0 && who0 == i[4:0]) fresh[i] <= 1'b0;
      if (start && start_thread == i[4:0]) fresh[i] <= 1'b1;
      // can go on: just started, or its last step is far enough, or its texel is there, or its block is done
      if (ready != 32'd0 && pick == i[4:0]) ready[i] <= 1'b0;
      if (over12 && !last12 && who12 == i[4:0]) ready[i] <= 1'b1;
      if (v3 && hurry3 && who3 == i[4:0]) ready[i] <= 1'b1;
      if (all_back && late_who == i[4:0]) begin ready[i] <= 1'b1; parked[i] <= 1'b0; end
      if (asks8 && !op8[29] && op8[4:0] == i[4:0]) parked[i] <= 1'b1;
      if (waits[i] && end_block && parent_of[i] == who12) begin waits[i] <= 1'b0; ready[i] <= 1'b1; end
      if (start && start_thread == i[4:0]) begin waits[i] <= !parent_done; if (parent_done) ready[i] <= 1'b1; end
      // blocks
      if (close && side[i] == close_side) open[i] <= 1'b0;
      if ((v3 && step3[4] && who3 == i[4:0]) || (end_block && who12 == i[4:0])) soon[i] <= 1'b1;       // the second for a kill, which can end it sooner
      if (end_block && who12 == i[4:0]) begin finished[i] <= 1'b1; gone[i] <= dies12; end
      if ((over && round == i[4:0]) || (leave && leave_thread == i[4:0])) busy[i] <= 1'b0;
      if (take && free_thread == i[4:0]) begin busy[i] <= 1'b1; open[i] <= take_block; side[i] <= take_side; finished[i] <= 1'b0; soon[i] <= 1'b0; end
      if (reset) begin parked[i] <= 1'b0; {busy[i], ready[i], waits[i], open[i], finished[i], fresh[i]} <= 6'd0; end
    end
  end
  assign      went_now = went[leave_parent] + 9'd1;
  always @(posedge clk) begin
    round <= reset ? 5'd0 : round + 5'd1; clearing <= reset || (clearing && round != 5'd31);
    if (clearing || another) came[clearing ? round : another_parent] <= clearing ? 9'd0 : came_now;
    if (clearing || (leave && leave_child)) went[clearing ? round : leave_parent] <= clearing ? 9'd0 : went_now;
    if (clearing || asks8) sent[clearing ? round : op8[4:0]] <= clearing ? 3'd0 : sent[op8[4:0]] + 3'd1;
    if (clearing || late) back_of[clearing ? round : late_who] <= clearing ? 3'd0 : back_now;
  end

  // ------------------------------------------------------------------ answers
  // A pixel's color is read once its last result is written, and turned from 18 bits into the machine's
  reg  [17:0] red [0:31], green [0:31], blue [0:31], sun [0:31];
  reg  [22:0] with_it [0:31];                // {child, parent, and what start_out has}
  wire        e_valid, e_dead, f_empty, f_dead;
  wire [4:0]  e_who;
  delay #(.DW(6), .N(6)) hold_end (.clk(clk), .d({dies12, who12}), .q({e_dead, e_who}));
  reg  [5:0]  ending;
  assign      e_valid = ending[5];
  always @(posedge clk) ending <= reset ? 6'd0 : {ending[4:0], end_pixel};
  sync_fifo #(.DW(6), .LOG(5)) ends (
    .clk(clk), .reset(reset), .push(e_valid), .pop(leave), .din({e_dead, e_who}), .head({f_dead, leave_thread}), .empty(f_empty), .quiet(), .nearly_full());
  assign      {leave_child, leave_parent} = with_it[leave_thread][22:17];
  reg         x1, x2, x3;
  wire        go3 = !x3 || done_pop, go2 = !x2 || go3, go1 = !x1 || go2;
  assign      leave = !f_empty && go1;
  assign      done_valid = x3;
  reg  [71:0] raw1;
  reg  [17:0] with1, with2;
  reg  [7:0]  sun2;
  reg  [17:0] sums2 [0:2];                   // rounded
  reg  [47:0] full;
  wire [25:0] times255 [0:2];
  generate for (g = 0; g < 3; g = g + 1) begin : g_scale
    assign times255[g] = {raw1[18*g +: 18], 8'd0} - {{8{raw1[18*g+17]}}, raw1[18*g +: 18]};
  end endgenerate
  always @* begin
    full = {with2[16:8], with2[17], sun2, 30'd0};
    for (i = 0; i < 3; i = i + 1) full[10*i +: 10] = sums2[i][17] ? 10'd0 : with2[7] ? (sums2[i] > 18'd1023 ? 10'd1023 : sums2[i][9:0]) : (sums2[i] > 18'd255 ? 10'd255 : sums2[i][9:0]);
  end
  always @(posedge clk) begin
    if (we17 && at17[3]) begin
      if (mask17[0]) red[at17[8:4]] <= result17[17:0];
      if (mask17[1]) green[at17[8:4]] <= result17[35:18];
      if (mask17[2]) blue[at17[8:4]] <= result17[53:36];
      if (mask17[3]) sun[at17[8:4]] <= result17[71:54];
    end
    if (start) with_it[start_thread] <= {start_child, start_parent, start_out};
    if (go1) begin
      raw1 <= {sun[leave_thread], blue[leave_thread], green[leave_thread], red[leave_thread]};
      with1 <= {f_dead || (leave_child && gone[leave_parent]), with_it[leave_thread][16:0]};
    end
    if (go2) begin
      with2 <= with1;
      sun2 <= !with1[6] ? {with1[5:0], 2'd0} : raw1[71] ? 8'd0 : raw1[70:66] != 5'd0 ? 8'd255 : raw1[65:58];
      for (i = 0; i < 3; i = i + 1) sums2[i] <= with1[7] ? {{3{times255[i][25]}}, times255[i][25:11]} + {17'd0, times255[i][10]} : {{4{times255[i][25]}}, times255[i][25:12]} + {17'd0, times255[i][11]};
    end
    if (go3) done <= full;
    if (reset) {x1, x2, x3} <= 3'd0;
    else begin if (go1) x1 <= leave; if (go2) x2 <= x1; if (go3) x3 <= x2; end
  end
endmodule
