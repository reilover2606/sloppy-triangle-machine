// Puts one see-through fragment into a pixel's list of layers, nearest first.
// Layers already hidden behind the solid surface are thrown away. When the list
// is full the farthest layer is lost, and dropped goes high.
// Layer format: {depth[15:0], coverage[7:0], r, g, b}. Coverage 0 means empty.
module layer_insert #(parameter K = 8) (
  input  [K*48-1:0]     old_list,
  input  [15:0]         solid_z,
  input  [47:0]         item,
  output reg [K*48-1:0] new_list,
  output                dropped
);
  wire [K-1:0] keep;   // still visible
  wire [K-1:0] ahead;  // and at least as near as the new item
  genvar g;
  generate
    for (g = 0; g < K; g = g + 1) begin : g_cmp
      wire [47:0] l = old_list[g*48 +: 48];
      assign keep[g]  = l[31:24] != 0 && l[47:32] > solid_z;
      assign ahead[g] = keep[g] && l[47:32] >= item[47:32];
    end
  endgenerate
  // the list is sorted, so keep and ahead are both runs of ones from bit 0
  assign dropped = keep[K-1];
  integer i;
  always @* begin
    new_list = {(K*48){1'b0}};
    for (i = 0; i < K; i = i + 1)
      if (ahead[i])
        new_list[i*48 +: 48] = old_list[i*48 +: 48];
      else if (i == 0 || ahead[(i == 0) ? 0 : i-1])
        new_list[i*48 +: 48] = item;
      else if (keep[(i == 0) ? 0 : i-1])
        new_list[i*48 +: 48] = old_list[((i == 0) ? 0 : i-1)*48 +: 48];
  end
endmodule
