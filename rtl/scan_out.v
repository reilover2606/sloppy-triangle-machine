// Reads the finished picture out, one pixel per clock, blending any layers front
// to back over the solid surface, and clears the memory as it goes.
//
// out_rgb is the machine's own light. out_back is how much of the background
// shows through, from 0 to 256.
module scan_out #(
  parameter WIDTH = 360, parameter HEIGHT = 240, parameter K = 2,
  parameter PIPES = 1, parameter STRIDE = 360,       // see sloppy_machine
  parameter AW = 17, parameter BAW = 17,
  parameter MEM = 4                 // clocks from raddr to solid_q and layers_q
) (
  input                clk, reset, start,
  input                hold,       // pause; pixels already on their way still come out
  output reg           busy,
  output [BAW-1:0]     raddr,      // the same for every memory
  input  [PIPES*40-1:0]   solid_q,
  input  [PIPES*K*48-1:0] layers_q,
  output reg           we,
  output reg [PIPES-1:0] bank,
  output reg [BAW-1:0] waddr,
  output               out_valid,
  output [AW-1:0]      out_addr,
  output [23:0]        out_rgb,
  output [8:0]         out_back,
  output               done
);
  // clocks: memory, compare, 2 per layer, add, multiply, add
  localparam WAIT = MEM + 1 + 2*K + 3;
  localparam [31:0] LAST = WIDTH*HEIGHT - 1, STEP = STRIDE, X_LAST = WIDTH - 1;
  reg  [AW-1:0]  at;                // the pixel, counted along the rows
  reg  [9:0]     x;
  reg  [3:0]     y;                 // just the low bits
  reg  [BAW-1:0] row;               // where its row starts
  wire [9:0]     x_here = PIPES == 2 ? {1'b0, x[9:4], x[2:0]} : x;
  wire           which = PIPES == 2 && (x[3] ^ y[3]);
  assign raddr = row + {{(BAW > 10 ? BAW-10 : 1){1'b0}}, x_here};
  reg            reading;
  reg [WAIT:1]   v, is_last;
  wire           read = reading && !hold;
  always @(posedge clk) begin
    v     <= reset ? {WAIT{1'b0}} : {v[WAIT-1:1], read};
    is_last <= {is_last[WAIT-1:1], at == LAST[AW-1:0]};
    we    <= !reset && read;       // a pixel is cleared the clock after it's read
    waddr <= raddr; bank <= {{(PIPES-1){1'b0}}, 1'b1} << which;
    if (reset) begin
      busy <= 1'b0; reading <= 1'b0; at <= 0; x <= 10'd0; y <= 4'd0; row <= 0;
    end else if (start) begin
      busy <= 1'b1; reading <= 1'b1; at <= 0; x <= 10'd0; y <= 4'd0; row <= 0;
    end else begin
      if (read) begin
        at <= at + 1'b1;
        x <= x == X_LAST[9:0] ? 10'd0 : x + 10'd1;
        if (x == X_LAST[9:0]) begin y <= y + 4'd1; row <= row + STEP[BAW-1:0]; end
        if (at == LAST[AW-1:0]) reading <= 1'b0;
      end
      if (done) busy <= 1'b0;
    end
  end

  wire            from;             // which memory the pixel came from
  delay #(.DW(1), .N(MEM)) hold_which (.clk(clk), .d(which), .q(from));
  wire [39:0]     solid_here = solid_q[from*40 +: 40];
  wire [K*48-1:0] layers_here = layers_q[from*K*48 +: K*48];

  // Hidden layers can't be shown, and neither can empty places.
  reg [K-1:0]    shown;
  reg [K*32-1:0] list;             // {coverage, rgb}
  reg [24:0]     solid;            // {is there one, rgb}
  integer i;
  always @(posedge clk) begin
    for (i = 0; i < K; i = i + 1) begin
      shown[i] <= layers_here[i*48+24 +: 8] != 0 && layers_here[i*48+32 +: 16] > solid_here[39:24];
      list[i*32 +: 32] <= layers_here[i*48 +: 32];
    end
    solid <= {solid_here[39:24] != 0, solid_here[23:0]};
  end

  // one step per layer, nearest first; farther layers wait for their turn
  wire [8:0]  left [0:K];
  wire [50:0] sum [0:K];
  wire [50:0] more [0:K];
  assign left[0] = 9'd256;
  assign sum[0]  = 51'd0;
  assign more[0] = 51'd0;
  genvar g;
  generate
    for (g = 0; g < K; g = g + 1) begin : g_layer
      wire [32:0] mine;
      if (g == 0) begin : g_now assign mine = {shown[0], list[31:0]}; end
      else begin : g_wait delay #(.DW(33), .N(2*g)) turn (.clk(clk), .d({shown[g], list[g*32 +: 32]}), .q(mine)); end
      blend_layer step (
        .clk(clk), .shown(mine[32]), .amount(mine[31:24]), .rgb(mine[23:0]),
        .left_in(left[g]), .sum_in(sum[g]), .more_in(more[g]),
        .left_out(left[g+1]), .sum_out(sum[g+1]), .more_out(more[g+1]));
    end
  endgenerate

  // the solid surface fills whatever is left
  wire [24:0] under;
  delay #(.DW(25), .N(2*K)) turn_solid (.clk(clk), .d(solid), .q(under));
  reg  [8:0]  fill1, back1, back2, back3;
  reg  [23:0] rgb1;
  reg  [50:0] sum1, sum2, more2, sum3;
  always @(posedge clk) begin
    fill1 <= under[24] ? left[K] : 9'd0;
    back1 <= under[24] ? 9'd0 : left[K];
    rgb1  <= under[23:0];
    back2 <= back1; back3 <= back2; sum2 <= sum1;
    for (i = 0; i < 3; i = i + 1) begin
      sum1[i*17 +: 17]  <= sum[K][i*17 +: 17] + more[K][i*17 +: 17];
      more2[i*17 +: 17] <= {8'd0, fill1} * {9'd0, rgb1[i*8 +: 8]};
      sum3[i*17 +: 17]  <= sum2[i*17 +: 17] + more2[i*17 +: 17];
    end
  end
  assign out_rgb   = {sum3[34+8 +: 8], sum3[17+8 +: 8], sum3[8 +: 8]};
  assign out_back  = back3;
  assign out_valid = v[WAIT];
  delay #(.DW(AW), .N(WAIT)) hold_addr (.clk(clk), .d(at), .q(out_addr));
  assign done = out_valid && is_last[WAIT];
endmodule
