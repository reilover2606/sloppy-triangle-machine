// Works through a tile's covered pixels, one per clock, in three stages:
//   A  picks the next pixel and finds its three edge values
//   B  turns those into blending weights and a coverage share, and starts the
//      memory read
//   C  tests depth, calculates a color if it needs a new one, and writes
//
// With coarser shading, the first visible pixel of each 2x2 or 4x4 block
// calculates a color and the rest of the block reuses it.
module pixel_pipe #(
  parameter EW = 36, parameter DW = 21, parameter AW = 17,
  parameter WIDTH = 360, parameter K = 8
) (
  input                  clk, reset,
  input                  soft_on,
  input  [1:0]           rate_log,      // 0: 1x1, 1: 2x2, 2: 4x4
  input  [7:0]           shade_clocks,  // clocks one color takes, at least 1
  // triangle, constant while the pipe is busy
  input  [3*DW-1:0]      dex, dey,
  input  [EW-1:0]        area,
  input  [40:0]          recip,
  input  [71:0]          band,
  input  [98:0]          rband,
  input  [47:0]          z,
  input  [71:0]          rgb,
  // tiles in
  input                  tile_valid,
  output                 tile_ready,
  input  [63:0]          tile_mask,
  input  [6:0]           tile_x, tile_y,
  input  [3*EW-1:0]      tile_e,
  output                 idle,
  // memory
  output                 mem_re,
  output [AW-1:0]        mem_raddr,
  input  [39:0]          solid_q,       // {z, rgb}
  input  [K*48-1:0]      layers_q,
  output                 solid_we,
  output [39:0]          solid_d,
  output                 layers_we,
  output [K*48-1:0]      layers_d,
  output [AW-1:0]        mem_waddr,
  // events to count
  output                 ev_ztest, ev_color, ev_dropped
);
  wire adv;   // the whole pipe moves together

  // ---------------------------------------------------------------- stage A
  reg [63:0]     mask;
  reg [6:0]      ax, ay;
  reg [3*EW-1:0] ae;
  reg            a_first;
  reg [5:0]      pick;
  integer i;
  always @* begin
    pick = 6'd0;
    for (i = 63; i >= 0; i = i - 1) if (mask[i]) pick = i[5:0];
  end
  wire        a_valid = mask != 0;
  wire [63:0] rest    = mask & (mask - 1'b1);
  assign tile_ready   = !a_valid || (adv && rest == 0);

  wire [3*EW-1:0] a_edge;
  genvar k;
  generate
    for (k = 0; k < 3; k = k + 1) begin : g_a
      wire signed [EW-1:0] dx = {{(EW-DW){dex[k*DW+DW-1]}}, dex[k*DW +: DW]};
      wire signed [EW-1:0] dy = {{(EW-DW){dey[k*DW+DW-1]}}, dey[k*DW +: DW]};
      wire signed [EW-1:0] col = {{(EW-3){1'b0}}, pick[2:0]};
      wire signed [EW-1:0] row = {{(EW-3){1'b0}}, pick[5:3]};
      assign a_edge[k*EW +: EW] = ae[k*EW +: EW] + col*dx + row*dy;
    end
  endgenerate

  // ---------------------------------------------------------------- stage B
  reg            b_valid, b_first;
  reg [9:0]      bx, by;
  reg [3*EW-1:0] be;
  // An edge value divided by the triangle's area is one corner's share, held
  // between 0 and 1 (65536) so that soft pixels outside don't overshoot.
  function [16:0] share(input signed [EW-1:0] e, input signed [EW-1:0] whole, input [40:0] r);
    reg [EW+40:0] p;
    begin
      p = {41'd0, e} * {{EW{1'b0}}, r};
      share = e <= 0 ? 17'd0 : e >= whole ? 17'd65536 : p[40:24];
    end
  endfunction
  wire [16:0] b_wa  = share(be[1*EW +: EW], area, recip);
  wire [16:0] b_wb0 = share(be[2*EW +: EW], area, recip);
  wire [16:0] b_sum = 17'd65536 - b_wa;
  wire [16:0] b_wb  = b_wb0 > b_sum ? b_sum : b_wb0;
  wire [16:0] b_wc  = b_sum - b_wb;

  // Coverage by one edge: 128 on the edge, 0 or 256 half a band away. The same
  // distance on the other side gives exactly 256 minus this, so two triangles
  // sharing an edge always add up to a whole pixel.
  function [8:0] ramp(input signed [EW-1:0] e, input [23:0] width, input [32:0] r);
    reg [EW-1:0] m;
    reg [56:0]   p;
    begin
      m = e < 0 ? -e : e;
      p = {33'd0, m[23:0]} * {24'd0, r};
      ramp = {m[EW-2:0], 1'b0} >= {{(EW-24){1'b0}}, width} ? (e < 0 ? 9'd0 : 9'd256)
           : e < 0 ? 9'd128 - {1'b0, p[31:24]} : 9'd128 + {1'b0, p[31:24]};
    end
  endfunction
  wire [8:0]  c0 = ramp(be[0*EW +: EW], band[23:0],  rband[32:0]);
  wire [8:0]  c1 = ramp(be[1*EW +: EW], band[47:24], rband[65:33]);
  wire [8:0]  c2 = ramp(be[2*EW +: EW], band[71:48], rband[98:66]);
  wire [26:0] c_all = {18'd0, c0} * {18'd0, c1} * {18'd0, c2};
  wire [8:0]  b_cov = soft_on ? {c_all[24:16]} : 9'd256;

  wire [31:0] b_addr = {22'd0, by} * WIDTH + {22'd0, bx};
  assign mem_raddr = b_addr[AW-1:0];
  assign mem_re    = adv && b_valid;

  // ---------------------------------------------------------------- stage C
  reg          c_valid, c_first;
  reg [2:0]    cx, cy;
  reg [16:0]   wa, wb, wc;
  reg [8:0]    cov;
  reg [AW-1:0] c_addr;

  function [15:0] mix16(input [47:0] v, input [16:0] p, input [16:0] q, input [16:0] s);
    reg [33:0] t;
    begin
      t = {18'd0, v[15:0]}*{17'd0, p} + {18'd0, v[31:16]}*{17'd0, q} + {18'd0, v[47:32]}*{17'd0, s};
      mix16 = t[31:16];
    end
  endfunction
  wire [15:0] c_z = mix16(z, wa, wb, wc);
  wire [15:0] c_r = mix16({8'd0, rgb[71:64], 8'd0, rgb[47:40], 8'd0, rgb[23:16]}, wa, wb, wc);
  wire [15:0] c_g = mix16({8'd0, rgb[63:56], 8'd0, rgb[39:32], 8'd0, rgb[15:8]},  wa, wb, wc);
  wire [15:0] c_b = mix16({8'd0, rgb[55:48], 8'd0, rgb[31:24], 8'd0, rgb[7:0]},   wa, wb, wc);

  wire tested  = c_valid && cov != 0;
  wire visible = tested && c_z > solid_q[39:24];
  wire opaque  = cov >= 9'd255;

  // colors already calculated for this triangle in this tile
  reg  [15:0] have;
  reg  [23:0] kept [0:15];
  wire [3:0]  block  = rate_log[1] ? {2'd0, cy[2], cx[2]} : {cy[2:1], cx[2:1]};
  wire        reuse  = rate_log != 0 && !c_first && have[block];
  wire        fresh  = visible && !reuse;
  wire [23:0] color  = reuse ? kept[block] : {c_r[7:0], c_g[7:0], c_b[7:0]};
  reg  [7:0]  waited;
  assign adv = !(fresh && waited + 8'd1 < shade_clocks);

  wire dropped;
  layer_insert #(.K(K)) insert (
    .old_list(layers_q), .solid_z(solid_q[39:24]),
    .item({c_z, cov[7:0], color}), .new_list(layers_d), .dropped(dropped));

  assign mem_waddr  = c_addr;
  assign solid_d    = {c_z, color};
  assign solid_we   = adv && visible && opaque;
  assign layers_we  = adv && visible && !opaque;
  assign ev_ztest   = adv && tested;
  assign ev_color   = adv && fresh;
  assign ev_dropped = layers_we && dropped;
  assign idle       = !a_valid && !b_valid && !c_valid;

  always @(posedge clk) begin
    if (tile_valid && tile_ready) begin
      mask <= tile_mask; ax <= tile_x; ay <= tile_y; ae <= tile_e; a_first <= 1'b1;
    end else if (adv && a_valid) begin
      mask <= rest; a_first <= 1'b0;
    end
    if (adv) begin
      b_valid <= a_valid; b_first <= a_first;
      bx <= {ax, pick[2:0]}; by <= {ay, pick[5:3]}; be <= a_edge;
      c_valid <= b_valid; c_first <= b_first;
      cx <= bx[2:0]; cy <= by[2:0]; c_addr <= b_addr[AW-1:0];
      wa <= b_wa; wb <= b_wb; wc <= b_wc; cov <= b_cov;
      waited <= 8'd0;
      if (c_valid) begin
        if (c_first) have <= fresh ? 16'd1 << block : 16'd0;
        else if (fresh) have[block] <= 1'b1;
      end
      if (fresh) kept[block] <= color;
    end else waited <= waited + 1'b1;
    if (reset) begin
      mask <= 64'd0; b_valid <= 1'b0; c_valid <= 1'b0; waited <= 8'd0; have <= 16'd0;
    end
  end
endmodule
