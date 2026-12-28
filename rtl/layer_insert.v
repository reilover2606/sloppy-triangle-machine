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
// A shadow is glass that a pixel has only once. If one is there already, a new one isn't put in:
// the one that's there only gets the larger of the two coverages.
//
// Takes a new fragment every clock and answers 5 clocks later.
// Layer format: {shadow, glass, depth[15:0], coverage[7:0], r, g, b of 10 bits}. Coverage 0 means empty.
// With E = 57 there's one more bit on top, that goes with the color: it's a ticket for one. See recipe_desk
module layer_insert #(parameter K = 2, parameter E = 56) (
  input                 clk,
  input  [K*E-1:0]     old_list,
  input  [15:0]         solid_z,
  input  [E-1:0]         item,
  output reg [K*E-1:0] new_list,
  output reg            merged
);
  integer i;

  // 1: which old layers are still visible, and which are at least as near as the new one
  reg [K-1:0]    keep, ahead;
  reg [K-1:0]    again, darker;      // this one is a shadow, and so is the new one; the new one covers more
  reg [K*E-1:0] list1;
  reg [E-1:0]     item1;
  always @(posedge clk) begin
    for (i = 0; i < K; i = i + 1) begin
      keep[i]  <= old_list[i*E+30 +: 8] != 0 && old_list[i*E+38 +: 16] > solid_z;
      ahead[i] <= old_list[i*E+30 +: 8] != 0 && old_list[i*E+38 +: 16] > solid_z
                  && old_list[i*E+38 +: 16] >= item[53:38];
    end
    for (i = 0; i < K; i = i + 1) begin
      again[i]  <= item[55] && old_list[i*E+55] && old_list[i*E+30 +: 8] != 0 && old_list[i*E+38 +: 16] > solid_z;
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
      shadow[i]       <= list2[i*E+55] || list2[(i+1)*E+55];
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
      pair[i*E +: 56] <= {shadow[i], glass[i], list3[i*E+38 +: 16], together(sum[i*9 +: 9], glass[i] ? product[i*16+8 +: 8] : 8'd0),
                           front[i] ? list3[i*E +: 30] : list3[(i+1)*E +: 30]};
      if (E > 56) pair[i*E+E-1] <= front[i] ? list3[i*E+E-1] : list3[(i+1)*E+E-1];
    end
  end

  // 5: layers before the pair stay, layers after it move up one
  reg [K-1:0] past;    // the pair is at a place before this one
  always @* begin
    past[0] = 1'b0;
    for (i = 1; i < K; i = i + 1) past[i] = past[i-1] | at[i-1];
  end
  always @(posedge clk) begin
    merged <= full4;
    for (i = 0; i < K; i = i + 1)
      new_list[i*E +: E] <= !full4 ? list4[i*E +: E] : at[i] ? pair[i*E +: E]
                            : past[i] ? list4[(i+1)*E +: E] : list4[i*E +: E];
  end
endmodule
