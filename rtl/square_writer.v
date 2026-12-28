// The end of a pixel line: here it's decided what's hidden, for the four pixels of a square at once, and what isn't is written.
//
// See-through pixels find their places among the layers, four at a time, and only pixels with a layer too many wait in line for the one set of
// multipliers that makes two into one. The rest of their square doesn't wait.
//
//   0  does it have to wait?         1, 2  the memory is read         3  hidden or not. Solid pixels are written     4, 5  places among the layers
//   6-8   two layers become one, and all are written. What has more than one such pixel stays at 5 for longer, and everything before it too
//
// A square that has pixels in common with one that isn't written yet waits until it is.
module square_writer #(parameter L = 49, parameter BITS = 12) (
  input               clk, reset,
  input               in_valid,
  output              in_ready,
  input               in_see,          // it's see-through
  input               in_shadow,
  input      [7:0]    in_hides,
  input      [23:0]   in_rgb,          // for all four
  input      [63:0]   in_z,
  input      [3:0]    in_mask,
  input      [8:0]    in_at,
  // the memory, see square_memory
  input               fresh,           // the next picture starts
  output              step,
  output     [8:0]    raddr,
  input      [63:0]   depths,
  input      [8*L-1:0] layers,
  output     [3:0]    solid_we,
  output     [8:0]    solid_addr,
  output     [63:0]   solid_z,
  output     [95:0]   solid_rgb,
  output reg [3:0]    layers_we,       // at 8
  output reg [8:0]    layers_addr,
  output reg [8*L-1:0] layers_d,
  // for far_blocks
  output reg          far_we,          // at 5
  output reg [8:0]    far_addr,
  output reg [BITS-1:0] far,
  output              idle,
  output              ev_merge, ev_wait
);
  integer i;
  genvar  g;
  localparam IW = 32 + 64;
  reg  [5:1]     v;                    // something's at this stage
  reg            see1, see2, see3;
  reg            shadow1, shadow2;
  reg  [IW-1:0]  what1, what2, what3;  // {hides, rgb, z}
  reg  [3:0]     mask1, mask2, mask4, todo5, mask6, mask7;
  reg  [8:0]     at1, at2, at3, at4, at5, at6, at7;

  // ------------------------------------------------ 0: does it have to wait?
  // That's found out when a square gets here, by comparing it with all that are ahead of it, and after that the answers move along with those.
  reg            c_valid, c_see, c_shadow;
  reg  [31:0]    c_look;
  reg  [63:0]    c_z;
  reg  [3:0]     c_mask, mask3;
  reg  [8:0]     c_at;
  reg  [3:1]     solid_ahead;          // a solid square with pixels in common is at this stage
  reg  [8:1]     see_ahead;            // a see-through one. Solid pixels don't look at layers, so they don't wait for those
  wire           issue = c_valid && step && solid_ahead == 3'd0 && see_ahead == 8'd0;
  assign         in_ready = !c_valid || issue;
  wire           load = in_valid && in_ready;
  assign         ev_wait = c_valid && !issue;
  assign         raddr = c_at;
  assign         idle = !in_valid && !c_valid && v == 5'd0 && mask6 == 4'd0 && mask7 == 4'd0 && layers_we == 4'd0;
  function same(input [8:0] a, input [3:0] am, input [8:0] b, input [3:0] bm);
    same = a == b && (am & bm) != 4'd0;
  endfunction
  // which stages have one now, 0 to 7. What's at 8 is written before this one reads
  wire [7:0]     alike = {same(in_at, in_mask, at7, mask7), same(in_at, in_mask, at6, mask6),
                          v[5] && same(in_at, in_mask, at5, todo5), v[4] && same(in_at, in_mask, at4, mask4), v[3] && same(in_at, in_mask, at3, mask3),
                          v[2] && same(in_at, in_mask, at2, mask2), v[1] && same(in_at, in_mask, at1, mask1), issue && same(in_at, in_mask, c_at, c_mask)};
  wire [7:0]     are_see = {4'b1111, see3, see2, see1, c_see};
  wire [3:0]     solid_now = load ? alike[3:0] & ~are_see[3:0] : {solid_ahead, 1'b0};
  wire [7:0]     see_now = load ? alike & are_see & {8{in_see}} : {see_ahead[7:1], 1'b0};
  always @(posedge clk) begin
    if (in_ready) begin c_see <= in_see; c_shadow <= in_shadow; c_look <= {in_hides, in_rgb}; c_z <= in_z; c_mask <= in_mask; c_at <= in_at; end
    c_valid <= !reset && (in_ready ? in_valid : 1'b1);
    // a clock later they're all one stage further, but for the first five if there's no step. One that leaves 5 in two goes is at both 5 and 6
    solid_ahead <= step ? solid_now[2:0] : solid_now[3:1];
    see_ahead   <= {see_now[7:5], step ? see_now[4:0] : see_now[5:1]};
  end

  // ------------------------------------------------ 3: hidden or not
  reg  [63:0]    old3;
  reg  [3:0]     pass3;
  wire [3:0]     pass2;
  wire           solid3 = v[3] && !see3 && step;
  reg  [BITS-1:0] f [0:3];
  reg             f_we;
  reg  [8:0]      f_at;
  reg  [BITS-1:0] fa, fb;
  // the square before may have been the same one, with other pixels, and written after this one was read
  reg             last_ok;
  reg  [8:0]      last_at;
  reg  [4*BITS-1:0] last_z;
  wire            again = last_ok && last_at == at3;
  always @* for (i = 0; i < 4; i = i + 1) f[i] = pass3[i] ? what3[16*i+16-BITS +: BITS] : again ? last_z[i*BITS +: BITS] : old3[16*i+16-BITS +: BITS];
  always @(posedge clk) begin
    if (reset || fresh) last_ok <= 1'b0; else if (solid3 && pass3 != 4'd0) last_ok <= 1'b1;
    if (solid3 && pass3 != 4'd0) begin last_at <= at3; for (i = 0; i < 4; i = i + 1) last_z[i*BITS +: BITS] <= f[i]; end
  end
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_pass
      assign pass2[g] = mask2[g] && what2[16*g +: 16] > depths[16*g +: 16];
    end
  endgenerate
  assign solid_we = solid3 ? pass3 : 4'd0;
  assign solid_addr = at3;
  assign solid_z = what3[63:0];
  assign solid_rgb = {4{what3[87:64]}};

  // ------------------------------------------------ 3 to 5: places among the layers
  wire [8*L-1:0] list5;
  wire [3:0]     full4, full5, far_pair5;
  wire [4*L-1:0] near5, far5;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_place
      layer_place #(.L(L)) place (.clk(clk), .step(step), .old(layers[g*2*L +: 2*L]), .solid(depths[16*g +: 16]),
        .item({shadow2, what2[16*g +: 16], what2[95:88], what2[87:64]}),
        .list(list5[g*2*L +: 2*L]), .full_soon(full4[g]), .full(full5[g]), .far_pair(far_pair5[g]), .near(near5[g*L +: L]), .far(far5[g*L +: L]));
    end
  endgenerate

  // ------------------------------------------------ 5: one pair a clock
  wire [3:0]     pairs = todo5 & full5;
  wire [3:0]     more_pairs = pairs & (pairs - 4'd1);
  wire [3:0]     one = pairs & ~more_pairs;
  wire [1:0]     which = {one[3] || one[2], one[3] || one[1]};
  // more than one, worked out a clock before
  reg            more5;
  wire [3:0]     soon = v[4] ? mask4 & full4 : 4'd0;
  assign         step = !more5;
  always @(posedge clk) more5 <= !reset && (step ? (soon & (soon - 4'd1)) != 4'd0 : (more_pairs & (more_pairs - 4'd1)) != 4'd0);
  assign         ev_merge = v[5] && pairs != 4'd0;

  // ------------------------------------------------ 6 to 8: what the nearer one lets through of the farther one is added to it
  reg  [3:0]     pair6, pair7;         // the pixel whose layers do
  reg            far_pair6, far_pair7;
  reg  [8*L-1:0] list6, list7;
  reg  [L-1:0]   near6, near7;
  reg  [31:0]    far6;
  reg            shadow6, shadow7;
  reg  [8:0]     through6;
  reg  [7:0]     far_hides7;
  reg  [16:0]    part7 [0:2];
  reg  [15:0]    both7;
  reg  [L-1:0]   now;
  reg  [9:0]     sum;
  reg  [16:0]    round;
  always @* begin
    now = near7;
    now[L-1] = shadow7;
    for (i = 0; i < 3; i = i + 1) begin
      round = part7[i] + 17'd128;
      sum = {2'd0, near7[8*i +: 8]} + {1'b0, round[16:8]};
      now[8*i +: 8] = sum[9:8] != 2'd0 ? 8'd255 : sum[7:0];
    end
    sum = {2'd0, near7[31:24]} + {2'd0, far_hides7} - {2'd0, both7[15:8]};
    now[31:24] = sum[9:8] != 2'd0 ? 8'd255 : sum[7:0];
  end
  wire [L-1:0]   near_one = near5[which*L +: L], far_one = far5[which*L +: L];
  always @(posedge clk) begin
    if (step) begin
      v <= {v[4:1], issue};
      see1 <= c_see; see2 <= see1; see3 <= see2;
      shadow1 <= c_shadow; shadow2 <= shadow1;
      what1 <= {c_look, c_z}; what2 <= what1; what3 <= what2;
      mask1 <= c_mask; mask2 <= mask1; mask3 <= mask2;
      at1 <= c_at; at2 <= at1; at3 <= at2; at4 <= at3; at5 <= at4;
      old3 <= depths; pass3 <= pass2;
      mask4 <= see3 ? pass3 : 4'd0; todo5 <= v[4] ? mask4 : 4'd0;
    end else todo5 <= more_pairs;
    f_we <= solid3 && pass3 != 4'd0; f_at <= at3; fa <= f[0] < f[1] ? f[0] : f[1]; fb <= f[2] < f[3] ? f[2] : f[3];
    far_we <= f_we; far_addr <= f_at; far <= fa < fb ? fa : fb;

    mask6 <= v[5] ? (todo5 & ~full5) | one : 4'd0; pair6 <= one; at6 <= at5;
    list6 <= list5; far_pair6 <= far_pair5[which]; near6 <= near_one; far6 <= far_one[31:0]; shadow6 <= near_one[L-1] || far_one[L-1];
    through6 <= 9'd256 - {1'b0, near_one[31:24]};
    mask7 <= mask6; pair7 <= pair6; at7 <= at6; list7 <= list6; far_pair7 <= far_pair6; near7 <= near6; shadow7 <= shadow6; far_hides7 <= far6[31:24];
    for (i = 0; i < 3; i = i + 1) part7[i] <= {9'd0, far6[8*i +: 8]} * {8'd0, through6};
    both7 <= {8'd0, near6[31:24]} * {8'd0, far6[31:24]};
    layers_we <= mask7; layers_addr <= at7;
    for (i = 0; i < 4; i = i + 1) begin
      layers_d[i*2*L +: L]     <= pair7[i] && !far_pair7 ? now : list7[i*2*L +: L];
      layers_d[i*2*L+L +: L]   <= pair7[i] && far_pair7 ? now : list7[i*2*L+L +: L];
    end
    if (reset) begin v <= 5'd0; todo5 <= 4'd0; mask6 <= 4'd0; mask7 <= 4'd0; layers_we <= 4'd0; end
  end
endmodule
