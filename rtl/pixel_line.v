// One of two pixel lines. Blocks of 8x8 pixels come in, and it does a square of 2x2 pixels every clock:
//
//   hidden altogether? -> squares -> where is its first pixel in the triangle -> depth, color -> the others' depths -> a queue -> square_writer
//
// The first pixel speaks for the square: it's the only one that needs to know exactly where it is in the triangle, and so the only one that takes
// multipliers. The others take its color, and their depths are a step to the side or down from its own.
module pixel_line #(parameter EW = 36, parameter DW = 21, parameter SL = 5, parameter LW = 10, parameter L = 49, parameter BITS = 12) (
  input               clk, reset,
  input               single,          // each pixel by itself
  // blocks. Of the ones in a row, and in a column, this line has every second one
  input               tile_valid,
  output              tile_ready,
  input      [63:0]   tile_mask,
  input      [2:0]    tile_x, tile_y,
  input      [3*EW-1:0] tile_e,        // of the first pixel
  input      [SL-1:0] tile_slot,
  output reg [1:0]    gone,            // done with a block: hidden, or all its squares are on their way
  output reg [2*SL-1:0] gone_slot,
  // the numbers of the triangle in each slot
  input               tri_we,
  input      [SL-1:0] tri_slot,
  input      [3*DW-1:0] dex, dey,
  input      [EW-1:0] area,
  input      [40:0]   recip,
  input      [41:0]   slopes,          // of its depth, {down, right}, in 1/16
  input      [31:0]   ends,            // {nearest, farthest} corner
  input      [47:0]   z,
  input      [71:0]   rgb,
  input      [LW-1:0] look,            // {it only adds light, it's a shadow, how much it hides, or 0 for solid}
  // the pictures
  input               fresh,           // the next one starts
  input               front,
  input               out_wipe,
  input      [8:0]    out_waddr, out_raddr,
  output     [63:0]   out_depths,
  output     [95:0]   out_rgb,
  output     [8*L-1:0] out_layers,
  output              idle,
  output              ev_visit, ev_merge, ev_wait,
  output reg          ev_skip
);
  integer i;
  genvar  k;
  // ------------------------------------------------ is all of the block hidden?
  wire            b_empty, b_full, b_quiet, p_ready;
  wire [63:0]     b_mask;
  wire [2:0]      b_x, b_y;
  wire [3*EW-1:0] b_e;
  wire [SL-1:0]   b_slot;
  reg             g_valid;
  reg  [63:0]     g_mask;
  reg  [2:0]      g_x, g_y;
  reg  [3*EW-1:0] g_e;
  reg  [SL-1:0]   g_slot;
  reg  [BITS-1:0] g_far;
  reg  [15:0]     g_high;
  wire [BITS-1:0] far;
  wire            g_hidden = g_high <= {g_far, {(16-BITS){1'b0}}};
  wire            g_next = !g_valid || g_hidden || p_ready;
  assign          tile_ready = !b_full;
  sync_fifo #(.DW(SL+64+6+3*EW), .LOG(3), .ROOM(1)) blocks (
    .clk(clk), .reset(reset), .push(tile_valid && tile_ready), .pop(!b_empty && g_next), .din({tile_slot, tile_mask, tile_x, tile_y, tile_e}),
    .head({b_slot, b_mask, b_x, b_y, b_e}), .empty(b_empty), .quiet(b_quiet), .nearly_full(b_full));
  wire            far_we;
  wire [8:0]      far_addr;
  wire [BITS-1:0] far_d;
  far_blocks #(.BITS(BITS)) judge (.clk(clk), .reset(reset), .fresh(fresh), .we(far_we), .waddr(far_addr), .far(far_d), .raddr({b_y, b_x[2:1]}), .rdata(far));
  // the block's own numbers are read along with it
  reg  [15:0]     high_of [0:(1<<SL)-1];
  always @(posedge clk) begin
    if (tri_we) high_of[tri_slot] <= ends[31:16];
    if (g_next) begin
      g_mask <= b_mask; g_x <= b_x; g_y <= b_y; g_e <= b_e; g_slot <= b_slot; g_far <= far; g_high <= high_of[b_slot];
    end
    if (reset) g_valid <= 1'b0; else if (g_next) g_valid <= !b_empty;
    ev_skip <= g_valid && g_hidden;
  end

  // ------------------------------------------------ 0: a square
  localparam LAST = 19;
  reg  [LAST:1]   v;
  wire            hold, p_valid, p_last, p_idle;
  wire [3:0]      p_square, p_mask;
  wire [1:0]      p_first;
  wire [2:0]      p_x, p_y;
  wire [3*EW-1:0] p_e;
  wire [SL-1:0]   p_slot;
  square_picker #(.W(SL+6+3*EW)) picker (
    .clk(clk), .reset(reset), .single(single), .in_valid(g_valid && !g_hidden), .in_ready(p_ready), .in_mask(g_mask), .in_with({g_slot, g_x, g_y, g_e}), .hold(hold),
    .out_valid(p_valid), .out_square(p_square), .out_mask(p_mask), .out_first(p_first), .out_last(p_last), .out_with({p_slot, p_x, p_y, p_e}), .idle(p_idle));
  assign ev_visit = p_valid;
  wire [2:0]      p_col = {p_square[1:0], p_first[0]}, p_row = {p_square[3:2], p_first[1]};

  // Which triangle the square in each stage belongs to, and that triangle's numbers. The number after a name is the stage that uses it.
  // The slot is known a clock too late for the first stage, so p_e waits for it
  reg  [SL-1:0]   who [1:LAST];
  reg  [3*EW-1:0] e1;
  reg  [2:0]      col1, row1;
  always @(posedge clk) begin
    v <= reset ? {LAST{1'b0}} : {v[LAST-1:1], p_valid};
    who[1] <= p_slot;
    for (i = 2; i <= LAST; i = i + 1) who[i] <= who[i-1];
    e1 <= p_e; col1 <= p_col; row1 <= p_row;
  end
  wire [6*DW-1:0] step1;
  wire [EW-1:0]   area4;
  wire [40:0]     recip5;
  wire [119:0]    blend14;
  wire [73:0]     beside17;
  wire [LW-1:0]   look17;
  tri_field #(.SL(SL), .DW(6*DW)) f_step  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({dey, dex}),     .raddr(p_slot),  .now(), .q(step1));
  tri_field #(.SL(SL), .DW(EW))   f_area  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(area),           .raddr(who[3]),  .now(), .q(area4));
  tri_field #(.SL(SL), .DW(41))   f_recip (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(recip),          .raddr(who[4]),  .now(), .q(recip5));
  tri_field #(.SL(SL), .DW(120))  f_blend (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({rgb, z}),       .raddr(who[13]), .now(), .q(blend14));
  tri_field #(.SL(SL), .DW(74))   f_side  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d({ends, slopes}), .raddr(who[16]), .now(), .q(beside17));
  tri_field #(.SL(SL), .DW(LW))   f_look  (.clk(clk), .we(tri_we), .waddr(tri_slot), .d(look),           .raddr(who[16]), .now(), .q(look17));

  // 2 to 4: edge values, by adding up the wanted powers of two
  wire [3*EW-1:0] edge4;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_edge
      wire signed [EW-1:0] dx = {{(EW-DW){step1[k*DW+DW-1]}}, step1[k*DW +: DW]};
      wire signed [EW-1:0] dy = {{(EW-DW){step1[3*DW+k*DW+DW-1]}}, step1[3*DW+k*DW +: DW]};
      reg signed [EW-1:0] a2, b2, c2, d2, ab3, cd3, e;
      always @(posedge clk) begin
        a2 <= e1[k*EW +: EW] + (col1[0] ? dx : {EW{1'b0}});
        b2 <= (col1[1] ? dx <<< 1 : {EW{1'b0}}) + (col1[2] ? dx <<< 2 : {EW{1'b0}});
        c2 <= (row1[0] ? dy : {EW{1'b0}}) + (row1[1] ? dy <<< 1 : {EW{1'b0}});
        d2 <= row1[2] ? dy <<< 2 : {EW{1'b0}};
        ab3 <= a2 + b2; cd3 <= c2 + d2;
        e   <= ab3 + cd3;
      end
      assign edge4[k*EW +: EW] = e;
    end
  endgenerate

  // 5 to 10: two of the corners' shares. 11 to 13: the third, so they add up to 1
  wire [16:0] wa10, wb10;
  edge_share #(.EW(EW)) share_a (.clk(clk), .e(edge4[1*EW +: EW]), .whole(area4), .recip(recip5), .share(wa10));
  edge_share #(.EW(EW)) share_b (.clk(clk), .e(edge4[2*EW +: EW]), .whole(area4), .recip(recip5), .share(wb10));
  reg [16:0] wa11, wb11, left11, wa12, wb12, left12, wa13, wb13, wc13;
  always @(posedge clk) begin
    wa11 <= wa10; wb11 <= wb10; left11 <= 17'd65536 - wa10;
    wa12 <= wa11; wb12 <= wb11 > left11 ? left11 : wb11; left12 <= left11;
    wa13 <= wa12; wb13 <= wb12; wc13 <= left12 - wb12;
  end

  // 14 to 17: depth and color
  wire [15:0] z17, unused_z;
  wire [23:0] rgb17;
  mix3 #(.N(16)) mix_z (.clk(clk), .a(blend14[15:0]), .b(blend14[31:16]), .c(blend14[47:32]), .wa(wa13), .wb(wb13), .wc(wc13), .value({z17, unused_z}));
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_mix
      wire [15:0] fraction;
      mix3 #(.N(8)) mix_c (.clk(clk), .a(blend14[48+k*8 +: 8]), .b(blend14[72+k*8 +: 8]), .c(blend14[96+k*8 +: 8]),
        .wa(wa13), .wb(wb13), .wc(wc13), .value({rgb17[k*8 +: 8], fraction}));
    end
  endgenerate

  // 18 to 20: the others' depths, held between those of the corners. And of see-through things, what the color adds
  wire        last17;
  wire [14:0] about17, about20;             // {last, first, mask, place}
  delay #(.DW(16), .N(17)) go_along (.clk(clk), .d({p_last, p_first, p_mask, p_y, p_x[2:1], p_square}), .q({last17, about17}));
  delay #(.DW(15), .N(3)) go_on (.clk(clk), .d(about17), .q(about20));
  wire signed [24:0] right = {{4{beside17[20]}}, beside17[20:0]}, down = {{4{beside17[41]}}, beside17[41:21]};
  reg  signed [24:0] corner18, right18, down18, z19 [0:3];
  reg  [31:0] ends18, ends19;
  reg  [63:0] z20;
  reg  [16:0] c18 [0:2];
  reg  [16:0] round18 [0:2];
  always @* for (i = 0; i < 3; i = i + 1) round18[i] = c18[i] + 17'd128;
  reg  [23:0] c19, c20;
  reg         see18, see19, see20, shadow18, shadow19, shadow20;
  reg  [7:0]  hides18, hides19, hides20;
  reg         v20;
  wire [8:0]  part = look17[7:0] == 8'd0 ? 9'd256 : {1'b0, look17[7:0]} + {8'd0, look17[7]};
  always @(posedge clk) begin
    corner18 <= $signed({5'd0, z17, 4'd8}) - (about17[13] ? right : 25'sd0) - (about17[14] ? down : 25'sd0);
    right18 <= right; down18 <= down; ends18 <= beside17[73:42]; ends19 <= ends18;
    z19[0] <= corner18; z19[1] <= corner18 + right18; z19[2] <= corner18 + down18; z19[3] <= corner18 + right18 + down18;
    for (i = 0; i < 4; i = i + 1)
      z20[16*i +: 16] <= z19[i][24] || z19[i][23:4] < {4'd0, ends19[15:0]} ? ends19[15:0] : z19[i][23:4] > {4'd0, ends19[31:16]} ? ends19[31:16] : z19[i][19:4];
    for (i = 0; i < 3; i = i + 1) begin
      c18[i] <= {9'd0, rgb17[8*i +: 8]} * {8'd0, part};
      c19[8*i +: 8] <= round18[i][15:8];
    end
    c20 <= c19;
    see18 <= look17[7:0] != 8'd0; see19 <= see18; see20 <= see19;
    shadow18 <= look17[8]; shadow19 <= shadow18; shadow20 <= shadow19;
    hides18 <= look17[9] ? 8'd0 : look17[7:0]; hides19 <= hides18; hides20 <= hides19;
    v20 <= !reset && v[19] && !(see19 && hides19 == 8'd0 && c19 == 24'd0);       // nothing to add: the empty corners of a puff
    gone <= reset ? 2'd0 : {v[17] && last17, g_valid && g_hidden}; gone_slot <= {who[17], g_slot};
  end

  // ------------------------------------------------ the queue, and the end
  wire         q_empty, q_quiet, w_ready, w_idle, step;
  wire [110:0] q;
  sync_fifo #(.DW(111), .LOG(6), .ROOM(24), .STYLE("distributed")) queue (
    .clk(clk), .reset(reset), .push(v20), .pop(!q_empty && w_ready), .din({see20, shadow20, hides20, c20, z20, about20[12:0]}),
    .head(q), .empty(q_empty), .quiet(q_quiet), .nearly_full(hold));
  assign idle = b_quiet && !g_valid && p_idle && !p_valid && v == 0 && !v20 && q_quiet && w_idle;
  wire [8:0]     raddr, solid_addr, layers_addr;
  wire [63:0]    depths, solid_z;
  wire [95:0]    solid_rgb;
  wire [8*L-1:0] layers, layers_d;
  wire [3:0]     solid_we, layers_we;
  square_writer #(.L(L), .BITS(BITS)) writer (
    .clk(clk), .reset(reset), .in_valid(!q_empty), .in_ready(w_ready),
    .in_see(q[110]), .in_shadow(q[109]), .in_hides(q[108:101]), .in_rgb(q[100:77]), .in_z(q[76:13]), .in_mask(q[12:9]), .in_at(q[8:0]),
    .fresh(fresh), .step(step), .raddr(raddr), .depths(depths), .layers(layers), .solid_we(solid_we), .solid_addr(solid_addr), .solid_z(solid_z), .solid_rgb(solid_rgb),
    .layers_we(layers_we), .layers_addr(layers_addr), .layers_d(layers_d), .far_we(far_we), .far_addr(far_addr), .far(far_d), .idle(w_idle), .ev_merge(ev_merge), .ev_wait(ev_wait));
  square_memory #(.L(L)) memory (
    .clk(clk), .front(front), .step(step), .raddr(raddr), .depths(depths), .layers(layers), .solid_we(solid_we), .solid_addr(solid_addr), .solid_z(solid_z), .solid_rgb(solid_rgb),
    .layers_we(layers_we), .layers_addr(layers_addr), .layers_d(layers_d),
    .out_wipe(out_wipe), .out_waddr(out_waddr), .out_raddr(out_raddr), .out_depths(out_depths), .out_rgb(out_rgb), .out_layers(out_layers));
endmodule
