// Reads the finished picture out, blends each pixel's layers, and clears the memory as
// it goes. With one pipe that's a pixel per clock.
//
// With two pipes, a place in their memories holds pixels 8 apart: one in an even tile
// of the row and one in the odd tile after it. Both come out at once, on two lanes: the
// even tiles' pixels on the first, the odd tiles' on the second. When the picture
// ends with an even tile, the second lane has nothing there.
module scan_out #(
  parameter WIDTH = 360, parameter HEIGHT = 240, parameter K = 2,
  parameter PIPES = 1, parameter STRIDE = 360, parameter BAW = 17,   // see sloppy_machine
  parameter MEM = 4                 // clocks from raddr to solid_q and layers_q
) (
  input                clk, reset, start,
  input                hold,       // pause; pixels already on their way still come out
  output reg           busy,
  output reg [BAW-1:0] raddr,      // the same for both pipes' memories
  input  [PIPES*40-1:0]   solid_q,
  input  [PIPES*K*48-1:0] layers_q,
  output reg           we,
  output reg [BAW-1:0] waddr,
  output [PIPES-1:0]   out_valid,
  output [PIPES*20-1:0] out_addr,  // y * WIDTH + x
  output [PIPES*24-1:0] out_rgb,
  output [PIPES*9-1:0] out_back,
  output               done
);
  // clocks: memory, compare, 2 per layer, add, multiply, add
  localparam WAIT = MEM + 1 + 2*K + 3;
  localparam [31:0] LAST = STRIDE*HEIGHT - 1, X_LAST = STRIDE - 1, W32 = WIDTH;
  reg            reading;
  reg [WAIT:1]   v, is_last;
  reg [9:0]      x;                 // in one pipe's memory
  reg [3:0]      y;                 // just the low bits
  reg [19:0]     line;              // where the row starts in the picture
  wire           read = reading && !hold;
  always @(posedge clk) begin
    v     <= reset ? {WAIT{1'b0}} : {v[WAIT-1:1], read};
    is_last <= {is_last[WAIT-1:1], raddr == LAST[BAW-1:0]};
    we    <= !reset && read;       // a pixel is cleared the clock after it's read
    waddr <= raddr;
    if (reset || start) begin
      busy <= !reset; reading <= !reset; raddr <= 0; x <= 10'd0; y <= 4'd0; line <= 20'd0;
    end else begin
      if (read) begin
        raddr <= raddr + 1'b1;
        x <= x == X_LAST[9:0] ? 10'd0 : x + 10'd1;
        if (x == X_LAST[9:0]) begin y <= y + 4'd1; line <= line + W32[19:0]; end
        if (raddr == LAST[BAW-1:0]) reading <= 1'b0;
      end
      if (done) busy <= 1'b0;
    end
  end
  assign done = v[WAIT] && is_last[WAIT];

  genvar g;
  generate
    for (g = 0; g < PIPES; g = g + 1) begin : g_lane
      wire [10:0]     column = PIPES == 2 ? {x[9:3], g[0], x[2:0]} : {1'b0, x};
      wire            there;
      wire            from;        // whose memory this lane's pixel is in
      delay #(.DW(21), .N(WAIT)) hold_addr (.clk(clk), .d({column < W32[10:0], line + {9'd0, column}}), .q({there, out_addr[g*20 +: 20]}));
      delay #(.DW(1), .N(MEM)) hold_from (.clk(clk), .d(PIPES == 2 && (g[0] ^ y[3])), .q(from));
      assign out_valid[g] = v[WAIT] && there;
      pixel_blend #(.K(K)) blend (
        .clk(clk), .solid_in(solid_q[from*40 +: 40]), .layers(layers_q[from*K*48 +: K*48]),
        .out_rgb(out_rgb[g*24 +: 24]), .out_back(out_back[g*9 +: 9]));
    end
  endgenerate
endmodule
