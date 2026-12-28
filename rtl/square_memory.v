// One pixel line's half of two pictures of 64x64: one that's being drawn, and one that comes out. A place has the 2x2 pixels of a square, which are
// written each by itself and read together. That makes it 512 places deep, just what the chip's memory blocks have when they're widest.
//
// Reading takes 2 clocks. A layer is {shadow, depth, how much it hides, rgb}, nearest first. Depth 0: nothing's there.
module square_memory #(parameter L = 49) (
  input               clk,
  input               front,           // which of them is being drawn
  // drawing
  input               step,            // reading goes on
  input  [8:0]        raddr,
  output [63:0]       depths,
  output [8*L-1:0]    layers,
  input  [3:0]        solid_we,
  input  [8:0]        solid_addr,
  input  [63:0]       solid_z,
  input  [95:0]       solid_rgb,
  input  [3:0]        layers_we,
  input  [8:0]        layers_addr,
  input  [8*L-1:0]    layers_d,
  // coming out
  input               out_wipe,        // makes a place empty
  input  [8:0]        out_waddr, out_raddr,
  output [63:0]       out_depths,
  output [95:0]       out_rgb,
  output [8*L-1:0]    out_layers
);
  wire [63:0]    z [0:1];
  wire [95:0]    c [0:1];
  wire [8*L-1:0] l [0:1];
  assign depths = z[front], layers = l[front], out_depths = z[!front], out_rgb = c[!front], out_layers = l[!front];
  genvar h, k;
  generate
    for (h = 0; h < 2; h = h + 1) begin : g_picture
      wire       drawing = front == h[0];
      wire       go = !drawing || step;
      wire [8:0] from = drawing ? raddr : out_raddr;
      for (k = 0; k < 4; k = k + 1) begin : g_pixel
        reg  [15:0]    z_mem [0:511];
        reg  [23:0]    c_mem [0:511];
        reg  [2*L-1:0] l_mem [0:511];
        reg  [15:0]    z1, z2;
        reg  [23:0]    c1, c2;
        reg  [2*L-1:0] l1, l2;
        always @(posedge clk) begin
          if (drawing ? solid_we[k] : out_wipe) z_mem[drawing ? solid_addr : out_waddr] <= drawing ? solid_z[k*16 +: 16] : 16'd0;
          if (solid_we[k] && drawing) c_mem[solid_addr] <= solid_rgb[k*24 +: 24];
          if (drawing ? layers_we[k] : out_wipe) l_mem[drawing ? layers_addr : out_waddr] <= drawing ? layers_d[k*2*L +: 2*L] : {(2*L){1'b0}};
          if (go) begin z1 <= z_mem[from]; z2 <= z1; c1 <= c_mem[from]; c2 <= c1; l1 <= l_mem[from]; l2 <= l1; end
        end
        assign z[h][k*16 +: 16] = z2;
        assign c[h][k*24 +: 24] = c2;
        assign l[h][k*2*L +: 2*L] = l2;
      end
    end
  endgenerate
endmodule
