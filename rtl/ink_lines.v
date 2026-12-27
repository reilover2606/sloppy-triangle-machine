// Draws lines around things while a square's pixels go out: a pixel of the solid
// surface becomes ink where ink_test says so. Lines only look at pixels to the left and
// above, two each way. What the next square needs is kept, so the lines run on across the
// squares' borders, as long as the squares come in rows from the left.
//
// With two lanes, the pixels left of the second lane's tile are the first lane's last
// ones, which come 8 pixels later. So everything waits until 8 more pixels have come.
// After the last ones, send 8 with in_real low to push them out.
module ink_lines #(parameter PIPES = 1, parameter K = 2) (
  input                clk, reset,
  input  [56:0]        ink,            // {thick from, from, on, color}: see software/sloppy.h
  input                wide,           // colors go on past white: 510 is white, instead of 255
  input                in_step, in_real,
  input                in_first,       // the first tile of its row in the square
  input  [2:0]         in_i,           // which pixel of the tile
  input  [9:0]         in_x, in_y,     // of the first lane, in the picture
  input                in_last,        // the very last
  input  [19:0]        in_line,        // address where the row starts
  input  [10:0]        in_column,      // of the first lane, in the square
  input  [PIPES*56-1:0]   in_solid,    // {how much light is the sun's, surface number, depth, rgb}
  input  [PIPES*K*56-1:0] in_layers,
  input  [PIPES*40-1:0]   in_above,    // {two above, one above}, each {surface number, depth}
  output               out_step, out_last,
  output [9:0]         out_x, out_y,
  output [19:0]        out_line,
  output [10:0]        out_column,
  output [PIPES*53-1:0]   out_solid,   // {how much light is the sun's, is it ink, depth, rgb}
  output [PIPES*K*56-1:0] out_layers
);
  localparam TEST = 6;                 // clocks from a pixel leaving the ring to knowing about its line
  localparam SW = PIPES*(56 + K*56);
  wire        on = ink[24];
  wire [29:0] color = wide ? {1'b0, ink[23:16], 2'b00, ink[15:8], 2'b00, ink[7:0], 1'b0} : {2'b00, ink[23:16], 2'b00, ink[15:8], 2'b00, ink[7:0]};
  wire [15:0] from = ink[40:25], thick = ink[56:41];
  genvar g;
  integer i;

  // ---------------------------------------------- wait for the pixels on the left
  reg                b_step;
  wire               b_real, b_first, b_last;
  wire [2:0]         b_i;
  wire [9:0]         b_x, b_y;
  wire [19:0]        b_line;
  wire [10:0]        b_column;
  wire [PIPES*56-1:0] b_solid;
  wire [PIPES*K*56-1:0] b_layers;
  generate
    if (PIPES == 2) begin : g_ring
      pixel_ring #(.DW(SW+57)) ring (.clk(clk), .push(in_step),
        .d({in_real, in_first, in_last, in_i, in_x, in_y, in_line, in_column, in_solid, in_layers}),
        .q({b_real, b_first, b_last, b_i, b_x, b_y, b_line, b_column, b_solid, b_layers}));
    end else begin : g_none
      reg [SW+56:0] q;
      always @(posedge clk) if (in_step) q <= {in_real, in_first, in_last, in_i, in_x, in_y, in_line, in_column, in_solid, in_layers};
      assign {b_real, b_first, b_last, b_i, b_x, b_y, b_line, b_column, b_solid, b_layers} = q;
    end
  endgenerate
  // what was in the ring before the first 8 doesn't count
  reg [3:0] filled;
  reg       fill;
  always @(posedge clk) begin
    b_step <= !reset && in_step;
    if (reset) begin filled <= 4'd0; fill <= 1'b0; end
    else if (in_step) begin fill <= filled[3]; if (!filled[3]) filled <= filled + 4'd1; end
  end
  wire b_ok = b_step && b_real && (PIPES == 1 || fill);

  // ------------------------------------------------------------- lines, sideways
  function [19:0] place(input [49:0] solid);     // {surface number, depth}
    place = solid[49:30];
  endfunction
  reg  [19:0] left1 [0:PIPES-1], left2 [0:PIPES-1];           // the last ones on each lane
  reg  [19:0] early1, early2, early3;                         // the first lane's, before the wait
  reg  [39:0] edges [0:63];                                   // the last two of the square before, by row
  wire [39:0] edge_q = edges[b_y[5:0]];
  wire [19:0] b_last_place = place(b_solid[(PIPES-1)*56 +: 50]);
  always @(posedge clk) begin
    if (in_step) begin early1 <= place(in_solid[49:0]); early2 <= early1; early3 <= early2; end
    if (b_step) for (i = 0; i < PIPES; i = i + 1) begin left1[i] <= place(b_solid[i*56 +: 50]); left2[i] <= left1[i]; end
    if (b_ok && b_column[5:3] == (PIPES == 2 ? 3'd6 : 3'd7) && b_i == 3'd7) edges[b_y[5:0]] <= {left1[PIPES-1], b_last_place};
  end
  wire [PIPES-1:0]    side;
  wire [PIPES*16-1:0] side_top;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_side
      reg  [19:0] s, a, b;
      reg         go;
      // the two before this tile: from the other lane, or from the square before
      wire [19:0] before1 = g == 1 ? early2 : b_first ? edge_q[19:0] : left1[PIPES-1];
      wire [19:0] before2 = g == 1 ? early3 : b_first ? edge_q[39:20] : left2[PIPES-1];
      // one pixel into the tile, what was last on the other lane is one further back
      wire [19:0] before1_late = g == 1 ? early3 : b_first ? edge_q[19:0] : left2[PIPES-1];
      always @(posedge clk) begin
        s  <= place(b_solid[g*56 +: 50]);
        a  <= b_i == 3'd0 ? before1 : left1[g];
        b  <= b_i == 3'd0 ? before2 : b_i == 3'd1 ? before1_late : left2[g];
        go <= on && (g == 1 || b_x[9:1] != 9'd0);
      end
      ink_test test (.clk(clk), .on(go), .s(s), .a(a), .b(b), .from(from), .thick(thick), .line(side[g]), .top(side_top[g*16 +: 16]));
    end
  endgenerate

  // -------------------------------------------------- lines, down; then both at once
  localparam PW = SW + 56;
  wire [PIPES-1:0]    down;
  wire [PIPES*16-1:0] down_top;
  wire [PIPES*56-1:0] c_solid;
  reg  [TEST:1]       c_step;          // b_ok, later
  reg  [TEST:1]       d_step;          // in_step, later
  always @(posedge clk) begin
    c_step <= reset ? {TEST{1'b0}} : {c_step[TEST-1:1], b_ok};
    d_step <= reset ? {TEST{1'b0}} : {d_step[TEST-1:1], in_step};
  end
  wire                c_first, c_last;
  wire [2:0]          c_i;
  wire [9:0]          c_x, c_y;
  wire [19:0]         c_line;
  wire [10:0]         c_column;
  wire [PIPES*K*56-1:0] c_layers;
  clock_ring #(.DW(PW), .N(TEST)) along (.clk(clk), .d({b_first, b_last, b_i, b_x, b_y, b_line, b_column, b_solid, b_layers}),
    .q({c_first, c_last, c_i, c_x, c_y, c_line, c_column, c_solid, c_layers}));
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_down
      reg  [19:0] s, a, b;
      reg         go;
      wire        line;
      wire [15:0] top;
      always @(posedge clk) begin
        s <= place(in_solid[g*56 +: 50]); a <= in_above[g*40 +: 20]; b <= in_above[g*40+20 +: 20];
        go <= on && in_y[9:1] != 9'd0;
      end
      ink_test test (.clk(clk), .on(go), .s(s), .a(a), .b(b), .from(from), .thick(thick), .line(line), .top(top));
      if (PIPES == 2) begin : g_wait
        pixel_ring #(.DW(17)) ring (.clk(clk), .push(d_step[TEST]), .d({line, top}), .q({down[g], down_top[g*16 +: 16]}));
      end else begin : g_now
        reg [16:0] q;
        always @(posedge clk) if (d_step[TEST]) q <= {line, top};
        assign {down[g], down_top[g*16 +: 16]} = q;
      end
    end
  endgenerate

  // the ink is as near as the nearest thing it outlines
  reg                  o1_step, o2_step;
  reg  [PIPES-1:0]     o1_line, o2_line;
  reg  [PIPES*16-1:0]  o1_top, o2_z;
  reg  [PIPES*56-1:0]  o1_solid;
  reg  [PIPES*30-1:0]  o2_rgb;
  reg  [PIPES*6-1:0]   o2_sun;
  reg  [PIPES*K*56-1:0] o1_layers, o2_layers;
  reg  [51:0]          o1_along, o2_along;
  always @(posedge clk) begin
    o1_step <= !reset && c_step[TEST]; o2_step <= !reset && o1_step;
    o1_solid <= c_solid; o1_layers <= c_layers; o1_along <= {c_last, c_x, c_y, c_line, c_column};
    o2_layers <= o1_layers; o2_along <= o1_along;
    for (i = 0; i < PIPES; i = i + 1) begin
      o1_line[i] <= side[i] || down[i];
      o1_top[i*16 +: 16] <= side[i] && !(down[i] && down_top[i*16 +: 16] > side_top[i*16 +: 16]) ? side_top[i*16 +: 16] : down_top[i*16 +: 16];
      o2_line[i] <= o1_line[i];
      o2_z[i*16 +: 16]   <= o1_line[i] ? o1_top[i*16 +: 16] : o1_solid[i*56+30 +: 16];
      o2_sun[i*6 +: 6]   <= o1_line[i] ? 6'd0 : o1_solid[i*56+50 +: 6];
      o2_rgb[i*30 +: 30] <= o1_line[i] ? color : o1_solid[i*56 +: 30];
    end
  end
  assign out_step = o2_step;
  assign {out_last, out_x, out_y, out_line, out_column} = o2_along;
  assign out_layers = o2_layers;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_out
      assign out_solid[g*53 +: 53] = {o2_sun[g*6 +: 6], o2_line[g], o2_z[g*16 +: 16], o2_rgb[g*30 +: 30]};
    end
  endgenerate
endmodule
