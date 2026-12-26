// Reads the finished picture out, one pixel after another, blending any layers
// front to back over the solid surface, and clears the memory as it goes.
//
// out_rgb is the machine's own light. out_back is how much of the background
// shows through, from 0 to 256.
module scan_out #(parameter AW = 17, parameter DEPTH = 86400, parameter K = 8) (
  input                clk, reset, start,
  output reg           busy,
  output               re,
  output [AW-1:0]      raddr,
  input  [39:0]        solid_q,
  input  [K*48-1:0]    layers_q,
  output               we,
  output [AW-1:0]      waddr,
  output               out_valid,
  output [AW-1:0]      out_addr,
  output [23:0]        out_rgb,
  output [8:0]         out_back,
  output               done
);
  reg             primed;    // the memory outputs belong to addr
  reg [AW-1:0]    addr;
  reg [K-1:0]     used;      // layers already blended
  reg [8:0]       left;
  reg [15:0]      r, g, b;

  // the nearest layer not blended yet
  reg [47:0] item;
  integer i;
  always @* begin
    item = 48'd0;
    for (i = K-1; i >= 0; i = i - 1) if (!used[i]) item = layers_q[i*48 +: 48];
  end
  wire more = item[31:24] != 0 && item[47:32] > solid_q[39:24] && left != 0;
  wire [8:0] take = {1'b0, item[31:24]} > left ? left : {1'b0, item[31:24]};

  wire finish = busy && primed && !more;
  wire last   = addr == DEPTH[AW-1:0] - 1'b1;
  assign re        = busy;
  assign raddr     = finish ? addr + 1'b1 : addr;
  assign we        = finish;
  assign waddr     = addr;
  assign out_valid = finish;
  assign out_addr  = addr;
  assign done      = finish && last;

  wire solid = solid_q[39:24] != 0;
  wire [8:0]  s  = solid ? left : 9'd0;
  wire [16:0] fr = {1'b0, r} + {8'd0, s} * {9'd0, solid_q[23:16]};
  wire [16:0] fg = {1'b0, g} + {8'd0, s} * {9'd0, solid_q[15:8]};
  wire [16:0] fb = {1'b0, b} + {8'd0, s} * {9'd0, solid_q[7:0]};
  assign out_rgb  = {fr[15:8], fg[15:8], fb[15:8]};
  assign out_back = solid ? 9'd0 : left;

  always @(posedge clk)
    if (reset) begin
      busy <= 1'b0; primed <= 1'b0; addr <= 0;
      used <= 0; left <= 9'd256; r <= 0; g <= 0; b <= 0;
    end else if (start) begin
      busy <= 1'b1; primed <= 1'b0; addr <= 0;
      used <= 0; left <= 9'd256; r <= 0; g <= 0; b <= 0;
    end else if (busy) begin
      primed <= 1'b1;
      if (finish) begin
        addr <= addr + 1'b1;
        used <= 0; left <= 9'd256; r <= 0; g <= 0; b <= 0;
        if (last) busy <= 1'b0;
      end else if (primed) begin
        used <= {used[K-2:0], 1'b1};
        left <= left - take;
        r <= r + {7'd0, take} * {8'd0, item[23:16]};
        g <= g + {7'd0, take} * {8'd0, item[15:8]};
        b <= b + {7'd0, take} * {8'd0, item[7:0]};
      end
    end
endmodule
