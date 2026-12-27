// Reads the finished picture out, draws lines around things, blends each pixel's layers, and clears the memory as
// it goes. With one pipe that's a pixel per clock.
//
// With two pipes, a place in their memories holds pixels 8 apart: one in an even tile
// of the row and one in the odd tile after it. Both come out at once, on two lanes: the
// even tiles' pixels on the first, the odd tiles' on the second. When the picture
// ends with an even tile, the second lane has nothing there.
//
//   memory -> ink_lines -> pixel_blend -> paper
module scan_out #(
  parameter WIDTH = 360, parameter HEIGHT = 240, parameter K = 2,
  parameter PIPES = 1, parameter STRIDE = 360, parameter BAW = 17,   // see sloppy_machine
  parameter MEM = 4                 // clocks from raddr to solid_q and layers_q
) (
  input                clk, reset, start,
  input  [56:0]        ink,         // see ink_lines
  input  [29:0]        sheet,       // see paper
  input  [9:0]         x_first, y_first,   // where this is in the whole picture; read at start
  input                hold,        // pause; pixels already on their way still come out
  output reg           busy,
  output reg [BAW-1:0] raddr,       // the same for both pipes' memories
  input  [PIPES*44-1:0]   solid_q,
  input  [PIPES*K*50-1:0] layers_q,
  output reg           we,
  output reg [BAW-1:0] waddr,
  output [PIPES-1:0]   out_valid,
  output [PIPES*20-1:0] out_addr,   // y * WIDTH + x
  output [PIPES*24-1:0] out_rgb,
  output [PIPES*9-1:0] out_back,
  output               done
);
  localparam [31:0] LAST = STRIDE*HEIGHT - 1, X_LAST = STRIDE - 1, W32 = WIDTH;
  reg            reading;
  reg [3:0]      pushing;           // steps after the last pixel, for ink_lines
  reg [9:0]      x, y;              // x is in one pipe's memory
  reg [9:0]      x0, y0;
  reg [19:0]     line;              // where the row starts in the picture
  wire           read = reading && !hold;
  wire           step = (reading || pushing != 0) && !hold;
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

  reg  [PIPES*44-1:0]   a_solid;
  reg  [PIPES*K*50-1:0] a_layers;
  wire [PIPES*40-1:0]   a_above;
  genvar g;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_in
      // whose memory this lane's pixel is in
      wire from = PIPES == 2 && (g[0] ^ p[MEM-1][0]);
      always @(posedge clk) begin
        a_solid[g*44 +: 44] <= solid_q[from*44 +: 44];
        a_layers[g*K*50 +: K*50] <= layers_q[from*K*50 +: K*50];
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
        if (v[MEM] && a_real) above[back_at] <= {q2[19:0], a_solid[g*44+24 +: 20]};
      end
    end
  endgenerate

  wire                  l_step, l_last;
  wire [9:0]            l_x, l_y;
  wire [19:0]           l_line;
  wire [10:0]           l_column;
  wire [PIPES*41-1:0]   l_solid;
  wire [PIPES*K*50-1:0] l_layers;
  ink_lines #(.PIPES(PIPES), .K(K)) lines (
    .clk(clk), .reset(reset), .ink(ink), .in_step(v[MEM]), .in_real(a_real), .in_first(a_first), .in_i(a_i), .in_x(a_x), .in_y(a_y),
    .in_last(a_last), .in_line(a_line), .in_column(a_column), .in_solid(a_solid), .in_layers(a_layers), .in_above(a_above),
    .out_step(l_step), .out_last(l_last), .out_x(l_x), .out_y(l_y), .out_line(l_line), .out_column(l_column),
    .out_solid(l_solid), .out_layers(l_layers));

  localparam BLEND = 3*K + 4, PAPER = 5;
  reg  [BLEND+PAPER:1] w;
  always @(posedge clk) w <= reset ? {(BLEND+PAPER){1'b0}} : {w[BLEND+PAPER-1:1], l_step};
  wire [PIPES-1:0]     l_ink, b_ink, there;
  wire [PIPES*20-1:0]  l_addr;
  wire [PIPES-1:0]     l_there;
  wire [PIPES*24-1:0]  b_rgb;
  wire [PIPES*9-1:0]   b_back;
  wire [5:0]           b_x, b_y;
  wire                 is_last;
  clock_ring #(.DW(12+PIPES), .N(BLEND)) with_blend (.clk(clk), .d({l_x[5:0], l_y[5:0], l_ink}), .q({b_x, b_y, b_ink}));
  clock_ring #(.DW(1+PIPES*21), .N(BLEND+PAPER)) with_all (.clk(clk), .d({l_last, l_there, l_addr}), .q({is_last, there, out_addr}));
  assign done = w[BLEND+PAPER] && is_last;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_lane
      wire [10:0] mine = l_column + {7'd0, g[0], 3'd0};
      assign l_ink[g] = l_solid[g*41+40];
      assign l_there[g] = mine < W32[10:0];
      assign l_addr[g*20 +: 20] = l_line + {9'd0, mine};
      assign out_valid[g] = w[BLEND+PAPER] && there[g];
      pixel_blend #(.K(K)) blend (
        .clk(clk), .solid_in(l_solid[g*41 +: 40]), .layers(l_layers[g*K*50 +: K*50]),
        .out_rgb(b_rgb[g*24 +: 24]), .out_back(b_back[g*9 +: 9]));
    end
  endgenerate
  paper #(.PIPES(PIPES)) page (
    .clk(clk), .sheet(sheet), .in_x(b_x), .in_y(b_y), .in_ink(b_ink), .in_rgb(b_rgb), .in_back(b_back), .out_rgb(out_rgb), .out_back(out_back));
endmodule
