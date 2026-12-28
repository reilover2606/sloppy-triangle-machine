// Finds a see-through pixel's place among those that are there already, nearest first. Layers behind the solid surface go.
//
// There is room for two. With a third, the two that are closest in depth must become one: near and far, and the other one stays. That takes
// multipliers, which all pixels share: see square_writer. A shadow is there only once. A new one only makes the old one darker, if it is.
module layer_place #(parameter L = 49) (
  input                clk, step,
  input      [2*L-1:0] old,            // {farther, nearer}, each {shadow, depth, hides, rgb}
  input      [15:0]    solid,
  input      [L-1:0]   item,
  output reg [2*L-1:0] list,           // 3 steps later. If it's full, without the pair
  output               full_soon,      // full, a step earlier
  output reg           full,
  output reg           far_pair,       // the pair goes to the farther place. Otherwise to the nearer
  output reg [L-1:0]   near, far
);
  integer i;
  reg  [1:0]     keep, ahead, again, darker;
  reg  [2*L-1:0] old1;
  reg  [L-1:0]   item1;
  reg  [L-1:0]   a2, b2, c2;
  reg            full2;
  wire [15:0]    gap_near = a2[32 +: 16] - b2[32 +: 16], gap_far = b2[32 +: 16] - c2[32 +: 16];
  wire           pick = gap_far <= gap_near;
  wire [L-1:0]   o0 = old1[0 +: L], o1 = old1[L +: L];
  assign         full_soon = full2;
  function [L-1:0] dark(input [L-1:0] o, input more, input [7:0] hides);
    dark = {o[L-1:32], more ? hides : o[31:24], o[23:0]};
  endfunction
  always @(posedge clk) if (step) begin
    for (i = 0; i < 2; i = i + 1) begin
      keep[i]   <= old[i*L+32 +: 16] > solid;
      ahead[i]  <= old[i*L+32 +: 16] > solid && old[i*L+32 +: 16] >= item[32 +: 16];
      again[i]  <= item[L-1] && old[i*L+L-1] && old[i*L+32 +: 16] > solid;
      darker[i] <= item[31:24] > old[i*L+24 +: 8];
    end
    old1 <= old; item1 <= item;
    // ahead and keep are both runs of ones from bit 0, because the list is sorted
    full2 <= keep[1] && again == 2'd0;
    if (again != 2'd0) begin
      a2 <= keep[0] ? dark(o0, again[0] && darker[0], item1[31:24]) : {L{1'b0}};
      b2 <= keep[1] ? dark(o1, again[1] && darker[1], item1[31:24]) : {L{1'b0}};
      c2 <= {L{1'b0}};
    end else begin
      a2 <= ahead[0] ? o0 : item1;
      b2 <= ahead[1] ? o1 : ahead[0] ? item1 : keep[0] ? o0 : {L{1'b0}};
      c2 <= ahead[1] ? item1 : keep[1] ? o1 : {L{1'b0}};
    end
    full <= full2; far_pair <= pick;
    near <= pick ? b2 : a2; far <= pick ? c2 : b2;
    list <= !full2 ? {b2, a2} : pick ? {{L{1'b0}}, a2} : {c2, {L{1'b0}}};
  end
endmodule
