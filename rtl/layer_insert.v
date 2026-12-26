// Puts one see-through fragment into a pixel's list of layers, nearest first.
// Layers already hidden behind the solid surface are thrown away.
//
// When that leaves one layer too many, the two closest in depth become one. It
// keeps the nearer depth, both coverages added up, and the color of whichever
// covered more. Nothing is lost that would let the background show through.
//
// Takes a new fragment every clock and answers 5 clocks later.
// Layer format: {depth[15:0], coverage[7:0], r, g, b}. Coverage 0 means empty.
module layer_insert #(parameter K = 2) (
  input                 clk,
  input  [K*48-1:0]     old_list,
  input  [15:0]         solid_z,
  input  [47:0]         item,
  output reg [K*48-1:0] new_list,
  output reg            merged
);
  integer i;

  // 1: which old layers are still visible, and which are at least as near as the new one
  reg [K-1:0]    keep, ahead;
  reg [K*48-1:0] list1;
  reg [47:0]     item1;
  always @(posedge clk) begin
    for (i = 0; i < K; i = i + 1) begin
      keep[i]  <= old_list[i*48+24 +: 8] != 0 && old_list[i*48+32 +: 16] > solid_z;
      ahead[i] <= old_list[i*48+24 +: 8] != 0 && old_list[i*48+32 +: 16] > solid_z
                  && old_list[i*48+32 +: 16] >= item[47:32];
    end
    list1 <= old_list; item1 <= item;
  end

  // 2: slide the new layer in, leaving K+1 places
  // (the list is sorted, so keep and ahead are both runs of ones from bit 0)
  reg [(K+1)*48-1:0] list2;
  reg                full2;
  wire [K:0] ahead_x = {1'b0, ahead}, keep_x = {1'b0, keep};
  always @(posedge clk) begin
    full2 <= keep[K-1];
    for (i = 0; i <= K; i = i + 1)
      list2[i*48 +: 48] <= ahead_x[i] ? list1[((i == K) ? 0 : i)*48 +: 48]
                         : (i == 0 || ahead_x[(i == 0) ? 0 : i-1]) ? item1
                         : keep_x[(i == 0) ? 0 : i-1] ? list1[((i == 0) ? 0 : i-1)*48 +: 48] : 48'd0;
  end

  // 3: for each pair of neighbours, the depth between them and both added coverages
  reg [(K+1)*48-1:0] list3;
  reg                full3;
  reg [K*16-1:0]     gap;
  reg [K*9-1:0]      sum;
  reg [K-1:0]        front;    // the nearer of the pair covers at least as much
  always @(posedge clk) begin
    list3 <= list2; full3 <= full2;
    for (i = 0; i < K; i = i + 1) begin
      gap[i*16 +: 16] <= list2[i*48+32 +: 16] - list2[(i+1)*48+32 +: 16];
      sum[i*9 +: 9]   <= {1'b0, list2[i*48+24 +: 8]} + {1'b0, list2[(i+1)*48+24 +: 8]};
      front[i]        <= list2[i*48+24 +: 8] >= list2[(i+1)*48+24 +: 8];
    end
  end

  // 4: the closest pair, the farther one if two are equal
  reg [K-1:0]        at, best;       // one bit set
  reg [15:0]         least;
  reg [(K+1)*48-1:0] list4;
  reg                full4;
  reg [K*48-1:0]     pair;           // what each pair would become
  always @* begin
    best = {{(K-1){1'b0}}, 1'b1}; least = gap[15:0];
    for (i = 1; i < K; i = i + 1)
      if (gap[i*16 +: 16] <= least) begin
        best = {{(K-1){1'b0}}, 1'b1} << i; least = gap[i*16 +: 16];
      end
  end
  always @(posedge clk) begin
    at <= best; list4 <= list3; full4 <= full3;
    for (i = 0; i < K; i = i + 1)
      pair[i*48 +: 48] <= {list3[i*48+32 +: 16], sum[i*9+8] ? 8'd255 : sum[i*9 +: 8],
                           front[i] ? list3[i*48 +: 24] : list3[(i+1)*48 +: 24]};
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
      new_list[i*48 +: 48] <= !full4 ? list4[i*48 +: 48] : at[i] ? pair[i*48 +: 48]
                            : past[i] ? list4[(i+1)*48 +: 48] : list4[i*48 +: 48];
  end
endmodule
