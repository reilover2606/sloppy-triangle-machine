// Packs a square's pixels four to a beat and writes them to the picture in
// memory, one burst for each row of the square.
//
// A pixel is 4 bytes: blue, green, red, and how much background shows through
// from 0 to 255 (256 is stored as 255). Rows are a whole number of squares wide.
//
// Two pixels per clock come on two lanes, 8 pixels apart. In 8 clocks that's two beats
// from each. The second lane's wait for the first lane's, as they come after them.
//
// A shadow map comes in whole beats, see map_out.
module pixel_writer #(parameter COLS = 6, parameter PIPES = 1) (
  input              clk, reset,
  input      [31:0]  base,             // a multiple of 4096
  input      [3:0]   col, row,         // which square
  input      [PIPES-1:0] pix_valid,    // all or none
  input      [11:0]  pix_addr,         // {row, column} in the square, for the first lane
  input      [PIPES*24-1:0] pix_rgb,
  input      [PIPES*9-1:0]  pix_back,
  input              map_valid, map_start, map_last,
  input      [5:0]   map_row,
  input      [127:0] map_data,
  output             idle,
  output reg         addr_push,
  output reg [31:0]  addr,
  output reg         data_push,
  output reg [127:0] data,
  output reg         data_last
);
  wire       valid = pix_valid[0];
  reg        v1, full;                 // full: packed has a beat
  reg [31:0] line1;                    // rows of a square before this one
  reg [3:0]  beat;                     // the first lane's beat in the row
  wire       waiting;
  assign idle = !(valid || map_valid || v1 || full || waiting || addr_push || data_push);
  reg [PIPES*128-1:0] four;
  integer i;
  always @(posedge clk) begin
    if (valid) for (i = 0; i < PIPES; i = i + 1)
      four[i*128 +: 128] <= {pix_back[i*9+8] ? 8'd255 : pix_back[i*9 +: 8], pix_rgb[i*24 +: 24], four[i*128+32 +: 96]};
    full      <= !reset && valid && pix_addr[1:0] == 2'd3;
    beat      <= pix_addr[5:2];
    v1        <= !reset && ((valid && pix_addr[5:0] == 6'd0) || map_start);
    line1     <= {22'd0, row, map_valid ? map_row : pix_addr[11:6]} * COLS + {28'd0, col};
    addr_push <= !reset && v1;
    addr      <= base + {line1[23:0], 8'd0};
  end
  generate
    if (PIPES == 1) begin : g_one
      assign waiting = 1'b0;
      always @(posedge clk) begin
        data_push <= !reset && (full || map_valid); data <= map_valid ? map_data : four; data_last <= map_valid ? map_last : beat == 4'd15;
      end
    end else begin : g_two
      reg [127:0] later0, later1;
      reg [1:0]   left;                // of the second lane's two
      reg         end_row;
      assign waiting = left != 2'd0;
      always @(posedge clk) begin
        if (full && !beat[0]) later0 <= four[255:128];
        if (full && beat[0]) begin later1 <= four[255:128]; end_row <= beat[3:2] == 2'd3; end
        left <= reset ? 2'd0 : full && beat[0] ? 2'd2 : left != 2'd0 ? left - 2'd1 : 2'd0;
        data_push <= !reset && (full || waiting || map_valid);
        data      <= map_valid ? map_data : full ? four[127:0] : left == 2'd2 ? later0 : later1;
        data_last <= map_valid ? map_last : !full && left == 2'd1 && end_row;
      end
    end
  endgenerate
endmodule
