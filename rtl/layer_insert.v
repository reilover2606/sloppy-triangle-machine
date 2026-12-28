// Puts one see-through fragment into a pixel's list of layers, nearest first.
// Layers already hidden behind the solid surface are thrown away.
//
// When that leaves one layer too many, the two closest in depth become one. It
// keeps the nearer depth, both coverages added up, and the color of whichever
// covered more. Nothing is lost that would let the background show through.
//
// Glass isn't the same: it covers all of the pixel, and hides a part of everything behind it.
// So with glass, the nearer one's part comes off the farther one's: a + b - a*b.
//
// Glass's color is what it adds, already times its part. So two of those become one without losing
// anything: what the nearer one adds, and what it lets through of what the farther one adds. That can
// only be wrong if something comes in between later. Light that's added is glass that hides nothing.
//
// A shadow is glass that a pixel has only once. If one is there already, a new one isn't put in:
// the one that's there only gets the larger of the two coverages.
//
// Takes a new fragment every clock and answers 11 clocks later.
// Layer format: {shadow, mixed, glass, depth[15:0], coverage[7:0], r, g, b of 10 bits}. Depth 0 means empty.
// mixed: the color is what it adds. Glass always comes in so, but not all that it becomes one with.
// With E = 58 there's one more bit on top, that goes with the color: it's a ticket for one. See recipe_desk
module layer_insert #(parameter K = 2, parameter E = 57) (
  input                 clk,
  input                 wide, squares,       // see pixel_pipe
  input  [K*E-1:0]     old_list,
  input  [15:0]         solid_z,
  input  [E-1:0]         item,
  output reg [K*E-1:0] new_list,
  output                merged
);
  integer i;

  // 1: which old layers are still visible, and which are at least as near as the new one
  reg [K-1:0]    keep, ahead;
  reg [K-1:0]    again, darker;      // this one is a shadow, and so is the new one; the new one covers more
  reg [K*E-1:0] list1;
  reg [E-1:0]     item1;
  always @(posedge clk) begin
    for (i = 0; i < K; i = i + 1) begin
      keep[i]   <= old_list[i*E+38 +: 16] > solid_z;
      ahead[i]  <= old_list[i*E+38 +: 16] > solid_z && old_list[i*E+38 +: 16] >= item[53:38];
      again[i]  <= item[56] && old_list[i*E+56] && old_list[i*E+38 +: 16] > solid_z;
      darker[i] <= item[37:30] > old_list[i*E+30 +: 8];
    end
    list1 <= old_list; item1 <= item;
  end

  // 2: slide the new layer in, leaving K+1 places
  // (the list is sorted, so keep and ahead are both runs of ones from bit 0)
  reg [(K+1)*E-1:0] list2;
  reg                full2;
  wire [K:0] ahead_x = {1'b0, ahead}, keep_x = {1'b0, keep};
  always @(posedge clk) begin
    full2 <= keep[K-1] && again == 0;
    for (i = 0; i <= K; i = i + 1)
      list2[i*E +: E] <= ahead_x[i] ? list1[((i == K) ? 0 : i)*E +: E]
                         : (i == 0 || ahead_x[(i == 0) ? 0 : i-1]) ? item1
                         : keep_x[(i == 0) ? 0 : i-1] ? list1[((i == 0) ? 0 : i-1)*E +: E] : {E{1'b0}};
    if (again != 0) for (i = 0; i <= K; i = i + 1) begin
      list2[i*E +: E] <= keep_x[i] ? list1[((i == K) ? 0 : i)*E +: E] : {E{1'b0}};
      if (i < K && again[(i == K) ? 0 : i] && darker[(i == K) ? 0 : i]) list2[i*E+30 +: 8] <= item1[37:30];
    end
  end

  // 3: for each pair of neighbours, the depth between them and both added coverages,
  // and their product, which comes off again with glass
  reg [(K+1)*E-1:0] list3;
  reg                full3;
  reg [K*16-1:0]     gap;
  reg [K*9-1:0]      sum;
  reg [K*16-1:0]     product;
  reg [K-1:0]        glass, shadow;
  reg [K-1:0]        front;    // the nearer of the pair covers at least as much
  always @(posedge clk) begin
    list3 <= list2; full3 <= full2;
    for (i = 0; i < K; i = i + 1) begin
      gap[i*16 +: 16] <= list2[i*E+38 +: 16] - list2[(i+1)*E+38 +: 16];
      sum[i*9 +: 9]   <= {1'b0, list2[i*E+30 +: 8]} + {1'b0, list2[(i+1)*E+30 +: 8]};
      product[i*16 +: 16] <= {8'd0, list2[i*E+30 +: 8]} * {8'd0, list2[(i+1)*E+30 +: 8]};
      glass[i]        <= list2[i*E+54] || list2[(i+1)*E+54];
      shadow[i]       <= list2[i*E+56] || list2[(i+1)*E+56];
      front[i]        <= list2[i*E+30 +: 8] >= list2[(i+1)*E+30 +: 8];
    end
  end

  // 4: the closest pair, the farther one if two are equal
  reg [K-1:0]        at, best;       // one bit set
  reg [15:0]         least;
  reg [(K+1)*E-1:0] list4;
  reg                full4;
  reg [K*E-1:0]     pair;           // what each pair would become
  always @* begin
    best = {{(K-1){1'b0}}, 1'b1}; least = gap[15:0];
    for (i = 1; i < K; i = i + 1)
      if (gap[i*16 +: 16] <= least) begin
        best = {{(K-1){1'b0}}, 1'b1} << i; least = gap[i*16 +: 16];
      end
  end
  function [7:0] together(input [8:0] added, input [7:0] off);
    reg [8:0] c;
    begin c = added - {1'b0, off}; together = c[8] ? 8'd255 : c[7:0]; end
  endfunction
  always @(posedge clk) begin
    at <= best; list4 <= list3; full4 <= full3;
    for (i = 0; i < K; i = i + 1) begin
      pair[i*E +: 57] <= {shadow[i], front[i] ? list3[i*E+55] : list3[(i+1)*E+55], glass[i], list3[i*E+38 +: 16],
                           together(sum[i*9 +: 9], glass[i] ? product[i*16+8 +: 8] : 8'd0),
                           front[i] ? list3[i*E +: 30] : list3[(i+1)*E +: 30]};
      if (E > 57) pair[i*E+E-1] <= front[i] ? list3[i*E+E-1] : list3[(i+1)*E+E-1];
    end
  end

  // 5: layers before the pair stay, layers after it move up one. And the pair itself, if its color isn't that of either
  reg [K-1:0]     past;    // the pair is at a place before this one
  reg [K*E-1:0]   list5;
  reg             full5;
  reg [K-1:0]     at5;
  reg             mix, mix5;
  reg [29:0]      near, far, near5, far5;
  reg [7:0]       hides, hides5;             // the nearer one
  always @* begin
    past[0] = 1'b0;
    for (i = 1; i < K; i = i + 1) past[i] = past[i-1] | at[i-1];
    mix = 1'b0; near = 30'd0; far = 30'd0; hides = 8'd0;
    for (i = 0; i < K; i = i + 1) begin
      mix   = mix   | (at[i] && list4[i*E+55] && list4[(i+1)*E+55]);
      near  = near  | ({30{at[i]}} & list4[i*E +: 30]);
      far   = far   | ({30{at[i]}} & list4[(i+1)*E +: 30]);
      hides = hides | ({8{at[i]}} & list4[i*E+30 +: 8]);
    end
  end
  always @(posedge clk) begin
    full5 <= full4; at5 <= at; mix5 <= full4 && mix; near5 <= near; far5 <= far; hides5 <= hides;
    for (i = 0; i < K; i = i + 1)
      list5[i*E +: E] <= !full4 ? list4[i*E +: E] : at[i] ? pair[i*E +: E]
                            : past[i] ? list4[(i+1)*E +: E] : list4[i*E +: E];
  end

  // 6 to 8: what the nearer one lets through of the farther one's color
  // 9 to 11: both together. With squares that's about the root of both squares, as for light in pixel_pipe
  wire [8:0]      share6;
  wire [29:0]     near8, both11;
  wire [K*E-1:0]  list10;
  wire [K-1:0]    at10;
  wire            full10, mix10;
  reg             full11;
  share_of #(.LESS(1)) left_over (.clk(clk), .squares(squares), .amount(hides5), .share(share6));
  delay #(.DW(30), .N(3)) hold_near (.clk(clk), .d(near5), .q(near8));
  delay #(.DW(K*E+K+2), .N(5)) hold_list (.clk(clk), .d({list5, at5, full5, mix5}), .q({list10, at10, full10, mix10}));
  assign          merged = full11;
  genvar          g;
  generate
    for (g = 0; g < 3; g = g + 1) begin : g_color
      reg  [9:0]  far6, more9, more10;
      reg  [18:0] part7;
      reg  [18:0] part8;
      reg  [10:0] a9, b9, sum9, most10;
      wire [9:0]  a = near8[g*10 +: 10], b = part8[17:8];
      wire [10:0] any10 = !squares ? most10 : most10 > {1'b0, more10} ? most10 : {1'b0, more10};
      assign      both11[g*10 +: 10] = wide ? (any10[10] ? 10'd1023 : any10[9:0]) : any10[10:8] != 3'd0 ? 10'd255 : any10[9:0];
      always @(posedge clk) begin
        far6  <= far5[g*10 +: 10];
        part7 <= {9'd0, far6} * {10'd0, share6};
        part8 <= part7 + 19'd128;
        a9 <= {1'b0, a} - {4'd0, a[9:3]} + {2'd0, b[9:1]}; b9 <= {1'b0, b} - {4'd0, b[9:3]} + {2'd0, a[9:1]};
        sum9 <= {1'b0, a} + {1'b0, b}; more9 <= a > b ? a : b;
        most10 <= !squares ? sum9 : a9 > b9 ? a9 : b9; more10 <= more9;
      end
    end
  endgenerate
  always @(posedge clk) begin
    full11 <= full10; new_list <= list10;
    for (i = 0; i < K; i = i + 1) if (mix10 && at10[i]) new_list[i*E +: 30] <= both11;
  end
endmodule
