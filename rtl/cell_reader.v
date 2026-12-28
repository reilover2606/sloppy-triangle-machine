// Reads the texel that a square's first pixel is on, and with it the ones next to it on one side, above or below, and between: four, and all at once,
// also when they are in different blocks. Squares go in and come out in the same order; those without a texture just go along.
//
// It keeps blocks of 4x4 texels, and shares them out twice:
//   the blocks themselves are in four groups, by the lowest bits of their column and row, so four that touch are never in the same group
//   the texels are in four memories, by the lowest bits of theirs, so four that touch are never in the same memory
//
// It looks ahead. A square's blocks are looked up as it arrives, and missing ones are asked for at once. The square then waits in a queue. A missing
// block only takes its place when the square that asked for it gets to the front, and by then every earlier square has read what it needed.
//
// How textures are stored: see chip/sloppy.h. The memory that this asks is texture_store.
module cell_reader #(
  parameter W = 1,                   // bits that just go along
  parameter SETS = 7                 // blocks in each group: 7 is 128, and 32 KB in all
) (
  input              clk, reset,
  input              in_valid,
  output             in_ready,
  input              in_skip,        // no texture
  input      [25:0]  in_start,       // the texture, in blocks
  input              in_squeezed,    // its blocks are 8 bytes, see unsqueeze
  input      [3:0]   in_size,        // which size of it, 0 to 8 halvings from 1024x1024
  input      [9:0]   in_x, in_y,
  input      [1:0]   in_beside, in_below,      // {it's on the other side, there is one}
  input      [W-1:0] in_with,
  input              hold,           // up to 1 more comes after this
  output             take,           // a square leaves,
  output     [W-1:0] take_with,
  output reg [127:0] texels,         // and two clocks later these are its texels: {both, below, beside, its own}
  output             quiet,
  output reg         ev_miss,
  // 64 bytes at a time, answers in order, and never refused
  output             ask_valid,
  input              ask_ready,
  output     [31:0]  ask_addr,
  input              rvalid,
  input      [127:0] rdata
);
  integer i;
  genvar  g;
  // ------------------------------------------------ one square a clock
  reg         clearing;
  reg  [SETS-1:0] clear_at;
  wire        hold_l, hold_m;
  assign      in_ready = !clearing && !hold_l && !hold_m;
  reg  [5:1]  v;
  // 1: both columns, both rows
  reg         skip1, skip2;
  reg  [9:0]  x1 [0:1];
  reg  [9:0]  y1 [0:1];
  reg  [30:0] tex1, tex2, tex3, tex4, tex5;      // {squeezed, start, size}
  wire [9:0]  side = 10'h3ff >> in_size;
  // 2: for blocks with an even column and those with an odd one, which it is and whether there is one. The same for rows
  reg  [6:0]  bx2 [0:1];
  reg  [6:0]  by2 [0:1];
  reg  [1:0]  some_x2, some_y2;
  reg  [11:0] in2;                               // the lowest three bits of {y other, y, x other, x}
  // 3: the places of the four blocks, and what has to be there. 4: what is there. 5: is it the same?
  reg  [3:0]  use3, use4, miss5;
  reg  [4*SETS-1:0] place3, place4, place5;
  reg  [55:0] near3, near4;                      // which block of that size, without the two lowest bits
  reg  [45:0] tag4 [0:3];
  reg  [27:0] ends3, ends4, ends5;               // {by2, bx2}
  wire [SETS-1:0] mix = tex2[4 +: SETS] ^ {tex2[2:0], tex2[3], {(SETS-4){1'b0}}};
  wire [11:0] in5;
  wire [W-1:0] with5;
  delay #(.DW(12), .N(3)) hold_in (.clk(clk), .d(in2), .q(in5));
  delay #(.DW(W), .N(5)) hold_with (.clk(clk), .d(in_with), .q(with5));
  function [13:0] weave(input [6:0] x, input [6:0] y);
    integer b;
    for (b = 0; b < 7; b = b + 1) begin weave[2*b] = x[b]; weave[2*b+1] = y[b]; end
  endfunction
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_tags
      reg  [45:0] tags [0:(1<<SETS)-1];          // {there is one, texture, block}
      wire [13:0] near = weave(bx2[g%2], by2[g/2]);
      wire [SETS-1:0] at = place3[g*SETS +: SETS];
      wire        we = clearing || (v[3] && use3[g]);
      always @(posedge clk) begin
        use3[g] <= !skip2 && some_x2[g%2] && some_y2[g/2];
        near3[g*14 +: 14] <= near; place3[g*SETS +: SETS] <= near[SETS-1:0] ^ mix;
        tag4[g] <= tags[at];
        if (we) tags[clearing ? clear_at : at] <= clearing ? 46'd0 : {1'b1, tex3, near3[g*14 +: 14]};
        miss5[g] <= use4[g] && tag4[g] != {1'b1, tex4, near4[g*14 +: 14]};
      end
    end
  endgenerate
  always @(posedge clk) begin
    v <= reset ? 5'd0 : {v[4:1], in_valid && in_ready};
    skip1 <= in_skip; skip2 <= skip1;
    tex1 <= {in_squeezed, in_start, in_size}; tex2 <= tex1; tex3 <= tex2; tex4 <= tex3; tex5 <= tex4;
    x1[0] <= in_x; x1[1] <= (in_x + {{9{in_beside[1]}}, in_beside[0]}) & side;
    y1[0] <= in_y; y1[1] <= (in_y + {{9{in_below[1]}}, in_below[0]}) & side;
    for (i = 0; i < 2; i = i + 1) begin
      bx2[i] <= x1[0][2] == i[0] ? x1[0][9:3] : x1[1][9:3]; some_x2[i] <= x1[0][2] == i[0] || x1[1][2] == i[0];
      by2[i] <= y1[0][2] == i[0] ? y1[0][9:3] : y1[1][9:3]; some_y2[i] <= y1[0][2] == i[0] || y1[1][2] == i[0];
    end
    in2 <= {y1[1][2:0], y1[0][2:0], x1[1][2:0], x1[0][2:0]};
    use4 <= use3; place4 <= place3; place5 <= place4; near4 <= near3;
    ends3 <= {by2[1], by2[0], bx2[1], bx2[0]}; ends4 <= ends3; ends5 <= ends4;
    clear_at <= reset ? 0 : clear_at + 1'b1;
    if (reset) clearing <= 1'b1; else if (&clear_at) clearing <= 1'b0;
  end

  // ------------------------------------------------ what's missing is asked for, one block a clock
  wire        m_empty, a_full, a_empty, r_empty, r_pop, filled;
  wire [3:0]  m_miss;
  wire [30:0] m_tex;
  wire [27:0] m_ends;
  reg  [3:0]  asked;                             // of the one in front
  reg  [5:0]  owed;                              // blocks asked for and not here yet
  wire [3:0]  m_left = m_miss & ~asked, m_more = m_left & (m_left - 4'd1);
  wire [1:0]  m_which = m_left[0] ? 2'd0 : m_left[1] ? 2'd1 : m_left[2] ? 2'd2 : 2'd3;
  wire        m_go = !m_empty && !a_full && owed < 6'd32;
  sync_fifo #(.DW(4+31+28), .LOG(4), .ROOM(7)) missing (
    .clk(clk), .reset(reset), .push(v[5] && miss5 != 4'd0), .pop(m_go && m_more == 4'd0), .din({miss5, tex5, ends5}),
    .head({m_miss, m_tex, m_ends}), .empty(m_empty), .quiet(), .nearly_full(hold_m));
  reg         a1, a2;
  reg  [16:0] first1, block1, block2;            // where this size starts, and which block of it
  reg  [30:0] m_tex1;
  reg  [25:0] start2;
  reg         squeezed2;
  wire [25:0] block3 = start2 + (squeezed2 ? {12'd0, block2[16:3]} : {9'd0, block2});
  always @(posedge clk) begin
    asked <= reset || (m_go && m_more == 4'd0) ? 4'd0 : m_go ? asked | (m_left & ~m_more) : asked;
    owed <= reset ? 6'd0 : owed + {5'd0, m_go} - {5'd0, filled};
    a1 <= !reset && m_go; a2 <= !reset && a1; ev_miss <= !reset && m_go;
    block1 <= {1'b0, weave(m_which[0] ? m_ends[13:7] : m_ends[6:0], m_which[1] ? m_ends[27:21] : m_ends[20:14]), m_which}; m_tex1 <= m_tex;
    case (m_tex[3:0])
      4'd0: first1 <= 17'd0;     4'd1: first1 <= 17'd65536; 4'd2: first1 <= 17'd81920;
      4'd3: first1 <= 17'd86016; 4'd4: first1 <= 17'd87040; 4'd5: first1 <= 17'd87296;
      4'd6: first1 <= 17'd87360; 4'd7: first1 <= 17'd87376; default: first1 <= 17'd87380;
    endcase
    block2 <= first1 + block1; {squeezed2, start2} <= m_tex1[30:4];
  end
  sync_fifo #(.DW(32), .LOG(4), .ROOM(4)) asks (
    .clk(clk), .reset(reset), .push(a2), .pop(ask_valid && ask_ready), .din({block3, squeezed2 ? block2[2:0] : 3'd0, 2'd0, squeezed2}),
    .head(ask_addr), .empty(a_empty), .quiet(), .nearly_full(a_full));
  assign ask_valid = !a_empty;
  wire [127:0] r_data;
  sync_fifo #(.DW(128), .LOG(7)) answers (
    .clk(clk), .reset(reset), .push(rvalid), .pop(r_pop), .din(rdata), .head(r_data), .empty(r_empty), .quiet(), .nearly_full());

  // ------------------------------------------------ the front of the queue
  wire        l_empty, l_quiet;
  wire [3:0]  l_miss;
  wire [4*SETS-1:0] l_place;
  wire [11:0] l_in;
  sync_fifo #(.DW(W+4+4*SETS+12), .LOG(6), .ROOM(8)) lookups (
    .clk(clk), .reset(reset), .push(v[5]), .pop(take), .din({with5, miss5, place5, in5}),
    .head({take_with, l_miss, l_place, l_in}), .empty(l_empty), .quiet(l_quiet), .nearly_full(hold_l));
  reg  [3:0]  got;                               // of the missing ones
  reg  [1:0]  beat;
  wire [3:0]  l_left = l_miss & ~got;
  wire [1:0]  l_which = l_left[0] ? 2'd0 : l_left[1] ? 2'd1 : l_left[2] ? 2'd2 : 2'd3;
  reg         we;
  reg  [SETS+3:0] waddr;                         // {group, place, row}
  reg  [127:0] wdata;
  assign      r_pop = !l_empty && l_left != 4'd0 && !r_empty;
  assign      filled = r_pop && beat == 2'd3;
  assign      take = !l_empty && l_left == 4'd0 && !we && !hold;
  assign      quiet = v == 5'd0 && l_quiet;
  always @(posedge clk) begin
    beat <= reset ? 2'd0 : beat + {1'b0, r_pop};
    got <= reset || take ? 4'd0 : filled ? got | (l_left & (~l_left + 4'd1)) : got;
    we <= !reset && r_pop; waddr <= {l_which, l_place[l_which*SETS +: SETS], beat}; wdata <= r_data;
  end
  // the four memories: by the texel's {row, column}, lowest bits. Each word has two texels
  wire [255:0] word1;
  reg  [11:0] in1;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_texels
`ifndef YOSYS                             // which doesn't know this for other chips
      (* ram_style = "ultra" *)              // AMD chips' largest memory blocks: the small ones run out first
`endif
      reg  [63:0] mem [0:(8<<SETS)-1];
      reg  [63:0] q;
      wire [2:0]  col = l_in[0] == (g % 2 == 1) ? l_in[2:0] : l_in[5:3], row = l_in[6] == (g / 2 == 1) ? l_in[8:6] : l_in[11:9];
      wire [1:0]  group = {row[2], col[2]};
      always @(posedge clk) begin
        if (we && waddr[0] == (g / 2 == 1)) mem[waddr[SETS+3:1]] <= {wdata[64+(g%2)*32 +: 32], wdata[(g%2)*32 +: 32]};
        q <= mem[{group, l_place[group*SETS +: SETS], row[1]}];
      end
      assign word1[g*64 +: 64] = q;
    end
  endgenerate
  always @(posedge clk) begin
    in1 <= l_in;
    for (i = 0; i < 4; i = i + 1)
      texels[i*32 +: 32] <= word1[{i[1] ? in1[9] : in1[6], i[0] ? in1[3] : in1[0], i[0] ? in1[4] : in1[1], 5'd0} +: 32];
  end
endmodule
