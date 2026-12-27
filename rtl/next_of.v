// Whose turn it is: the first after the last one's that wants it, going around. Both halves are looked through at the same time, so it's quick.
module next_of #(parameter N = 8, parameter W = 3) (
  input      [N-1:0] wants,
  input      [W-1:0] last,
  output reg [W-1:0] turn,
  output             any
);
  integer i;
  reg  [N-1:0] later;
  reg  [W-1:0] first, next;
  assign any = wants != {N{1'b0}};
  always @* begin
    for (i = 0; i < N; i = i + 1) later[i] = wants[i] && last < i[W-1:0];
    first = {W{1'b0}}; next = {W{1'b0}};
    for (i = N - 1; i >= 0; i = i - 1) begin if (wants[i]) first = i[W-1:0]; if (later[i]) next = i[W-1:0]; end
    turn = later != {N{1'b0}} ? next : first;
  end
endmodule
