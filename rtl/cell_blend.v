// Blends between the four texels of each pixel's cell, see cell_pick. Pixels wait here,
// in order, until their cell has been looked up. A new cell is put in place only when
// the pixel that asked for it gets to the front, so none is replaced too soon.
module cell_blend #(parameter EXTRA = 0) (      // bits of a texel, on top of its color, that aren't blended
  input              clk, reset,
  // from cell_pick
  input              in_valid,
  input              in_miss,
  input      [3:0]   in_place,
  input      [8:0]   in_fu, in_fv,
  output             in_hold,
  // cells that were looked up: {lower right, lower left, upper right, upper left}
  input              found_valid,
  input      [4*(24+EXTRA)-1:0] found,
  output             found_hold,     // stop soon: up to 3 more may come
  output             out_valid,
  input              out_ready,
  output     [23:0]  out_color,
  output     [(EXTRA == 0 ? 0 : EXTRA-1):0] out_extra      // from the nearest of the four
);
  localparam TW = 24 + EXTRA, XW = EXTRA == 0 ? 1 : EXTRA;
  wire         p_empty, p_pop, p_miss, q_empty, hold_o;
  wire [3:0]   p_place;
  wire [8:0]   p_fu, p_fv;
  wire [4*TW-1:0] q_four;
  sync_fifo #(.DW(23), .LOG(6), .ROOM(8)) pixels (
    .clk(clk), .reset(reset), .push(in_valid), .pop(p_pop), .din({in_miss, in_place, in_fu, in_fv}),
    .head({p_miss, p_place, p_fu, p_fv}), .empty(p_empty), .quiet(), .nearly_full(in_hold));
  sync_fifo #(.DW(4*TW), .LOG(3), .ROOM(4)) cells_in (
    .clk(clk), .reset(reset), .push(found_valid), .pop(p_pop && p_miss), .din(found),
    .head(q_four), .empty(q_empty), .quiet(), .nearly_full(found_hold));
  assign p_pop = !p_empty && (!p_miss || !q_empty) && !hold_o;

  // blend across, then down. The products get a clock to travel.
  reg  [4*TW-1:0] cells [0:15];
  reg  [4*TW-1:0] four1;
  reg  [8:0]   fu1, fv1, fu2, fv2, fv3, fv4, fv5, fv6;
  reg  [8:1]   b;
  always @(posedge clk) begin
    if (p_pop && p_miss) cells[p_place] <= q_four;
    four1 <= p_miss ? q_four : cells[p_place]; fu1 <= p_fu; fv1 <= p_fv;
    fu2 <= fu1; fv2 <= fv1; fv3 <= fv2; fv4 <= fv3; fv5 <= fv4; fv6 <= fv5;
    b <= reset ? 8'd0 : {b[7:1], p_pop};
  end
  wire [23:0] answer;
  genvar c;
  generate
    for (c = 0; c < 3; c = c + 1) begin : g_color
      wire [7:0] nw = four1[c*8 +: 8], ne = four1[TW+c*8 +: 8], sw = four1[2*TW+c*8 +: 8], se = four1[3*TW+c*8 +: 8];
      reg         [7:0]  nw2, nw3, nw4, sw2, sw3, sw4;
      reg  signed [8:0]  north2, south2;     // differences
      reg  signed [18:0] n3, n4, s3, s4;
      reg         [15:0] top5, low5, top6, top7;
      reg  signed [16:0] down6;
      reg  signed [26:0] d7;
      reg         [7:0]  out8;
      wire signed [18:0] n_sum = $signed({3'd0, nw4, 8'd0}) + n4, s_sum = $signed({3'd0, sw4, 8'd0}) + s4;
      wire signed [27:0] sum = $signed({4'd0, top7, 8'd0}) + {d7[26], d7};
      always @(posedge clk) begin
        nw2 <= nw; sw2 <= sw; north2 <= $signed({1'b0, ne}) - $signed({1'b0, nw}); south2 <= $signed({1'b0, se}) - $signed({1'b0, sw});
        n3 <= north2 * $signed({1'b0, fu2}); s3 <= south2 * $signed({1'b0, fu2}); nw3 <= nw2; sw3 <= sw2;
        n4 <= n3; s4 <= s3; nw4 <= nw3; sw4 <= sw3;
        top5 <= n_sum[15:0]; low5 <= s_sum[15:0];
        down6 <= $signed({1'b0, low5}) - $signed({1'b0, top5}); top6 <= top5;
        d7 <= down6 * $signed({1'b0, fv6}); top7 <= top6;
        out8 <= sum[23:16];
      end
      assign answer[c*8 +: 8] = out8;
    end
  endgenerate
  wire [XW-1:0] extra;
  generate
    if (EXTRA != 0) begin : g_extra
      wire [1:0] near = {fv1[8:7] != 0, fu1[8:7] != 0};
      reg  [XW-1:0] extra2;
      always @(posedge clk) extra2 <= four1[near*TW+24 +: XW];
      delay #(.DW(XW), .N(6)) along (.clk(clk), .d(extra2), .q(extra));
    end else begin : g_none
      assign extra = 1'b0;
    end
  endgenerate
  wire o_empty;
  sync_fifo #(.DW(24+XW), .LOG(4), .ROOM(11)) done (
    .clk(clk), .reset(reset), .push(b[8]), .pop(out_valid && out_ready), .din({extra, answer}),
    .head({out_extra, out_color}), .empty(o_empty), .quiet(), .nearly_full(hold_o));
  assign out_valid = !o_empty;
endmodule
