// Reads the finished picture out, draws lines around things, blends each pixel's layers, and clears the memory as
// it goes. With one pipe that's a pixel per clock.
//
// With two pipes, a place in their memories holds pixels 8 apart: one in an even tile
// of the row and one in the odd tile after it. Both come out at once, on two lanes: the
// even tiles' pixels on the first, the odd tiles' on the second. When the picture
// ends with an even tile, the second lane has nothing there.
//
//   memory -> ink_lines -> shadows -> pixel_blend -> color_table -> paper
module scan_out #(
  parameter WIDTH = 360, parameter HEIGHT = 240, parameter K = 2,
  parameter PIPES = 1, parameter STRIDE = 360, parameter BAW = 17,   // see sloppy_machine
  parameter SHADOWS = 0, parameter MAP_W = 360, parameter MAP_H = 240,
  parameter MEM = 4                 // clocks from raddr to solid_q and layers_q
) (
  input                clk, reset, start,
  input  [56:0]        ink,         // see ink_lines
  input  [29:0]        sheet,       // see paper
  input  [377:0]       sun,         // see shadows, also for the rest of these
  input                sun_fresh,
  input  [22:0]        tone,        // {the color table's place, whether there is one, squares, wide}: see sloppy_colors
  output               sun_ask,
  input                sun_ask_ready,
  output [31:0]        sun_addr,
  input                sun_rvalid,
  input  [127:0]       sun_rdata,
  input  [9:0]         x_first, y_first,   // where this is in the whole picture; read at start
  input                hold,        // pause; pixels already on their way still come out
  output reg           busy,
  output reg [BAW-1:0] raddr,       // the same for both pipes' memories
  input  [PIPES*56-1:0]   solid_q,
  input  [PIPES*K*56-1:0] layers_q,
  output reg           we,
  output reg [BAW-1:0] waddr,
  output [PIPES-1:0]   out_valid,
  output [PIPES*20-1:0] out_addr,   // y * WIDTH + x
  output [PIPES*24-1:0] out_rgb,
  output [PIPES*9-1:0] out_back,
  output               done
);
  wire           wide = SHADOWS != 0 && tone[0], squares = SHADOWS != 0 && tone[1], graded = SHADOWS != 0 && tone[2];
  localparam [31:0] LAST = STRIDE*HEIGHT - 1, X_LAST = STRIDE - 1, W32 = WIDTH;
  reg            reading;
  reg [3:0]      pushing;           // steps after the last pixel, for ink_lines
  reg [9:0]      x, y;              // x is in one pipe's memory
  reg [9:0]      x0, y0;
  reg [19:0]     line;              // where the row starts in the picture
  wire           stop;              // hold, or the shadows are behind
  wire           read = reading && !stop;
  wire           step = (reading || pushing != 0) && !stop;
  wire           last = raddr == LAST[BAW-1:0];
  always @(posedge clk) begin
    we    <= !reset && read;        // a pixel is cleared the clock after it's read
    waddr <= raddr;
    if (reset || start) begin
      busy <= !reset; reading <= !reset; pushing <= 4'd0; raddr <= 0; x <= 10'd0; y <= 10'd0; line <= 20'd0;
      x0 <= x_first; y0 <= y_first;
    end else begin
      if (read) begin
        raddr <= raddr + 1'b1;
        x <= x == X_LAST[9:0] ? 10'd0 : x + 10'd1;
        if (x == X_LAST[9:0]) begin y <= y + 10'd1; line <= line + W32[19:0]; end
        if (last) begin reading <= 1'b0; pushing <= PIPES == 2 ? 4'd8 : 4'd0; end
      end else if (step) pushing <= pushing - 4'd1;
      if (done) busy <= 1'b0;
    end
  end

  // along with the memory: which pixel it is
  localparam PW = 58;               // {real, first tile, last, i, x, y, line, column, y bit 3}
  wire [10:0]    column = PIPES == 2 ? {x[9:3], 1'b0, x[2:0]} : {1'b0, x};     // the first lane's
  reg  [MEM:0]   v;                 // a step, 1 to MEM+1 clocks later
  reg  [PW-1:0]  p [0:MEM];
  integer i;
  always @(posedge clk) begin
    v    <= reset ? {(MEM+1){1'b0}} : {v[MEM-1:0], step};
    p[0] <= {read, x[9:3] == 7'd0, last, x[2:0], x0 + column[9:0], y0 + y, line, column, y[3]};
    for (i = 1; i <= MEM; i = i + 1) p[i] <= p[i-1];
  end
  wire           a_real, a_first, a_last, a_odd;
  wire [2:0]     a_i;
  wire [9:0]     a_x, a_y;
  wire [19:0]    a_line;
  wire [10:0]    a_column;
  assign {a_real, a_first, a_last, a_i, a_x, a_y, a_line, a_column, a_odd} = p[MEM];

  reg  [PIPES*56-1:0]   a_solid;
  reg  [PIPES*K*56-1:0] a_layers;
  wire [PIPES*40-1:0]   a_above;
  genvar g;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_in
      // whose memory this lane's pixel is in
      wire from = PIPES == 2 && (g[0] ^ p[MEM-1][0]);
      always @(posedge clk) begin
        a_solid[g*56 +: 56] <= solid_q[from*56 +: 56];
        a_layers[g*K*56 +: K*56] <= layers_q[from*K*56 +: K*56];
      end
      // surface and depth of the two pixels above, for every column of the whole picture
      localparam LOG = PIPES == 2 ? 9 : 10;
      wire [9:0] ax = p[MEM-2][PW-7 -: 10];
      wire [LOG-1:0] at, back_at;
      if (PIPES == 2) begin : g_half
        assign at = {ax[9:4], ax[2:0]};
        assign back_at = {a_x[9:4], a_x[2:0]};
      end else begin : g_all
        assign at = ax;
        assign back_at = a_x;
      end
      reg [39:0] above [0:(1<<LOG)-1];
      reg [39:0] q1, q2;
      assign a_above[g*40 +: 40] = q2;
      always @(posedge clk) begin
        q1 <= above[at]; q2 <= q1;
        if (v[MEM] && a_real) above[back_at] <= {q2[19:0], a_solid[g*56+30 +: 20]};
      end
    end
  endgenerate

  wire                  l_step, l_last;
  wire [9:0]            l_x, l_y;
  wire [19:0]           l_line;
  wire [10:0]           l_column;
  wire [PIPES*53-1:0]   l_solid;
  wire [PIPES*K*56-1:0] l_layers;
  ink_lines #(.PIPES(PIPES), .K(K)) lines (
    .clk(clk), .reset(reset), .ink(ink), .wide(wide), .in_step(v[MEM]), .in_real(a_real), .in_first(a_first), .in_i(a_i), .in_x(a_x), .in_y(a_y),
    .in_last(a_last), .in_line(a_line), .in_column(a_column), .in_solid(a_solid), .in_layers(a_layers), .in_above(a_above),
    .out_step(l_step), .out_last(l_last), .out_x(l_x), .out_y(l_y), .out_line(l_line), .out_column(l_column),
    .out_solid(l_solid), .out_layers(l_layers));

  // shadows, on solid things only: what see-through layers hide or show is darkened, not the layers
  wire                  h_step, h_last;
  wire [5:0]            h_x, h_y;
  wire [19:0]           h_line;
  wire [10:0]           h_column;
  wire [PIPES*47-1:0]   h_solid;
  wire [PIPES*K*56-1:0] h_layers;
  wire                  loading, t_ask, t_ready, t_rvalid;
  wire [31:0]           t_addr;
  generate
    if (SHADOWS != 0) begin : g_shadows
      wire        d_ask, d_ready, d_rvalid;
      wire [31:0] d_addr;
      shadows #(.PIPES(PIPES), .K(K), .WIDTH(WIDTH), .HEIGHT(HEIGHT), .STRIDE(STRIDE), .MAP_W(MAP_W), .MAP_H(MAP_H), .AW(44)) dark (
        .clk(clk), .reset(reset), .fresh(sun_fresh), .start(start), .sun(sun), .squares(squares), .x_first(x_first), .y_first(y_first),
        .in_hold(stop), .in_step(l_step), .in_x(l_x), .in_y(l_y), .in_along({l_last, l_x[5:0], l_y[5:0], l_line, l_column}), .in_solid(l_solid), .in_layers(l_layers),
        .hold(hold || loading), .out_step(h_step), .out_along({h_last, h_x, h_y, h_line, h_column}), .out_solid(h_solid), .out_layers(h_layers),
        .ask(d_ask), .ask_ready(d_ready), .ask_addr(d_addr), .rvalid(d_rvalid), .rdata(sun_rdata));
      // the color table goes first: no pixel can leave before it's there
      ask_share share (
        .clk(clk), .reset(reset), .a_ask(t_ask), .b_ask(d_ask), .a_ready(t_ready), .b_ready(d_ready), .a_addr(t_addr), .b_addr(d_addr),
        .a_rvalid(t_rvalid), .b_rvalid(d_rvalid), .ask(sun_ask), .ask_ready(sun_ask_ready), .addr(sun_addr), .rvalid(sun_rvalid));
    end else begin : g_no_shadows
      assign stop = hold;
      assign {h_step, h_last, h_x, h_y, h_line, h_column, h_layers} = {l_step, l_last, l_x[5:0], l_y[5:0], l_line, l_column, l_layers};
      for (g = 0; g < PIPES; g = g + 1) begin : g_bare assign h_solid[g*47 +: 47] = l_solid[g*53 +: 47]; end
      assign {sun_ask, sun_addr} = 33'd0;
      assign {t_ready, t_rvalid} = 2'd0;
    end
  endgenerate

  // blending takes BLEND clocks, and the color table 10 of them. Without textures there is no table
  localparam TABLE = SHADOWS != 0 ? 10 : 0, BLEND = 3*K + 4 + (SHADOWS != 0 ? 11 : 0) + TABLE, PAPER = 5;
  reg  [BLEND+PAPER:1] w;
  always @(posedge clk) w <= reset ? {(BLEND+PAPER){1'b0}} : {w[BLEND+PAPER-1:1], h_step};
  wire [PIPES-1:0]     l_ink, b_ink, there;
  wire [PIPES*20-1:0]  l_addr;
  wire [PIPES-1:0]     l_there;
  wire [PIPES*24-1:0]  b_rgb;
  wire [PIPES*9-1:0]   b_back, m_back;
  wire [PIPES*30-1:0]  m_rgb;
  wire [PIPES-1:0]     m_bare, m_ink;
  wire [5:0]           b_x, b_y;
  wire                 is_last;
  clock_ring #(.DW(12+PIPES), .N(BLEND)) with_blend (.clk(clk), .d({h_x, h_y, l_ink}), .q({b_x, b_y, b_ink}));
  clock_ring #(.DW(1+PIPES*21), .N(BLEND+PAPER)) with_all (.clk(clk), .d({h_last, l_there, l_addr}), .q({is_last, there, out_addr}));
  assign done = w[BLEND+PAPER] && is_last;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_lane
      wire [10:0] mine = h_column + {7'd0, g[0], 3'd0};
      assign l_ink[g] = h_solid[g*47+46];
      assign l_there[g] = mine < W32[10:0];
      assign l_addr[g*20 +: 20] = h_line + {9'd0, mine};
      assign out_valid[g] = w[BLEND+PAPER] && there[g];
      pixel_blend #(.K(K), .COLORS(SHADOWS)) blend (
        .clk(clk), .squares(squares), .solid_in(h_solid[g*47 +: 46]), .layers(h_layers[g*K*56 +: K*56]),
        .out_rgb(m_rgb[g*30 +: 30]), .out_back(m_back[g*9 +: 9]), .out_bare(m_bare[g]));
    end
  endgenerate
  // then the color table, for all but lines and where there is nothing
  generate
    if (SHADOWS != 0) begin : g_table
      clock_ring #(.DW(PIPES), .N(BLEND-TABLE)) with_ink (.clk(clk), .d(l_ink), .q(m_ink));
      wire [PIPES-1:0] any;
      for (g = 0; g < PIPES; g = g + 1) begin : g_any assign any[g] = !m_bare[g] || (m_back[g*9 +: 9] == 9'd0 && !m_ink[g]); end
      color_table #(.PIPES(PIPES)) colors (
        .clk(clk), .reset(reset), .on(graded), .wide(wide), .graded(any), .in_rgb(m_rgb), .out_rgb(b_rgb),
        .start(sun_fresh), .base({tone[22:3], 12'd0}), .loading(loading),
        .ask(t_ask), .ask_ready(t_ready), .ask_addr(t_addr), .rvalid(t_rvalid), .rdata(sun_rdata));
      delay #(.DW(PIPES*9), .N(TABLE)) wait_back (.clk(clk), .d(m_back), .q(b_back));
    end else begin : g_no_table
      for (g = 0; g < PIPES; g = g + 1) begin : g_bytes
        assign b_rgb[g*24 +: 24] = {m_rgb[g*30+20 +: 8], m_rgb[g*30+10 +: 8], m_rgb[g*30 +: 8]};
      end
      assign b_back = m_back;
      assign m_ink = {PIPES{1'b0}};
      assign {loading, t_ask, t_addr} = 34'd0;
    end
  endgenerate
  paper #(.PIPES(PIPES)) page (
    .clk(clk), .sheet(sheet), .in_x(b_x), .in_y(b_y), .in_ink(b_ink), .in_rgb(b_rgb), .in_back(b_back), .out_rgb(out_rgb), .out_back(out_back));
endmodule
