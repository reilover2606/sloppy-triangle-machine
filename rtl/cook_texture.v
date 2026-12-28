// Reads textures for all cooks: a blend of the four texels around a place, a new one every clock when they're in its cache. See texture_unit
// for how textures are stored, and engine/recipe.h for what a recipe can ask for.
//
// Four neighbours always have one of each: even or odd across, and even or odd down. So the cache is four memories, one for each of those,
// and gives all four at once, even from four different blocks. Each block's place goes by its number, and neighbouring blocks never share one.
//
// It looks ahead as texture_unit's does. Something missing is asked for at once, and is put in place once everybody before has read what
// was there. That's known for each place, so a block can go in while others are still being read. When something missing is noted, those right
// behind it are told, as they may already have looked.
module cook_texture #(
  parameter TW = 8,                  // bits that say who asks
  parameter LINES_LOG = 8            // blocks in the cache: 256 is 16 KB
) (
  input              clk, reset,
  input              in_valid,
  output             in_ready,
  input      [TW-1:0] in_who,
  input      [30:0]  in_image,       // {its start in blocks, whether it's squeezed, halvings from 1024x1024}
  input              in_first,       // image0, which can glow
  input              in_at_uv,       // at the pixel's own place, plus x and y; or at x and y, from -1 to 1, with z halvings
  input      [53:0]  in_place,
  input      [40:0]  in_pixel,       // {glows, its halvings, the texture's, v, u}: see kitchen
  output reg         out_valid,      // never refused
  output reg [TW-1:0] out_who,
  output reg [51:0]  out,            // four numbers from 0 to 1, with 12 bits after the point
  output reg         ev_miss,
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,       // see texture_store
  input              rvalid,
  input      [127:0] rdata
);
  localparam S = LINES_LOG;
  integer k;
  genvar g;
  wire        hold;                          // no more, for now
  assign      in_ready = !hold;
  // ------------------------------------------------------- where the texels are
  // 1: which size, and the place in 1/256 texel of 1024 times that size
  reg         v1, v2, v3, v4, v5, v6;
  reg  [30:0] image1, image2, image3, image4, image5;
  reg         glow1;
  wire signed [17:0] px = in_place[17:0], py = in_place[35:18], pz = in_place[53:36];
  wire [3:0]  own = in_pixel[35:32];
  wire signed [18:0] rounded = {pz[17], pz} + 19'sd2048;
  wire [6:0]  fewer = rounded < 0 ? 7'd0 : {1'b0, rounded[17:12]};
  wire [6:0]  asked = in_at_uv ? {3'd0, in_pixel[39:36]} : fewer + {3'd0, in_image[3:0]};
  // the offset is in whole images: turned into 1/16 texel
  wire signed [19:0] more_u = $signed({px, 2'd0}) >>> own, more_v = $signed({py, 2'd0}) >>> own;
  reg  signed [20:0] u1, v_1;
  reg         at_uv1;
  reg  [3:0]  own1, level1;
  // 2: in 1/256 texel of the texture's own largest size
  reg  [27:0] u2, v_2;
  reg  [3:0]  level2, level3, level4;
  // 3: in 1/256 texel of this size, and half a texel to the left and up
  reg  [17:0] u3, v_3;
  wire [27:0] u_there = u2 >> level2, v_there = v_2 >> level2;
  // 4: even and odd ones, across and down
  wire [9:0]  in_size = 10'h3ff >> level3;
  wire [9:0]  x0 = u3[17:8] & in_size, y0 = v_3[17:8] & in_size, x1 = (x0 + 10'd1) & in_size, y1 = (y0 + 10'd1) & in_size;
  reg  [9:0]  xs [0:1], ys [0:1];
  reg         odd_x4, odd_y4;                // the first one is odd
  reg  [7:0]  fx4, fy4;
  reg  [16:0] first;                         // where this size starts, in blocks
  always @* case (level4)
    4'd0: first = 17'd0;     4'd1: first = 17'd65536; 4'd2: first = 17'd81920;
    4'd3: first = 17'd86016; 4'd4: first = 17'd87040; 4'd5: first = 17'd87296;
    4'd6: first = 17'd87360; 4'd7: first = 17'd87376; default: first = 17'd87380;
  endcase
  // 5: the block's number in this texture. 6: in all of memory, {address without its last 3 bits, squeezed}
  reg  [16:0] near5 [0:3];
  reg  [29:0] line6 [0:3];
  wire [TW+22-1:0] with4, with6;             // {who, glows, the first one is odd, how far to the next, where in their blocks}
  wire [TW:0] who4;
  assign      with4 = {who4, odd_y4, odd_x4, fy4, fx4, ys[1][1], ys[0][1], xs[1][1]};
  wire        low4 = xs[0][1];
  wire        low6;
  delay #(.DW(TW+1), .N(4)) hold_who (.clk(clk), .d({in_who, in_pixel[40] && in_first}), .q(who4));
  delay #(.DW(TW+22), .N(2)) hold_with (.clk(clk), .d(with4), .q(with6));
  delay #(.DW(1), .N(2)) hold_low (.clk(clk), .d(low4), .q(low6));
  always @(posedge clk) begin
    {v1, v2, v3, v4, v5, v6} <= reset ? 6'd0 : {in_valid && in_ready, v1, v2, v3, v4, v5};
    image1 <= in_image; image2 <= image1; image3 <= image2; image4 <= image3; image5 <= image4;
    at_uv1 <= in_at_uv; own1 <= own;
    level1 <= in_at_uv ? (in_pixel[39:36] < in_image[3:0] ? in_image[3:0] : in_pixel[39:36]) : asked > 7'd8 ? 4'd8 : asked[3:0];
    u1  <= in_at_uv ? $signed({5'd0, in_pixel[15:0]}) + {more_u[19], more_u} : {{3{px[17]}}, px} + 21'sd4096;
    v_1 <= in_at_uv ? $signed({5'd0, in_pixel[31:16]}) + {more_v[19], more_v} : {{3{py[17]}}, py} + 21'sd4096;
    u2  <= at_uv1 ? {{3{u1[20]}}, u1, 4'd0} << own1 : {{2{u1[20]}}, u1, 5'd0};
    v_2 <= at_uv1 ? {{3{v_1[20]}}, v_1, 4'd0} << own1 : {{2{v_1[20]}}, v_1, 5'd0};
    level2 <= level1; level3 <= level2; level4 <= level3;
    u3 <= u_there[17:0] - 18'd128; v_3 <= v_there[17:0] - 18'd128;
    xs[0] <= x0[0] ? x1 : x0; xs[1] <= x0[0] ? x0 : x1; ys[0] <= y0[0] ? y1 : y0; ys[1] <= y0[0] ? y0 : y1;
    odd_x4 <= x0[0]; odd_y4 <= y0[0]; fx4 <= u3[7:0]; fy4 <= v_3[7:0];
  end
  generate for (g = 0; g < 4; g = g + 1) begin : g_line
    wire [9:0] x = xs[g%2], y = ys[g/2];
    wire [15:0] mixed = {y[9], x[9], y[8], x[8], y[7], x[7], y[6], x[6], y[5], x[5], y[4], x[4], y[3], x[3], y[2], x[2]};
    always @(posedge clk) begin
      near5[g] <= first + {1'b0, mixed};
      line6[g] <= image5[4] ? {image5[30:5], 3'd0, 1'b1} + {12'd0, near5[g], 1'b0} : {image5[30:5] + {9'd0, near5[g]}, 4'd0};
    end
  end endgenerate

  // ---------------------------------------------------------- what is in the cache
  // Lookups wait in a ring of 32. When something is missing, those after it start over.
  localparam LW = TW + 23 + 120;
  reg  [LW-1:0] ring [0:31];
  reg  [5:0]  put_at, look_at, done_at;
  wire [5:0]  inside_ring = put_at - done_at;
  reg         ring_full;
  reg  [5:0]  owed;                          // blocks on their way
  wire        q_hold;
  reg         clearing;
  reg  [S-1:0] clear_at;
  assign      hold = ring_full;
  reg         l1, l2, l3;
  reg  [LW-1:0] look1, look2, look3;
  wire [119:0] lines1 = look1[119:0], lines3 = look3[119:0];
  // a block's place. The last two bits are different for neighbours, the others are mixed so that sizes and textures don't meet
  function [S-1:0] place_of(input [29:0] line);
    reg [25:0] n;
    begin
      n = line[0] ? line[26:1] : line[29:4];
      place_of = {n[S-1:2] ^ n[2*S-5:S-2] ^ {{(S-6){1'b0}}, n[2*S-1:2*S-4]}, n[1:0]};
    end
  endfunction
  reg  [3:0]  here3;                         // it's there
  reg  [1:0]  turn;
  reg  [3:0]  got;                           // of what's missing, asked for already
  wire [3:0]  need = ~here3 & ~got;
  wire        busy3 = l3 && need != 4'd0;    // one of them a clock
  wire        ask_room = owed < 6'd60;
  wire [1:0]  which = need[0] ? 2'd0 : need[1] ? 2'd1 : need[2] ? 2'd2 : 2'd3;
  wire [29:0] missing = which[1] ? (which[0] ? lines3[119:90] : lines3[89:60]) : (which[0] ? lines3[59:30] : lines3[29:0]);
  wire        asks_now = busy3 && ask_room;
  // What's compared with the missing one is compared with all four a clock before, or beside it: there'd be no time for it after
  reg  [15:0] same_as;                       // for each of the four: which others are the same block
  wire [3:0]  same = same_as[4*which +: 4];
  wire [119:0] lines2 = look2[119:0];
  always @(posedge clk) if (!still) for (k = 0; k < 16; k = k + 1) same_as[k] <= lines2[30*(k/4) +: 30] == lines2[30*(k%4) +: 30];
  wire        leaves = l3 && ((need & ~(asks_now ? same : 4'd0)) == 4'd0) && (!busy3 || ask_room);
  wire        still = l3 && !leaves;         // it stays, and so does everything behind it
  wire        go = look_at != put_at && !q_hold && !clearing && !still;
  always @(posedge clk) begin
    if (v6) ring[put_at[4:0]] <= {with6, low6, line6[3], line6[2], line6[1], line6[0]};
    ring_full <= inside_ring >= 6'd20;       // a few more may be on their way
    if (!still) begin
      look1 <= ring[look_at[4:0]]; look2 <= look1; look3 <= look2;
    end
    got <= leaves || !l3 ? 4'd0 : asks_now ? got | same : got;
    ev_miss <= !reset && asks_now;
    owed <= reset ? 6'd0 : owed + {5'd0, asks_now} - {5'd0, block_done};
    if (reset) begin put_at <= 6'd0; look_at <= 6'd0; done_at <= 6'd0; {l1, l2, l3} <= 3'd0; clearing <= 1'b1; clear_at <= {S{1'b0}}; end
    else begin
      clear_at <= clear_at + 1'b1; if (&clear_at) clearing <= 1'b0;
      if (v6) put_at <= put_at + 6'd1;
      if (leaves) done_at <= done_at + 6'd1;
      if (!still) begin look_at <= look_at + {5'd0, go}; {l1, l2, l3} <= {go, l1, l2}; end
    end
  end
  reg  [4*S-1:0] places3;
  wire [4*S-1:0] places2;
  wire [S-1:0] missing_place = places3[S*which +: S];
  always @(posedge clk) if (!still) places3 <= places2;
  generate for (g = 0; g < 4; g = g + 1) begin : g_tags
    reg  [30:0] tags [0:(1<<S)-1];           // {valid, line}, the same in all four
    reg  [30:0] tag2;
    reg  [S-1:0] place2;
    wire [S-1:0] place1 = place_of(lines1[30*g +: 30]);
    reg  [3:0]  at1, at2, line2;             // the same place as each of the four after it, and the same block
    assign      places2[S*g +: S] = place2;
    always @* for (k = 0; k < 4; k = k + 1) begin
      at1[k] = place1 == places3[S*k +: S]; at2[k] = place2 == places3[S*k +: S]; line2[k] = lines2[30*g +: 30] == lines3[30*k +: 30];
    end
    always @(posedge clk) begin
      if (clearing) tags[clear_at] <= 31'd0; else if (asks_now) tags[missing_place] <= {1'b1, missing};
      if (!still) begin
        tag2 <= asks_now && at1[which] ? {1'b1, missing} : tags[place1]; place2 <= place1;
        here3[g] <= asks_now && at2[which] ? line2[which] : tag2 == {1'b1, look2[30*g +: 30]};
      end else if (asks_now && at2[which]) tag2 <= {1'b1, missing};
    end
  end endgenerate
  wire        a_empty;
  wire [29:0] a_line;
  assign      ask_valid = !a_empty;
  assign      ask_addr = {a_line[29:1], 2'd0, a_line[0]};
  sync_fifo #(.DW(30), .LOG(6)) asks (
    .clk(clk), .reset(reset), .push(asks4), .pop(ask_valid && ask_ready), .din(missing4), .head(a_line), .empty(a_empty), .quiet(), .nearly_full());

  // ------------------------------------------------------------ fill, and read
  // Lookups are numbered as they leave. A place is free for a new block when the last one that reads it has done so, and a lookup can read when
  // as many blocks are in place as had been asked for when it left.
  localparam QW = TW + 23 + 7 + 4*S;
  wire [QW-1:0] q_first;
  reg  [QW-1:0] q;                           // from a memory block, so it gets a register before anything is made of it
  reg         q_valid;
  wire        q_empty, r_empty, f_empty, f_wait;
  wire [127:0] r_data;
  reg  [7:0]  leaving, reading;              // numbers of the next to leave, and to read
  reg  [6:0]  asked_for, arrived;
  reg  [1:0]  beat;
  wire [7:0]  f_after;
  wire [S-1:0] f_place;
  wire [7:0]  passed = reading - f_after;
  wire        fills_beat = !f_empty && !r_empty && (!f_wait || (passed != 8'd0 && !passed[7]));
  wire        block_done = fills_beat && beat == 2'd3;
  reg         done1;
  wire [6:0]  enough = arrived - q[4*S +: 7];
  wire        read = q_valid && !enough[6];
  wire        q_next = !q_valid || read;
  always @(posedge clk) begin if (q_next) q <= q_first; q_valid <= !reset && (!q_next || !q_empty); end
  wire [6:0]  asked_next = asked_for + {6'd0, asks_now};
  // who reads each place last. Neighbours' places end differently, so there are four of these
  wire [7:0]  last_of [0:3];
  // Looked up a clock after something is asked for, and noted a clock late too: so nobody waits for the one that asked
  reg         asks4, asks5, leaves4;
  reg  [29:0] missing4;
  reg  [S-1:0] place4, place5;
  reg  [4*S-1:0] places4;
  reg  [7:0]  leaving4, leaving5, last5;
  wire [7:0]  ahead = last5 - reading;                       // it's still inside if it's between those two
  wire        inside_still = ahead < leaving5 - reading;
  always @(posedge clk) begin
    asks4 <= !reset && asks_now; asks5 <= !reset && asks4; leaves4 <= !reset && leaves;
    missing4 <= missing; place4 <= missing_place; place5 <= place4; places4 <= places3;
    leaving4 <= leaving; leaving5 <= leaving4; last5 <= last_of[place4[1:0]];
  end
  sync_fifo #(.DW(S+9), .LOG(6)) to_fill (
    .clk(clk), .reset(reset), .push(asks5), .pop(block_done), .din({inside_still, last5, place5}), .head({f_wait, f_after, f_place}), .empty(f_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(QW), .LOG(7), .ROOM(10)) lookups (
    .clk(clk), .reset(reset), .push(leaves), .pop(q_next && !q_empty), .din({look3[LW-1:120], asked_next, places3}), .head(q_first), .empty(q_empty), .quiet(), .nearly_full(q_hold));
  sync_fifo #(.DW(128), .LOG(8)) answers (
    .clk(clk), .reset(reset), .push(rvalid), .pop(fills_beat), .din(rdata), .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  always @(posedge clk) begin
    beat <= reset ? 2'd0 : beat + {1'b0, fills_beat};
    done1 <= !reset && block_done;
    arrived <= reset ? 7'd0 : arrived + {6'd0, done1};
    asked_for <= reset ? 7'd0 : asked_next;
    leaving <= reset ? 8'd0 : leaving + {7'd0, leaves};
    reading <= reset ? 8'd0 : reading + {7'd0, read};
  end
  generate for (g = 0; g < 4; g = g + 1) begin : g_last
    reg  [7:0]  lasts [0:(1<<(S-2))-1];
    wire [3:0]  mine = {places4[3*S +: 2] == g[1:0], places4[2*S +: 2] == g[1:0], places4[S +: 2] == g[1:0], places4[0 +: 2] == g[1:0]};
    wire [S-1:0] my_place = mine[0] ? places4[0 +: S] : mine[1] ? places4[S +: S] : mine[2] ? places4[2*S +: S] : places4[3*S +: S];
    assign      last_of[g] = lasts[place4[S-1:2]];
    always @(posedge clk) if (leaves4 && mine != 4'd0) lasts[my_place[S-1:2]] <= leaving4;
  end endgenerate
  // {who, glows, odd_y, odd_x, fy, fx, inner y odd, inner y even, inner x odd, inner x even}
  wire [TW+22:0] w = q[4*S+7 +: TW+23];
  reg         r1, r2, r3;
  wire [31:0] four3 [0:3];
  wire [TW+18:0] w3;
  delay #(.DW(TW+19), .N(3)) hold_w (.clk(clk), .d(w[TW+22:4]), .q(w3));
  generate for (g = 0; g < 4; g = g + 1) begin : g_data
    (* no_rw_check *) reg [63:0] data [0:(2<<S)-1];           // {block, upper or lower two rows}: two texels
    reg         we;
    reg  [S:0]  at, to;
    reg  [63:0] d, d2;
    reg         right1, right2;
    reg  [31:0] texel3;
    assign      four3[g] = texel3;
    always @(posedge clk) begin
      we <= fills_beat && beat[0] == (g/2 == 1); d <= {r_data[32*(g%2)+64 +: 32], r_data[32*(g%2) +: 32]};
      to <= {f_place, beat[1]}; at <= {q[S*g +: S], w[2+g/2]}; right1 <= w[g%2];
      if (we) data[to] <= d;
      d2 <= data[at]; right2 <= right1; texel3 <= right2 ? d2[63:32] : d2[31:0];
    end
  end endgenerate

  // ---------------------------------------------------------------------- blend
  // 4: in order. Then across, and down; the products get a clock to travel
  wire        odd_x3 = w3[16], odd_y3 = w3[17];
  reg  [31:0] nw4, ne4, sw4, se4;
  reg  [7:0]  bx4, by4;
  reg         glow4;
  reg  [31:0] near5_t;
  reg         glow5;
  wire [7:0]  by8;
  reg  [12:4] r;
  wire [1:0]  w12;                           // {solid, glows}
  delay #(.DW(8), .N(4)) hold_by (.clk(clk), .d(by4), .q(by8));
  delay #(.DW(2), .N(7)) hold_kind (.clk(clk), .d({near5_t[31], glow5 && !near5_t[24]}), .q(w12));
  wire [TW-1:0] who_out;
  delay #(.DW(TW), .N(9)) hold_out (.clk(clk), .d(w3[TW+18:19]), .q(who_out));
  always @(posedge clk) begin
    {r1, r2, r3} <= reset ? 3'd0 : {read, r1, r2};
    r <= reset ? 9'd0 : {r[11:4], r3};
    nw4 <= four3[{odd_y3, odd_x3}]; ne4 <= four3[{odd_y3, !odd_x3}]; sw4 <= four3[{!odd_y3, odd_x3}]; se4 <= four3[{!odd_y3, !odd_x3}];
    bx4 <= w3[7:0]; by4 <= w3[15:8]; glow4 <= w3[18];
    near5_t <= by4[7] ? (bx4[7] ? se4 : sw4) : (bx4[7] ? ne4 : nw4); glow5 <= glow4;
    out_valid <= !reset && r[12]; out_who <= who_out;
    out[51:39] <= !w12[1] ? 13'd0 : w12[0] ? 13'd2048 : 13'd4096;
  end
  generate for (g = 0; g < 3; g = g + 1) begin : g_blend
    wire        [7:0]  nw = nw4[16-8*g +: 8], ne = ne4[16-8*g +: 8], sw = sw4[16-8*g +: 8], se = se4[16-8*g +: 8];
    reg         [7:0]  a5, b5, a6, b6, a7, b7, x5;
    reg  signed [8:0]  da5, db5;
    reg  signed [17:0] pa6, pa7, pb6, pb7;
    reg         [15:0] t8, t9, t10, l8;
    reg  signed [16:0] dt9;
    reg         [7:0]  y9;
    reg  signed [25:0] pt10, pt11;
    reg         [15:0] t11;
    wire signed [17:0] ta = $signed({2'd0, a7, 8'd0}) + pa7, tb = $signed({2'd0, b7, 8'd0}) + pb7;
    wire signed [25:0] sum = $signed({2'd0, t11, 8'd0}) + pt11;
    wire        [15:0] v = sum[23:8];
    reg         [15:0] v12;
    wire        [24:0] wide = {1'b0, v12, 8'd0} + {9'd0, v12};
    always @(posedge clk) begin
      a5 <= nw; da5 <= $signed({1'b0, ne}) - $signed({1'b0, nw}); b5 <= sw; db5 <= $signed({1'b0, se}) - $signed({1'b0, sw}); x5 <= bx4;
      pa6 <= da5 * $signed({1'b0, x5}); pb6 <= db5 * $signed({1'b0, x5}); a6 <= a5; b6 <= b5;
      pa7 <= pa6; pb7 <= pb6; a7 <= a6; b7 <= b6;
      t8 <= ta[15:0]; l8 <= tb[15:0];
      dt9 <= $signed({1'b0, l8}) - $signed({1'b0, t8}); t9 <= t8; y9 <= by8;
      pt10 <= dt9 * $signed({1'b0, y9}); t10 <= t9;
      pt11 <= pt10; t11 <= t10;
      v12 <= v;
      out[13*g +: 13] <= wide[24:12] >= 13'd4095 ? 13'd4096 : wide[24:12];
    end
  end endgenerate
endmodule
