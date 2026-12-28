// Brings pixels what their recipes ask for, four numbers in each clock, and then starts their threads: see kitchen. The corners' numbers are blended here,
// each corner's by how much of it there is at the pixel. Every other cook has the same entrance.
module cook_entrance #(parameter CL = 3, parameter PW = 160) (
  input              clk, reset,
  // a material's numbers, for all cooks: goes first
  input              load_put,
  input      [7:0]   load_at,
  input      [71:0]  load,
  // a block's thread, in {cook, thread}. block_left is what it still needs, block_ends says that this is the last. It goes before pixels
  input              block_goes, block_ends,
  input      [CL+4:0] block_at,
  input      [7:0]   block_left,
  input      [PW-1:0] block,
  input      [566:0] block_corners,
  input      [35:0]  block_recipe,
  // pixels, two clocks after pick: {cook, thread, it has a block, that one's thread, number, the pixel}
  input              pick, picked,
  output             room,
  input      [CL+PW+19:0] in,
  output     [5:0]   triangle,       // whose corners and recipe are wanted
  output     [3:0]   material,
  input      [566:0] corners,
  input      [35:0]  recipe,
  // what goes to the cooks. It starts a clock after its last numbers were put
  output             put,
  output     [CL+8:0] put_at,        // {cook, {0, thread, which} or {1, material, which}}
  output reg [71:0]  value,
  output reg         start,
  output reg [CL-1:0] start_cook,
  output     [41:0]  start_with,     // {thread, parent, it's a block, it has one, material, where, number, wide, own sun, the sun's share}
  // and to the textures
  output             pixel_we,
  output     [CL+4:0] pixel_at,
  output     [40:0]  pixel           // {glows, halvings that fit, the texture's, v, u}
);
  genvar g, m;
  // ------------------------------------------------------------------ whose turn
  reg  [2:0]   on_way;                       // picked ones that aren't through yet
  wire         l_empty, l_pop;
  wire [CL+4:0] l_at;
  wire [14:0]  l_first;
  wire [PW-1:0] l;
  sync_fifo #(.DW(PW+CL+20), .LOG(2)) brought (
    .clk(clk), .reset(reset), .push(picked), .pop(l_pop), .din(in), .head({l_at, l_first, l}), .empty(l_empty), .quiet(), .nearly_full());
  assign       room = on_way < 3'd4;
  assign       triangle = l[PW-1 -: 6];
  assign       material = l[PW-7 -: 4];
  reg          q_valid, q_child;
  reg  [4:0]   q_parent;
  reg  [8:0]   q_number;
  reg  [CL+4:0] q_at;
  reg  [PW-1:0] q;
  reg  [566:0] q_corners;
  reg  [35:0]  q_recipe;
  reg  [7:0]   self_left;                    // what it still needs
  wire         self_goes = q_valid && !load_put && !block_goes;
  wire [7:0]   self_others = self_left & (self_left - 8'd1);     // without the one that goes now
  wire         leave = self_goes && self_others == 8'd0;
  wire         q_ready = !q_valid || leave;
  assign       l_pop = !l_empty && q_ready;
  always @(posedge clk) begin
    if (l_pop) begin q <= l; q_at <= l_at; {q_child, q_parent, q_number} <= l_first; q_corners <= corners; q_recipe <= recipe; end
    self_left <= l_pop ? recipe[34:27] : self_goes ? self_others : self_left;
    on_way <= reset ? 3'd0 : on_way + {2'd0, pick} - {2'd0, l_pop};
    if (reset) q_valid <= 1'b0; else if (q_ready) q_valid <= !l_empty;
  end

  wire [PW-1:0] n = block_goes ? block : q;
  wire [566:0] n_corners = block_goes ? block_corners : q_corners;
  wire [35:0]  n_recipe = block_goes ? block_recipe : q_recipe;
  wire [7:0]   left = block_goes ? block_left : self_left;
  wire         ends = block_goes ? block_ends : leave;
  wire [CL+4:0] now_at = block_goes ? block_at : q_at;
  wire [16:0]  n_a = n[16:0], n_b = n[33:17], n_pa = n[50:34], n_pb = n[67:51];
  wire [31:0]  n_uv = n[99:68];
  wire [15:0]  n_z = n[115:100];
  wire [9:0]   n_y = n[125:116], n_x = n[135:126];
  wire [3:0]   n_level = block_goes ? n[139:136] : n[143:140], n_smaller = n[147:144], n_material = n[153:150];
  assign       pixel_we = ends;
  assign       pixel_at = now_at;
  assign       pixel = {n[149], n_level, n_smaller, n_uv};

  // --------------------------------------------------------------------- blended
  // 1: which four numbers. 2: the corners less the last one. 3, 4: times their part. 5: together. 6: as cooks have them. 7: on its way
  wire [2:0]   which = left[0] ? 3'd0 : left[1] ? 3'd1 : left[2] ? 3'd2 : left[4] ? 3'd4 : left[5] ? 3'd5 : left[6] ? 3'd6 : 3'd7;
  reg          colors1, given1;
  reg  [16:0]  pa1, pb1, pa2, pb2;
  reg  [71:0]  given;                        // no blending needed
  wire [71:0]  given6;
  wire         colors5, is_given6;
  function [17:0] whole(input [15:0] c, input [3:0] s);       // texels to whole images
    reg [23:0] t;
    begin t = {8'd0, c} << s; whole = t[23:19] != 5'd0 ? 18'h1ffff : {1'b0, t[18:2]}; end
  endfunction
  reg  [CL+8:0] to;
  wire [35:0]  s_now = {now_at[4:0], q_parent, block_goes, !block_goes && q_child, n_material, block_goes ? n_recipe[8:0] : n_recipe[17:9], q_number, n[148], n_recipe[35]};
  wire [35:0]  s7;
  wire [1:0]   on7;                          // {it starts a thread, it puts something}
  reg  [1:0]   on1;
  delay #(.DW(CL+9), .N(6)) hold_to (.clk(clk), .d(to), .q(put_at));
  delay #(.DW(36), .N(7)) hold_start (.clk(clk), .d(s_now), .q(s7));
  delay #(.DW(72), .N(5)) hold_given (.clk(clk), .d(given), .q(given6));
  delay #(.DW(1), .N(5)) hold_kind (.clk(clk), .d(given1), .q(is_given6));
  delay #(.DW(1), .N(4)) hold_colors (.clk(clk), .d(colors1), .q(colors5));
  reg  [11:0]  ons;                          // not a delay: reset has to stop what's on its way
  assign       on7 = ons[11:10];
  always @(posedge clk) ons <= reset ? 12'd0 : {ons[9:0], on1};
  assign       put = on7[0];
  always @(posedge clk) begin
    on1 <= reset ? 2'd0 : {ends, load_put || ((block_goes || self_goes) && left != 8'd0)};
    to <= {now_at[CL+4:5], load_put ? {1'b1, load_at} : {1'b0, now_at[4:0], which}};
    colors1 <= which == 3'd0; given1 <= load_put || which == 3'd1 || which == 3'd2;
    given <= load_put ? load : which == 3'd1 ? {36'd0, whole(n_uv[31:16], n_smaller), whole(n_uv[15:0], n_smaller)}
                             : {18'd4096, 6'd0, n_z[15:4], 2'd0, n_y, 6'd32, 2'd0, n_x, 6'd32};
    pa1 <= which[2] ? n_pa : n_a; pb1 <= which[2] ? n_pb : n_b; pa2 <= pa1; pb2 <= pb1;
  end
  generate for (g = 0; g < 4; g = g + 1) begin : g_blend
    wire [9:0]  c [0:2];
    for (m = 0; m < 3; m = m + 1) begin : g_corner
      wire [7:0] shade = g == 3 ? {3'd0, n_corners[480+29*m+24 +: 5]} : n_corners[480+29*m+8*(g%3) +: 8];
      wire [9:0] of0 = n_corners[160*m+10*g +: 10], of1 = n_corners[160*m+40+10*g +: 10], of2 = n_corners[160*m+80+10*g +: 10], of3 = n_corners[160*m+120+10*g +: 10];
      assign c[m] = !which[2] ? {2'd0, shade} : which[1] ? (which[0] ? of3 : of2) : (which[0] ? of1 : of0);
    end
    reg  signed [9:0]  a1, b1, c1, c2, c3, c4;
    reg  signed [10:0] da2, db2;
    reg  signed [28:0] ta3, ta4, tb3, tb4;
    reg  signed [27:0] sum5;
    wire signed [36:0] by513 = {sum5, 9'd0} + {{9{sum5[27]}}, sum5};
    reg         [17:0] r6;
    always @(posedge clk) begin
      a1 <= c[0]; b1 <= c[1]; c1 <= c[2]; c2 <= c1; c3 <= c2; c4 <= c3;
      da2 <= {a1[9], a1} - {c1[9], c1}; db2 <= {b1[9], b1} - {c1[9], c1};
      ta3 <= da2 * $signed({1'b0, pa2}); tb3 <= db2 * $signed({1'b0, pb2}); ta4 <= ta3; tb4 <= tb3;
      sum5 <= $signed({{2{c4[9]}}, c4, 16'd0}) + ta4[27:0] + tb4[27:0];
      r6 <= !colors5 ? {{3{by513[36]}}, by513[36:22]} : g == 3 ? {1'b0, sum5[25:9]} : {1'b0, sum5[27:11]};
      value[18*g +: 18] <= is_given6 ? given6[18*g +: 18] : r6;
    end
  end endgenerate

  // the sun's share by itself, for recipes that have nothing to say about it
  reg  [16:0]  sa1, sb1, sa2, sb2;
  reg  signed [5:0] s_a1, s_b1, s_c1, sda2, sdb2;
  reg  [4:0]   s_c2, s_c3, s_c4;
  reg  signed [23:0] sta3, sta4, stb3, stb4, ssum5;
  wire [5:0]   sun8;
  reg  [35:0]  s8;
  always @(posedge clk) begin
    s_a1 <= {1'b0, n_corners[480+24 +: 5]}; s_b1 <= {1'b0, n_corners[480+29+24 +: 5]}; s_c1 <= {1'b0, n_corners[480+58+24 +: 5]};
    sa1 <= n_a; sb1 <= n_b; sa2 <= sa1; sb2 <= sb1; s_c2 <= s_c1[4:0]; s_c3 <= s_c2; s_c4 <= s_c3;
    sda2 <= s_a1 - s_c1; sdb2 <= s_b1 - s_c1;
    sta3 <= sda2 * $signed({1'b0, sa2}); stb3 <= sdb2 * $signed({1'b0, sb2}); sta4 <= sta3; stb4 <= stb3;
    ssum5 <= $signed({3'd0, s_c4, 16'd0}) + sta4 + stb4;
    start <= !reset && on7[1]; s8 <= s7; start_cook <= put_at[CL+8:9];
  end
  delay #(.DW(6), .N(3)) hold_sun (.clk(clk), .d(ssum5[20:15]), .q(sun8));
  assign       start_with = {s8, sun8};
endmodule
