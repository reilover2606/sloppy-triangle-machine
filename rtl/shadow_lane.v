// Looks pixels up on the shadow map, through a cache that looks ahead as light_unit's does. Every pixel
// gets an answer, in order. The map is a picture as pixel_writer makes it, so 64 bytes are 16 of its
// pixels in a row; the cache has room for 256 of those: 4 next to each other, 64 rows down.
module shadow_lane #(parameter ROOM = 60) (
  input              clk, reset,
  input              fresh,          // forget the last frame's map
  input      [31:0]  base,
  // pixels, never refused, but stop soon when hold is high: up to ROOM - 2 more may come
  input              in_valid,
  input              in_known,       // it's something the sun can shine on
  input              in_look,        // and it's on the map
  input      [7:0]   in_spot,
  input      [15:0]  in_line,
  input      [3:0]   in_texel,
  input      [15:0]  in_depth,
  output             hold,
  output             out_valid,
  input              out_ready,
  output             out_known, out_dark,
  // memory: 64 bytes at a time, answers in order and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  input              rvalid,
  input      [127:0] rdata
);
  wire         i_empty, i_pop, i_known, i_look, hold_l, hold_o;
  wire [7:0]   i_spot;
  wire [15:0]  i_line, i_depth;
  wire [3:0]   i_texel;
  sync_fifo #(.DW(46), .LOG(7), .ROOM(ROOM)) waiting (
    .clk(clk), .reset(reset), .push(in_valid), .pop(i_pop), .din({in_known, in_look, in_spot, in_line, in_texel, in_depth}),
    .head({i_known, i_look, i_spot, i_line, i_texel, i_depth}), .empty(i_empty), .quiet(), .nearly_full(hold));
  reg          clearing, hold_miss;
  reg  [7:0]   clear_at;
  assign       i_pop = !i_empty && !clearing && !hold_l && !hold_miss;

  // 1: the block. 2: what is there now. 3: is it the same?
  reg          v1, v2, v3, known1, known2, known3, look1, look2, look3, miss3;
  reg  [7:0]   spot1, spot2, spot3;
  reg  [15:0]  line1, line2, line3, depth1, depth2, depth3;
  reg  [3:0]   texel1, texel2, texel3;
  reg  [16:0]  tags [0:255];                 // {valid, line}
  reg  [16:0]  tag2;
  always @(posedge clk) begin
    v1 <= !reset && i_pop; v2 <= !reset && v1; v3 <= !reset && v2;
    known1 <= i_known; look1 <= i_look; spot1 <= i_spot; line1 <= i_line; texel1 <= i_texel; depth1 <= i_depth;
    known2 <= known1; look2 <= look1; spot2 <= spot1; line2 <= line1; texel2 <= texel1; depth2 <= depth1; tag2 <= tags[spot1];
    known3 <= known2; look3 <= look2; spot3 <= spot2; line3 <= line2; texel3 <= texel2; depth3 <= depth2; miss3 <= look2 && tag2 != {1'b1, line2};
    if (clearing) tags[clear_at] <= 17'd0;
    else if (v1 && look1) tags[spot1] <= {1'b1, line1};
    if (reset || fresh) begin clearing <= 1'b1; clear_at <= 8'd0; end
    else begin clear_at <= clear_at + 8'd1; if (&clear_at) clearing <= 1'b0; end
  end

  // --------------------------------------------------------------- the memory
  wire         a_empty, r_empty, r_pop, block_in;
  wire [15:0]  a_line;
  wire [127:0] r_data;
  reg  [4:0]   owed;                         // blocks asked for and not in the cache yet
  sync_fifo #(.DW(16), .LOG(5)) asks (
    .clk(clk), .reset(reset), .push(v3 && miss3), .pop(ask_valid && ask_ready), .din(line3),
    .head(a_line), .empty(a_empty), .quiet(), .nearly_full());
  assign ask_valid = !a_empty;
  assign ask_addr  = base + {10'd0, a_line, 6'd0};
  sync_fifo #(.DW(128), .LOG(7)) answers (
    .clk(clk), .reset(reset), .push(rvalid), .pop(r_pop), .din(rdata),
    .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  always @(posedge clk) begin
    hold_miss <= owed >= 5'd24;              // up to 5 more can already be on their way
    if (reset) owed <= 5'd0;
    else owed <= owed + {4'd0, v3 && miss3} - {4'd0, block_in};
  end

  wire         l_empty, l_pop, l_known, l_look, l_miss;
  wire [7:0]   l_spot;
  wire [3:0]   l_texel;
  wire [15:0]  l_depth;
  sync_fifo #(.DW(31), .LOG(6), .ROOM(6)) lookups (
    .clk(clk), .reset(reset), .push(v3), .pop(l_pop), .din({known3, look3, miss3, spot3, texel3, depth3}),
    .head({l_known, l_look, l_miss, l_spot, l_texel, l_depth}), .empty(l_empty), .quiet(), .nearly_full(hold_l));
`ifndef YOSYS                             // which doesn't know this for other chips
  (* ram_style = "ultra" *)              // AMD chips' largest memory blocks: the small ones run out first
`endif
  reg  [127:0] cache [0:1023];
  reg  [1:0]   beat;
  reg          filled;
  assign r_pop    = !l_empty && l_miss && !filled && !r_empty;
  assign block_in = r_pop && beat == 2'd3;
  assign l_pop    = !l_empty && (!l_miss || filled) && !hold_o;
  reg          w1, w2, w3, k1, k2, k3, s1, s2, dark3;
  reg  [127:0] row1;
  reg  [1:0]   col1;
  reg  [15:0]  d1, d2, there2;
  always @(posedge clk) begin
    if (r_pop) cache[{l_spot, beat}] <= r_data;
    row1 <= cache[{l_spot, l_texel[3:2]}]; col1 <= l_texel[1:0]; k1 <= l_known; s1 <= l_look; d1 <= l_depth;
    there2 <= row1[{col1, 5'd8} +: 16]; k2 <= k1; s2 <= s1; d2 <= d1;
    dark3 <= s2 && there2 > d2; k3 <= k2;
    w1 <= !reset && l_pop; w2 <= !reset && w1; w3 <= !reset && w2;
    if (reset) begin beat <= 2'd0; filled <= 1'b0; end
    else begin
      if (r_pop) beat <= beat + 2'd1;
      if (block_in) filled <= 1'b1; else if (l_pop) filled <= 1'b0;
    end
  end
  wire o_empty;
  sync_fifo #(.DW(2), .LOG(4), .ROOM(6)) finished (
    .clk(clk), .reset(reset), .push(w3), .pop(out_valid && out_ready), .din({k3, dark3}),
    .head({out_known, out_dark}), .empty(o_empty), .quiet(), .nearly_full(hold_o));
  assign out_valid = !o_empty;
endmodule
