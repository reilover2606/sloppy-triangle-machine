// The second, larger place where texture blocks are kept, shared by everything that reads
// textures or light. It sits between them and memory, and looks the same to them as memory
// does: they ask for a block, and later get its four beats, in the order of the asks.
//
// Like the small caches it looks ahead. A block is looked up as it is asked for, and
// one that's missing is asked from memory at once. The answers wait in line; a missing
// block takes its place in the store when its turn comes, by which time everybody
// before has read what was there.
//
// Every block has two places where it can be. The one used last stays.
module texture_store #(parameter LOG = 11) (          // blocks: 11 is 128 KB, at least 4
  input              clk, reset,
  input              ask,
  output             ask_ready,
  input      [31:0]  addr,               // a multiple of 64
  output reg         out_valid,          // never refused
  output reg [127:0] out_data,
  output reg         ev_miss,
  // memory, the same way
  output             m_ask,
  input              m_ask_ready,
  output     [31:0]  m_addr,
  input              m_rvalid,
  input      [127:0] m_rdata
);
  localparam S = LOG - 1;                // sets of two
  // One ask in 4 clocks: an answer takes that long too.
  reg  [1:0]   turn;
  reg          clearing;
  reg  [S-1:0] clear_at;
  wire         hold_l, hold_miss;
  assign       ask_ready = turn == 2'd0 && !clearing && !hold_l && !hold_miss;
  wire         enter = ask && ask_ready;
  // 1: the set. 2, 3: what is there. 4: is it one of those?
  reg  [25:0]  line;
  reg  [S-1:0] set;
  reg  [54:0]  tags [0:(1<<S)-1];        // {last used, two of {valid, block}}
  reg  [54:0]  tag_q, tag;
  reg          in0, in1, known, last;
  wire         way = in1 || (!in0 && !last);          // where it is, or where it goes
  wire [31:0]  upper = {6'd0, addr[31:6]} >> 16 << (S > 2 ? S - 2 : 0);   // so that sizes of a texture don't share places
  always @(posedge clk) begin
    turn <= reset ? 2'd0 : enter ? 2'd3 : turn != 2'd0 ? turn - 2'd1 : 2'd0;
    if (enter) begin line <= addr[31:6]; set <= addr[6 +: S] ^ upper[S-1:0]; end
    tag_q <= tags[set]; tag <= tag_q;
    in0 <= tag[26:0] == {1'b1, line}; in1 <= tag[53:27] == {1'b1, line}; last <= tag[54];
    known <= !reset && turn == 2'd1;     // in0 and in1 are right in the next clock
    if (clearing) tags[clear_at] <= 55'd0;
    else if (known) tags[set] <= {way, way ? {1'b1, line} : tag[53:27], way ? tag[26:0] : {1'b1, line}};
    if (reset) begin clearing <= 1'b1; clear_at <= 0; end
    else begin clear_at <= clear_at + 1'b1; if (&clear_at) clearing <= 1'b0; end
    ev_miss <= !reset && known && !in0 && !in1;
  end

  // what's missing
  wire         a_empty, r_empty, r_pop, l_empty, l_pop, l_miss, block_done;
  wire [127:0] r_data;
  wire [LOG-1:0] l_place;
  reg  [5:0]   owed;                     // blocks on their way
  assign       hold_miss = owed >= 6'd30;
  assign       m_ask = !a_empty;
  assign       m_addr[5:0] = 6'd0;
  sync_fifo #(.DW(26), .LOG(5)) asks (
    .clk(clk), .reset(reset), .push(known && !in0 && !in1), .pop(m_ask && m_ask_ready), .din(line),
    .head(m_addr[31:6]), .empty(a_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(128), .LOG(7)) answers (
    .clk(clk), .reset(reset), .push(m_rvalid), .pop(r_pop), .din(m_rdata),
    .head(r_data), .empty(r_empty), .quiet(), .nearly_full());
  sync_fifo #(.DW(1+LOG), .LOG(6), .ROOM(3)) lookups (
    .clk(clk), .reset(reset), .push(known), .pop(l_pop), .din({!in0 && !in1, way, set}),
    .head({l_miss, l_place}), .empty(l_empty), .quiet(), .nearly_full(hold_l));

  // the front of the line: four beats from the store, or from memory into the store
  reg  [1:0]   beat;
  wire         move = !l_empty && (!l_miss || !r_empty);
  assign       r_pop = move && l_miss;
  assign       block_done = move && beat == 2'd3;
  assign       l_pop = block_done;
`ifndef YOSYS                             // which doesn't know this for other chips
  (* ram_style = "ultra" *)              // AMD chips' largest memory blocks
`endif
  reg  [127:0] blocks [0:(4<<LOG)-1];
  reg          we, v1, v2, v3, new1, new2, new3;
  reg  [LOG+1:0] at;
  reg  [127:0] d, d2, d3, q2, q3;
  always @(posedge clk) begin
    owed <= reset ? 6'd0 : owed + {5'd0, known && !in0 && !in1} - {5'd0, block_done && l_miss};
    beat <= reset ? 2'd0 : beat + {1'b0, move};
    we <= move && l_miss; at <= {l_place, beat}; d <= r_data; v1 <= !reset && move; new1 <= l_miss;
    // the same address is never read and written at once: it's one or the other
    if (we) blocks[at] <= d;
    q2 <= blocks[at]; d2 <= d; v2 <= !reset && v1; new2 <= new1;
    q3 <= q2; d3 <= d2; v3 <= !reset && v2; new3 <= new2;
    out_valid <= !reset && v3; out_data <= new3 ? d3 : q3;
  end
endmodule
