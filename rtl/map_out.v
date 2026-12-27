// The way out for a square of a shadow map. A map is only depths, so it skips scan_out's lines, blending and colors, and
// goes twice as fast: two pixels per clock from each pipe's memory. With two pipes that's all the memory port can take.
//
// A step reads two neighbours from each pipe. With two pipes, one has the even tiles of the row and the other the odd ones, see
// scan_out. Four steps are 8 pixels from each, which leave as beats of four, from left to right.
module map_out #(parameter PIPES = 2, parameter BAW = 11, parameter MEM = 4) (
  input                 clk, reset, start,
  input                 hold,        // pause; up to 10 more beats may come
  output reg            busy,
  output     [BAW-1:0]  raddr,       // of the first of two neighbours, the same for both pipes
  input  [PIPES*32-1:0] depths,      // MEM - 1 clocks later
  output reg            we,          // clear those two
  output reg [BAW-1:0]  waddr,
  output                out_valid,
  output                out_start,   // a row's first beat
  output     [5:0]      out_row,
  output                out_last,    // and its last
  output     [127:0]    out_data,    // as pixel_writer has them: depth in place of green and red
  output                done
);
  localparam NW = BAW - 1, X = PIPES == 2 ? 4 : 5;       // steps in a row: 2^X
  reg  [NW-1:0]  n;
  reg            reading;
  wire           read = reading && !hold;
  assign         raddr = {n, 1'b0};
  reg  [MEM-2:0] v;
  reg  [NW-1:0]  at [0:MEM-2];
  wire           got = v[MEM-2];
  wire [NW-1:0]  g_at = at[MEM-2];
  integer i;
  always @(posedge clk) begin
    we <= !reset && read; waddr <= raddr;
    v <= reset ? {(MEM-1){1'b0}} : {v[MEM-3:0], read};
    at[0] <= n;
    for (i = 1; i < MEM-1; i = i + 1) at[i] <= at[i-1];
    if (reset || start) begin busy <= !reset; reading <= !reset; n <= 0; end
    else begin
      if (read) begin n <= n + 1'b1; if (&n) reading <= 1'b0; end
      if (done) busy <= 1'b0;
    end
  end

  // 8 pixels of each lane; then they leave, 4 at a time
  reg  [PIPES*128-1:0] eight, now, leaving;
  reg  [2:0]           left;                 // beats
  reg  [NW-1:2]        group;                // which 8 they are
  reg                  fresh;                // the first beat of them
  always @* begin
    now = eight;
    for (i = 0; i < PIPES; i = i + 1)
      now[i*128 + g_at[1:0]*32 +: 32] = depths[(PIPES == 2 && (i[0] ^ g_at[X+3]) ? 32 : 0) +: 32];
  end
  wire           whole = got && g_at[1:0] == 2'd3;
  always @(posedge clk) begin
    if (got) eight <= now;
    if (whole) begin leaving <= now; group <= g_at[NW-1:2]; end else leaving <= leaving >> 64;
    fresh <= whole;
    left <= reset ? 3'd0 : whole ? {PIPES == 2, PIPES == 1, 1'b0} : left != 3'd0 ? left - 3'd1 : 3'd0;
  end
  assign out_valid = left != 3'd0;
  assign out_start = fresh && group[X-1:2] == 0;
  assign out_row   = group[X +: 6];
  assign out_last  = left == 3'd1 && (&group[X-1:2]);
  assign done      = left == 3'd1 && (&group);
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_pixel
      assign out_data[g*32 +: 32] = {8'd0, leaving[g*16 +: 16], 8'd0};
    end
  endgenerate
endmodule
