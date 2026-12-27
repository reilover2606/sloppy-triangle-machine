// Counts how many of four pixels are in shadow: a pixel, the ones to its left and above it, and the one
// left of that. shadow_place had each look to another side, so this makes the edges soft. Pixels the sun
// can't shine on anyway count as the pixel itself.
//
// Pixels come square by square, in the order scan_out reads them. Like in ink_lines, what the next
// square needs is kept, and the second lane has to wait for the first lane's next 8.
module shadow_blur #(parameter WIDTH = 64, parameter HEIGHT = 64, parameter STRIDE = 64, parameter PIPES = 1) (
  input                   clk, reset,
  input                   start,          // a square begins
  input      [9:0]        x_first, y_first,
  input                   in_valid,       // for all lanes at once
  output                  in_ready,
  input      [PIPES*2-1:0] in,            // {known, dark}
  output                  out_valid,
  input                   out_ready,
  output     [PIPES*3-1:0] out            // 0 to 4
);
  localparam [31:0] X_LAST = STRIDE - 1, Y_LAST = HEIGHT - 1;
  wire       hold;
  reg  [9:0] x0, y0, x, y;                // x in one pipe's memory
  reg        taking;
  reg  [3:0] pushing;                     // steps after the last pixel
  assign     in_ready = taking && !hold;
  wire       real_step = in_valid && in_ready, step = real_step || (pushing != 4'd0 && !hold);
  wire       last_x = x == X_LAST[9:0];
  wire [10:0] column = PIPES == 2 ? {x[9:3], 1'b0, x[2:0]} : {1'b0, x};
  wire [9:0] ax = x0 + column[9:0], ay = y0 + y;
  always @(posedge clk) begin
    if (reset) begin taking <= 1'b0; pushing <= 4'd0; x <= 10'd0; y <= 10'd0; end
    else if (start) begin taking <= 1'b1; pushing <= 4'd0; x <= 10'd0; y <= 10'd0; x0 <= x_first; y0 <= y_first; end
    else if (real_step) begin
      x <= last_x ? 10'd0 : x + 10'd1;
      if (last_x) y <= y + 10'd1;
      if (last_x && y == Y_LAST[9:0]) begin taking <= 1'b0; pushing <= PIPES == 2 ? 4'd8 : 4'd0; end
    end else if (step) pushing <= pushing - 4'd1;
  end

  // 1: with the one above
  localparam LOG = PIPES == 2 ? 9 : 10;
  wire [LOG-1:0] at;
  reg  [LOG-1:0] at1;
  reg            v1, real1, top1;
  reg  [PIPES*2-1:0] now1;
  wire [PIPES*4-1:0] both1;               // {above, this one}
  genvar g;
  generate
    if (PIPES == 2) begin : g_half assign at = {ax[9:4], ax[2:0]}; end else begin : g_all assign at = ax; end
    for (g = 0; g < PIPES; g = g + 1) begin : g_above
      reg [1:0] above [0:(1<<LOG)-1];
      reg [1:0] above1;
      always @(posedge clk) begin
        if (step) above1 <= above[at];
        if (v1 && real1) above[at1] <= now1[g*2 +: 2];
      end
      assign both1[g*4 +: 4] = {top1 ? 2'd0 : above1, now1[g*2 +: 2]};
    end
  endgenerate
  always @(posedge clk) begin
    v1 <= !reset && step;
    if (step) begin at1 <= at; real1 <= real_step; top1 <= ay == 10'd0; now1 <= in; end
  end

  // 2: the ones that came 8 steps before, or just these
  wire [PIPES*4-1:0] b;
  reg                b_step;
  reg                b_ok;
  reg  [3:0]         filled;
  reg  [3:0]         early1, early2;      // the first lane's last two, before the wait
  generate
    if (PIPES == 2) begin : g_ring
      pixel_ring #(.DW(8)) ring (.clk(clk), .push(v1), .d(both1), .q(b));
    end else begin : g_none
      reg [3:0] q;
      always @(posedge clk) if (v1) q <= both1;
      assign b = q;
    end
  endgenerate
  always @(posedge clk) begin
    b_step <= !reset && v1;
    if (v1) begin early1 <= both1[3:0]; early2 <= early1; end
    if (reset || start) begin filled <= 4'd0; b_ok <= 1'b0; end
    else if (v1) begin b_ok <= PIPES == 1 || filled[3]; if (!filled[3]) filled <= filled + 4'd1; end
  end
  // which these are
  reg  [9:0] bx, by;
  reg        b_first;                     // the picture's first tile
  wire       go = b_step && b_ok;
  always @(posedge clk)
    if (reset || start) begin bx <= 10'd0; by <= 10'd0; end
    else if (go) begin bx <= bx == X_LAST[9:0] ? 10'd0 : bx + 10'd1; if (bx == X_LAST[9:0]) by <= by + 10'd1; end
  always @(posedge clk) b_first <= x0 == 10'd0;

  // 3: with the ones to their left
  reg  [3:0] left [0:PIPES-1];            // each lane's last
  reg  [3:0] edges [0:63];                // the last column of the square before
  wire [3:0] edge_q = edges[by[5:0]];
  reg        go3, go4;
  reg  [PIPES*8-1:0] all3;
  reg  [PIPES*3-1:0] sum4;
  integer    i;
  localparam [31:0] W32 = WIDTH;
  wire [10:0] b_column = PIPES == 2 ? {bx[9:3], 1'b0, bx[2:0]} : {1'b0, bx};
  wire       square_end = b_column + (PIPES == 2 ? 11'd8 : 11'd0) == W32[10:0] - 11'd1;
  function [2:0] dark(input [7:0] a);     // four of {known, dark}, the pixel itself lowest
    dark = {2'd0, a[1] && a[0]} + {2'd0, a[1] && (a[3] ? a[2] : a[0])} + {2'd0, a[1] && (a[5] ? a[4] : a[0])} + {2'd0, a[1] && (a[7] ? a[6] : a[0])};
  endfunction
  wire [3:0] before0 = bx[2:0] != 3'd0 ? left[0] : bx[9:3] != 7'd0 ? left[PIPES-1] : b_first ? 4'd0 : edge_q;
  always @(posedge clk) begin
    if (go) begin
      for (i = 0; i < PIPES; i = i + 1) left[i] <= b[i*4 +: 4];
      if (square_end) edges[by[5:0]] <= b[(PIPES-1)*4 +: 4];
    end
    all3[7:0] <= {before0, b[3:0]};
    for (i = 1; i < PIPES; i = i + 1) all3[i*8 +: 8] <= {bx[2:0] != 3'd0 ? left[i] : early2, b[i*4 +: 4]};
    for (i = 0; i < PIPES; i = i + 1) sum4[i*3 +: 3] <= dark(all3[i*8 +: 8]);
    go3 <= !reset && go; go4 <= !reset && go3;
  end
  wire empty;
  sync_fifo #(.DW(PIPES*3), .LOG(4), .ROOM(7)) finished (
    .clk(clk), .reset(reset), .push(go4), .pop(out_valid && out_ready), .din(sum4),
    .head(out), .empty(empty), .quiet(), .nearly_full(hold));
  assign out_valid = !empty;
endmodule
