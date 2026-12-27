// Works out how much light falls on each pixel, from a light map kept apart from the
// texture. Every pixel gets an answer, in order; without a light map it means nothing.
//
// A light map is stored like the largest version of a texture, see texture_unit. Its
// texels are far apart: each covers 2^spacing of the triangle's own. A pixel gets a
// blend of the four around it. With coarser light, blocks share the choice of the four.
//
//   pixel -> cell_pick -> cell_blend -> light
//               |             ^
//               four lookups, through a small cache
//
// It also does shine: a picture of what's around, which shiny things reflect. That is stored the same way, but
// every pixel has a place on it of its own, instead of one that comes from the texture's. The
// "spacing" is then how many times smaller than 1024x1024 the picture is.
//
// The cache looks ahead as texture_unit's does: something new is put in place only when
// the lookup that asked for it gets to the front.
module light_unit #(parameter LINES_LOG = 6) (        // blocks in the cache: 64 is 4 KB
  input              clk, reset,
  input              in_valid,
  output             in_ready,       // doesn't depend on in_valid
  input      [67:0]  in_light,       // see below. All of it 0 when there is no light map
  input              in_fresh,       // first of its block
  input      [3:0]   in_block,
  input      [15:0]  in_u, in_v,     // texels, 4 fraction bits
  input      [35:0]  in_shine,       // {down, across} the picture, 10 bits each and 8 fraction bits
  output             out_valid,
  input              out_ready,
  output     [23:0]  out_light,
  output reg         ev_miss,
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  input              rvalid,
  input      [127:0] rdata
);
  // the light map's address, whether it's shine (bit 4), spacing (the low bits), and where u and v are 0
  wire         shine = in_light[4];
  wire [25:0]  c_start;
  reg  [25:0]  start1;
  wire         p_valid, p_miss, p_hold, c_empty, hold_l, hold_q;
  wire [3:0]   p_place, unused_level;
  wire [8:0]   p_fu, p_fv;
  wire [19:0]  c_cell;
  reg          hold_miss, clearing;
  reg  [1:0]   corner;
  wire         look = !c_empty && !hold_l && !hold_miss && !clearing;
  cell_pick pick (
    .clk(clk), .reset(reset),
    .in_on(in_light[31:0] != 0), .in_tag(in_light[31:6]), .in_off_u(shine ? 21'd0 : {3'd0, in_light[49:32]}), .in_off_v(shine ? 21'd0 : {3'd0, in_light[67:50]}),
    .in_valid(in_valid), .in_ready(in_ready), .in_fresh(in_fresh), .in_block(in_block), .in_level(in_light[3:0]), .in_u(shine ? {2'd0, in_shine[17:0]} : {in_u, 4'd0}), .in_v(shine ? {2'd0, in_shine[35:18]} : {in_v, 4'd0}),
    .out_valid(p_valid), .out_miss(p_miss), .out_place(p_place), .out_fu(p_fu), .out_fv(p_fv), .out_hold(p_hold),
    .want_empty(c_empty), .want({unused_level, c_cell}), .want_tag(c_start), .want_pop(look && corner == 2'd3));

  // ------------------------------------------------- four lookups for a new cell
  reg          a1, a2, a3, a4;
  reg  [9:0]   x1, y1;
  reg  [15:0]  near1;
  reg  [25:0]  line2, line3, line4;
  reg  [LINES_LOG-1:0] spot2, spot3, spot4;
  reg  [3:0]   inner2, inner3, inner4;
  reg  [26:0]  tags [0:(1<<LINES_LOG)-1];    // {valid, block}
  reg  [26:0]  tag3;
  reg          miss4;
  reg  [LINES_LOG-1:0] clear_at;
  integer i;
  always @* for (i = 0; i < 8; i = i + 1) begin near1[2*i] = x1[i+2]; near1[2*i+1] = y1[i+2]; end
  always @(posedge clk) begin
    a1 <= !reset && look; a2 <= !reset && a1; a3 <= !reset && a2; a4 <= !reset && a3;
    x1 <= c_cell[9:0] + {9'd0, corner[0]}; y1 <= c_cell[19:10] + {9'd0, corner[1]};
    start1 <= c_start;
    line2 <= start1 + {10'd0, near1}; spot2 <= near1[LINES_LOG-1:0]; inner2 <= {y1[1:0], x1[1:0]};
    line3 <= line2; spot3 <= spot2; inner3 <= inner2; tag3 <= tags[spot2];
    line4 <= line3; spot4 <= spot3; inner4 <= inner3; miss4 <= tag3 != {1'b1, line3};
    if (clearing) tags[clear_at] <= 27'd0;
    else if (a2) tags[spot2] <= {1'b1, line2};
    if (reset) begin corner <= 2'd0; clearing <= 1'b1; clear_at <= 0; end
    else begin
      if (look) corner <= corner + 2'd1;
      clear_at <= clear_at + 1'b1;
      if (&clear_at) clearing <= 1'b0;
    end
  end

  // --------------------------------------------------------------- the memory
  wire         ask_empty, r_empty, r_pop, block_in;
  wire [25:0]  ask_line;
  wire [127:0] r_data;
  reg  [3:0]   owed;                         // blocks asked for and not in the cache yet
  sync_fifo #(.DW(26), .LOG(4)) asks (
    .clk(clk), .reset(reset), .push(a4 && miss4), .pop(ask_valid && ask_ready), .din(line4),
    .head(ask_line), .empty(ask_empty), .quiet(), .nearly_full());
  assign ask_valid = !ask_empty;
  assign ask_addr  = {ask_line, 6'd0};
  sync_fifo #(.DW(128), .LOG(6)) answers (    // room for 16 blocks
    .clk(clk), .reset(reset), .push(rvalid), .pop(r_pop), .din(rdata),
    .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  always @(posedge clk) begin
    ev_miss <= !reset && a4 && miss4;
    hold_miss <= owed >= 4'd9;               // up to 5 more can already be on their way
    if (reset) owed <= 4'd0;
    else owed <= owed + {3'd0, a4 && miss4} - {3'd0, block_in};
  end

  wire         l_empty, l_pop, l_miss;
  wire [LINES_LOG-1:0] l_spot;
  wire [3:0]   l_inner;
  sync_fifo #(.DW(1+LINES_LOG+4), .LOG(5), .ROOM(6)) lookups (
    .clk(clk), .reset(reset), .push(a4), .pop(l_pop), .din({miss4, spot4, inner4}),
    .head({l_miss, l_spot, l_inner}), .empty(l_empty), .quiet(), .nearly_full(hold_l));
  reg  [127:0] cache [0:(4<<LINES_LOG)-1];   // a row of a block in each word
  reg  [1:0]   beat;
  reg          filled;
  assign r_pop    = !l_empty && l_miss && !filled && !r_empty;
  assign block_in = r_pop && beat == 2'd3;
  assign l_pop    = !l_empty && (!l_miss || filled) && !hold_q;
  // the four texels, put together
  reg          w1, w2, w3;
  reg  [127:0] row1;
  reg  [1:0]   col1, seen;
  reg  [23:0]  texel2;
  reg  [95:0]  four3;
  always @(posedge clk) begin
    if (r_pop) cache[{l_spot, beat}] <= r_data;
    row1 <= cache[{l_spot, l_inner[3:2]}]; col1 <= l_inner[1:0];
    texel2 <= row1[col1*32 +: 24];
    if (w2) four3 <= {texel2, four3[95:24]};
    w1 <= !reset && l_pop; w2 <= !reset && w1; w3 <= !reset && w2 && seen == 2'd3;
    if (reset) begin beat <= 2'd0; filled <= 1'b0; seen <= 2'd0; end
    else begin
      if (r_pop) beat <= beat + 2'd1;
      if (block_in) filled <= 1'b1; else if (l_pop) filled <= 1'b0;
      if (w2) seen <= seen + 2'd1;
    end
  end

  wire         unused_extra;
  cell_blend blend (
    .clk(clk), .reset(reset), .in_valid(p_valid), .in_miss(p_miss), .in_place(p_place), .in_fu(p_fu), .in_fv(p_fv), .in_hold(p_hold),
    .found_valid(w3), .found(four3), .found_hold(hold_q),
    .out_valid(out_valid), .out_ready(out_ready), .out_color(out_light), .out_extra(unused_extra));
endmodule
