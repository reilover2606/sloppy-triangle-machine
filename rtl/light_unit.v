// Works out how much light falls on each pixel, from a light map kept apart from the
// texture. Every pixel gets an answer, in order; 128 leaves its color as it is.
//
// A light map is stored like the largest version of a texture, see texture_unit. Its
// texels are far apart: each covers 2^spacing of the triangle's own. A pixel lies
// between four of them, its cell, and gets a blend of the four.
//
// With coarser light, the first visible pixel of each 2x2, 4x4 or 8x8 block chooses the
// cell for all of them. Each still blends for its own place, up to the cell's edge. So
// the light stays smooth, and is wrong only where it changes a lot within a block.
//
//   pixel -> place on the map -> cell -> one of the 16 cells at hand? -> queue -> blend
//                                          no: four lookups, through a small cache
//
// The cells and the cache look ahead as texture_unit's cache does: something new is put
// in place only when the pixel that asked for it gets to the front.
module light_unit #(parameter LINES_LOG = 6) (        // blocks in the cache: 64 is 4 KB
  input              clk, reset,
  input      [67:0]  light,          // see below. All of it 0 when there is no light map
  input      [1:0]   rate_log,       // 0: every pixel for itself, 1: 2x2, 2: 4x4, 3: 8x8
  input              in_valid,
  output             in_ready,       // doesn't depend on in_valid
  input              in_new,         // first of a tile
  input      [2:0]   in_row, in_col,
  input      [15:0]  in_u, in_v,     // texels, 4 fraction bits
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
  // the light map's address, spacing (its low bits), and where u and v are 0
  wire [25:0] start = light[31:6];
  wire [3:0]  spacing = light[3:0];
  wire [17:0] off_u = light[49:32], off_v = light[67:50];
  wire        on = light[31:0] != 0;
  reg         on0;
  reg  [25:0] start0;
  always @(posedge clk) begin on0 <= on; start0 <= start; end    // settled before the first pixel

  // ------------------------------------------------------------- a pixel's cell
  wire         hold_p, hold_c;
  assign       in_ready = !hold_p && !hold_c;
  // 1, 2: place on the map, in 1/256 of its texels
  reg          v1, v2, v3, v4, v5, new1, new2;
  reg  [3:0]   block1, block2;
  reg  [17:0]  pu1, pv1, pu2, pv2, pu3, pv3;
  wire [19:0]  u_wide = {in_u, 4'd0} >> spacing, v_wide = {in_v, 4'd0} >> spacing;
  // 3: the cell, its own or the block's
  reg  [15:0]  have;
  reg  [19:0]  chosen [0:15];
  wire         fresh2 = rate_log == 2'd0 || new2 || !have[block2];
  wire [19:0]  own2 = {pv2[17:8], pu2[17:8]};
  reg  [19:0]  cell3, cell4, cell5;
  // 4: what is in the cell's place now, and how far into the cell the pixel is
  reg  [16:0]  marks [0:15];                 // {valid, rest of the cell's number}
  reg  [16:0]  mark4;
  reg  [17:0]  du4, dv4;
  // 5: is it there? And the shares of its right and lower side
  reg          miss5;
  reg  [8:0]   fu5, fv5;
  wire [3:0]   place3 = {cell3[11:10], cell3[1:0]}, place4 = {cell4[11:10], cell4[1:0]};
  wire [15:0]  rest3 = {cell3[19:12], cell3[9:2]}, rest4 = {cell4[19:12], cell4[9:2]};
  reg  [3:0]   place5;
  function [8:0] part(input [17:0] d);
    part = d[17] ? 9'd0 : d[16:8] != 0 ? 9'd256 : {1'b0, d[7:0]};
  endfunction
  integer i;
  always @(posedge clk) begin
    v1 <= !reset && in_valid && in_ready; v2 <= !reset && v1; v3 <= !reset && v2; v4 <= !reset && v3; v5 <= !reset && v4;
    new1 <= in_new; new2 <= new1; pu1 <= u_wide[17:0]; pv1 <= v_wide[17:0];
    block1 <= rate_log == 2'd1 ? {in_row[2:1], in_col[2:1]} : rate_log == 2'd2 ? {2'd0, in_row[2], in_col[2]} : 4'd0;
    pu2 <= pu1 + off_u; pv2 <= pv1 + off_v; block2 <= block1;
    cell3 <= fresh2 ? own2 : chosen[block2]; pu3 <= pu2; pv3 <= pv2;
    if (v2 && fresh2) chosen[block2] <= own2;
    if (reset) have <= 16'd0; else if (v2) have <= (new2 ? 16'd0 : have) | (16'd1 << block2);
    mark4 <= marks[place3]; du4 <= pu3 - {cell3[9:0], 8'd0}; dv4 <= pv3 - {cell3[19:10], 8'd0}; cell4 <= cell3;
    // another light map, or new light after a reset
    if (reset || start != start0) for (i = 0; i < 16; i = i + 1) marks[i] <= 17'd0;
    else if (v3 && on0) marks[place3] <= {1'b1, rest3};
    miss5 <= on0 && mark4 != {1'b1, rest4}; fu5 <= part(du4); fv5 <= part(dv4); place5 <= place4; cell5 <= cell4;
  end

  // ------------------------------------------------- four lookups for a new cell
  wire         c_empty, hold_l;
  wire [19:0]  c_cell;
  reg          hold_miss, clearing;
  reg  [1:0]   corner;
  wire         look = !c_empty && !hold_l && !hold_miss && !clearing;
  sync_fifo #(.DW(20), .LOG(4), .ROOM(7)) wanted (
    .clk(clk), .reset(reset), .push(v5 && miss5), .pop(look && corner == 2'd3), .din(cell5),
    .head(c_cell), .empty(c_empty), .quiet(), .nearly_full(hold_c));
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
  always @* for (i = 0; i < 8; i = i + 1) begin near1[2*i] = x1[i+2]; near1[2*i+1] = y1[i+2]; end
  always @(posedge clk) begin
    a1 <= !reset && look; a2 <= !reset && a1; a3 <= !reset && a2; a4 <= !reset && a3;
    x1 <= c_cell[9:0] + {9'd0, corner[0]}; y1 <= c_cell[19:10] + {9'd0, corner[1]};
    line2 <= start0 + {10'd0, near1}; spot2 <= near1[LINES_LOG-1:0]; inner2 <= {y1[1:0], x1[1:0]};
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

  wire         l_empty, l_pop, l_miss, hold_q;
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

  // ------------------------------------------------- pixels, waiting for theirs
  wire         p_empty, p_pop, p_miss, p_on, q_empty, hold_o;
  wire [3:0]   p_place;
  wire [8:0]   p_fu, p_fv;
  wire [95:0]  q_four;
  sync_fifo #(.DW(24), .LOG(6), .ROOM(7)) pixels (
    .clk(clk), .reset(reset), .push(v5), .pop(p_pop), .din({on0, miss5, place5, fu5, fv5}),
    .head({p_on, p_miss, p_place, p_fu, p_fv}), .empty(p_empty), .quiet(), .nearly_full(hold_p));
  sync_fifo #(.DW(96), .LOG(3), .ROOM(4)) found (
    .clk(clk), .reset(reset), .push(w3), .pop(p_pop && p_miss), .din(four3),
    .head(q_four), .empty(q_empty), .quiet(), .nearly_full(hold_q));
  assign p_pop = !p_empty && (!p_miss || !q_empty) && !hold_o;

  // blend across, then down. The products get a clock to travel.
  reg  [95:0]  cells [0:15];
  reg  [95:0]  four1;
  reg  [8:0]   fu1, fv1, fu2, fv2, fv3, fv4, fv5b, fv6;
  reg  [8:1]   b;
  reg  [8:1]   lit;
  always @(posedge clk) begin
    if (p_pop && p_miss) cells[p_place] <= q_four;
    four1 <= p_miss ? q_four : cells[p_place]; fu1 <= p_fu; fv1 <= p_fv;
    fu2 <= fu1; fv2 <= fv1; fv3 <= fv2; fv4 <= fv3; fv5b <= fv4; fv6 <= fv5b;
    b <= reset ? 8'd0 : {b[7:1], p_pop}; lit <= {lit[7:1], p_on};
  end
  wire [23:0] answer;
  genvar c;
  generate
    for (c = 0; c < 3; c = c + 1) begin : g_color
      wire [7:0] nw = four1[c*8 +: 8], ne = four1[24+c*8 +: 8], sw = four1[48+c*8 +: 8], se = four1[72+c*8 +: 8];
      reg         [7:0]  nw2, nw3, nw4, sw2, sw3, sw4;
      reg  signed [8:0]  north2, south2;     // differences
      reg  signed [18:0] n3, n4, s3, s4;
      reg         [15:0] top5, low5, top6, top7;
      reg  signed [16:0] down6;
      reg  signed [26:0] d7;
      reg         [7:0]  out8;
      wire signed [18:0] n_sum = $signed({3'd0, nw4, 8'd0}) + n4, s_sum = $signed({3'd0, sw4, 8'd0}) + s4;
      wire signed [27:0] sum = $signed({4'd0, top7, 8'd0}) + {d7[26], d7};
      always @(posedge clk) begin
        nw2 <= nw; sw2 <= sw; north2 <= $signed({1'b0, ne}) - $signed({1'b0, nw}); south2 <= $signed({1'b0, se}) - $signed({1'b0, sw});
        n3 <= north2 * $signed({1'b0, fu2}); s3 <= south2 * $signed({1'b0, fu2}); nw3 <= nw2; sw3 <= sw2;
        n4 <= n3; s4 <= s3; nw4 <= nw3; sw4 <= sw3;
        top5 <= n_sum[15:0]; low5 <= s_sum[15:0];
        down6 <= $signed({1'b0, low5}) - $signed({1'b0, top5}); top6 <= top5;
        d7 <= down6 * $signed({1'b0, fv6}); top7 <= top6;
        out8 <= lit[7] ? sum[23:16] : 8'd128;
      end
      assign answer[c*8 +: 8] = out8;
    end
  endgenerate
  wire o_empty;
  sync_fifo #(.DW(24), .LOG(4), .ROOM(11)) done (
    .clk(clk), .reset(reset), .push(b[8]), .pop(out_valid && out_ready), .din(answer),
    .head(out_light), .empty(o_empty), .quiet(), .nearly_full(hold_o));
  assign out_valid = !o_empty;
endmodule
