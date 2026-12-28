// The second, larger place where texture blocks are kept, for everything that reads textures or light. Askers name a block, and get all of
// it at once some clocks later, in the order of the asks: up to one a clock.
//
// It looks ahead as cell_reader does. A block is looked up as it is asked for, and one that's missing is asked from memory at once. The answers wait
// in line; a missing block takes its place in the store when its turn comes, by which time everybody before has read what was there.
//
// Squeezed blocks are kept as they are, eight to a block of memory, and are unpacked on the way out. So the
// store holds eight times as many of them, and one read from memory brings eight.
//
// Every block has two places where it can be. The one used last stays.
module texture_store #(parameter LOG = 12) (          // blocks: 12 is 256 KB, at least 4
  input              clk, reset,
  input              ask,
  output             ask_ready,
  input      [31:0]  addr,               // a multiple of 64; for a squeezed block a multiple of 8, plus 1. See unsqueeze
  output             out_valid,          // never refused
  output     [511:0] out_data,
  output reg         ev_miss,
  // memory: 64 bytes at a time in four beats, answers in order and never refused
  output             m_ask,
  input              m_ask_ready,
  output     [31:0]  m_addr,
  input              m_rvalid,
  input      [127:0] m_rdata
);
  localparam S = LOG - 1;                // sets of two
  genvar       g;
  integer      i;
  // The asks wait here for a moment. One goes on every clock, unless another for the same set is only just before it: that one may still change what's there
  wire         w_empty, w_full, hold_l, hold_miss;
  wire [31:0]  w_addr;
  reg          clearing;
  reg  [S-1:0] clear_at;
  assign       ask_ready = !w_full;
  wire [31:0]  upper = {6'd0, w_addr[31:6]} >> 16 << (S > 2 ? S - 2 : 0);   // so that sizes of a texture don't share places
  wire [S-1:0] w_set = w_addr[6 +: S] ^ upper[S-1:0];
  reg  [4:1]   v;
  reg  [S-1:0] set [1:4];
  reg  [29:0]  who [1:4];                // {block, which of the eight, whether it's squeezed}
  reg          clash;
  always @* begin clash = 1'b0; for (i = 1; i <= 4; i = i + 1) if (v[i] && set[i] == w_set) clash = 1'b1; end
  wire         enter = !w_empty && !clash && !clearing && !hold_l && !hold_miss;
  sync_fifo #(.DW(32), .LOG(3), .ROOM(1), .STYLE("distributed")) wait_here (
    .clk(clk), .reset(reset), .push(ask && ask_ready), .pop(enter), .din(addr), .head(w_addr), .empty(w_empty), .quiet(), .nearly_full(w_full));
  // 1: the set. 2, 3: what is there. 4: is it one of those?
  reg  [54:0]  tags [0:(1<<S)-1];        // {last used, two of {valid, block}}
  reg  [54:0]  tag2, tag3, tag4;
  reg          in0, in1;
  wire [25:0]  line4 = who[4][29:4];
  wire         way = in1 || (!in0 && !tag4[54]);      // where it is, or where it goes
  wire         missing = v[4] && !in0 && !in1;
  always @(posedge clk) begin
    v <= reset ? 4'd0 : {v[3:1], enter};
    set[1] <= w_set; who[1] <= {w_addr[31:6], w_addr[5:3], w_addr[0]};
    for (i = 2; i <= 4; i = i + 1) begin set[i] <= set[i-1]; who[i] <= who[i-1]; end
    tag2 <= tags[set[1]]; tag3 <= tag2; tag4 <= tag3;
    in0 <= tag3[26:0] == {1'b1, who[3][29:4]}; in1 <= tag3[53:27] == {1'b1, who[3][29:4]};
    if (clearing || v[4]) tags[clearing ? clear_at : set[4]] <= clearing ? 55'd0 : {way, way ? {1'b1, line4} : tag4[53:27], way ? tag4[26:0] : {1'b1, line4}};
    if (reset) begin clearing <= 1'b1; clear_at <= 0; end
    else begin clear_at <= clear_at + 1'b1; if (&clear_at) clearing <= 1'b0; end
    ev_miss <= !reset && missing;
  end

  // ------------------------------------------------ what's missing
  wire         a_empty, r_empty, l_empty, l_pop, l_miss, l_squeezed;
  wire [2:0]   l_part;
  wire [511:0] r_data;
  wire [LOG-1:0] l_place;
  reg  [5:0]   owed;                     // blocks on their way
  assign       hold_miss = owed >= 6'd26;             // four more can be in there
  assign       m_ask = !a_empty;
  assign       m_addr[5:0] = 6'd0;
  sync_fifo #(.DW(26), .LOG(5)) asks (
    .clk(clk), .reset(reset), .push(missing), .pop(m_ask && m_ask_ready), .din(line4),
    .head(m_addr[31:6]), .empty(a_empty), .quiet(), .nearly_full());
  reg  [1:0]   beat;
  reg  [383:0] early;
  always @(posedge clk) begin
    beat <= reset ? 2'd0 : beat + {1'b0, m_rvalid};
    if (m_rvalid) early <= {m_rdata, early[383:128]};
  end
  wire         fill;
  sync_fifo #(.DW(512), .LOG(5), .STYLE("distributed")) answers (
    .clk(clk), .reset(reset), .push(m_rvalid && beat == 2'd3), .pop(fill), .din({m_rdata, early}),
    .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(5+LOG), .LOG(6), .ROOM(7)) lookups (
    .clk(clk), .reset(reset), .push(v[4]), .pop(l_pop), .din({who[4][3:0], !in0 && !in1, way, set[4]}),
    .head({l_part, l_squeezed, l_miss, l_place}), .empty(l_empty), .quiet(), .nearly_full(hold_l));

  // ------------------------------------------------ the front of the line. A block that was missing is first put there, and then read
  reg          filled;
  assign       fill = !l_empty && l_miss && !filled && !r_empty;
  assign       l_pop = !l_empty && (!l_miss || filled);
`ifndef YOSYS                             // which doesn't know this for other chips
  (* ram_style = "ultra" *)              // AMD chips' largest memory blocks
`else
  (* ram_style = "block" *)              // left to itself it takes lookup tables, and then stops
`endif
  reg  [511:0] blocks [0:(1<<LOG)-1];
  reg  [511:0] q1, q2;
  reg  [3:0]   how1, how2;
  reg  [8:1]   out;
  always @(posedge clk) begin
    owed <= reset ? 6'd0 : owed + {5'd0, missing} - {5'd0, fill};
    filled <= !reset && fill;
    if (fill) blocks[l_place] <= r_data; else q1 <= blocks[l_place];
    q2 <= q1; how1 <= {l_part, l_squeezed}; how2 <= how1;
    out <= reset ? 8'd0 : {out[7:1], l_pop};
  end
  generate for (g = 0; g < 4; g = g + 1) begin : g_row
    unsqueeze unpack (.clk(clk), .squeezed(how2[0]), .upper(how2[1]), .row(g[1:0]), .data(how2[0] ? q2[{how2[3:2], 7'd0} +: 128] : q2[g*128 +: 128]), .texels(out_data[g*128 +: 128]));
  end endgenerate
  assign out_valid = out[8];
endmodule
