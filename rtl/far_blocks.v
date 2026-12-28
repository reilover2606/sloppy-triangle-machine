// How far away the farthest solid thing is in each block of 8x8 pixels, for the 32 blocks of one pixel line. Nothing of a triangle that's behind
// that can show, so then the block needs no visits.
//
// It keeps the farthest of every 2x2 square, and works out a block's again whenever one of its squares changes. So it's a few clocks late, which
// is no harm: solid things only get nearer, and an older answer only hides less. For the same reason it does with the upper BITS bits.
module far_blocks #(parameter BITS = 12) (
  input                 clk, reset,
  input                 fresh,         // a picture begins, with nothing in it. The first square may come 34 clocks later
  input                 we,
  input      [8:0]      waddr,         // {block, square}
  input      [BITS-1:0] far,           // of that square
  input      [4:0]      raddr,
  output     [BITS-1:0] rdata          // right away
);
  reg         wiping;
  reg  [4:0]  wipe;
  reg         v1, v2, v3;
  reg  [4:0]  block1, block2, block3;
  wire [BITS*16-1:0] all1;
  reg  [BITS*4-1:0]  four2;
  reg  [BITS-1:0]    one3;
  reg  [BITS-1:0]    blocks [0:31];
  assign rdata = blocks[raddr];
  function [BITS-1:0] low2(input [BITS-1:0] a, input [BITS-1:0] b);
    low2 = a < b ? a : b;
  endfunction
  function [BITS-1:0] low4(input [BITS*4-1:0] all);
    low4 = low2(low2(all[0 +: BITS], all[BITS +: BITS]), low2(all[BITS*2 +: BITS], all[BITS*3 +: BITS]));
  endfunction
  genvar g;
  generate
    for (g = 0; g < 16; g = g + 1) begin : g_square
      reg [BITS-1:0] mem [0:31];
      always @(posedge clk) if (wiping || (we && waddr[3:0] == g[3:0])) mem[wiping ? wipe : waddr[8:4]] <= wiping ? {BITS{1'b0}} : far;
      assign all1[g*BITS +: BITS] = mem[block1];
    end
  endgenerate
  integer i;
  always @(posedge clk) begin
    v1 <= we; block1 <= waddr[8:4];
    v2 <= v1; block2 <= block1; for (i = 0; i < 4; i = i + 1) four2[i*BITS +: BITS] <= low4(all1[i*4*BITS +: 4*BITS]);
    v3 <= v2; block3 <= block2; one3 <= low4(four2);
    if (wiping || v3) blocks[wiping ? wipe : block3] <= wiping ? {BITS{1'b0}} : one3;
    wipe <= fresh || reset ? 5'd0 : wipe + 5'd1;
    wiping <= fresh || reset || (wiping && wipe != 5'd31);
  end
endmodule
