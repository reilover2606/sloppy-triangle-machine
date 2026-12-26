// Packs a square's pixels four to a beat and writes them to the picture in
// memory, one burst for each row of the square.
//
// A pixel is 4 bytes: blue, green, red, and how much background shows through
// from 0 to 255 (256 is stored as 255). Rows are a whole number of squares wide.
module pixel_writer #(parameter COLS = 6) (
  input              clk, reset,
  input      [31:0]  base,             // a multiple of 4096
  input      [3:0]   col, row,         // which square
  input              pix_valid,
  input      [11:0]  pix_addr,         // {row, column} in the square
  input      [23:0]  pix_rgb,
  input      [8:0]   pix_back,
  output             idle,
  output reg         addr_push,
  output reg [31:0]  addr,
  output reg         data_push,
  output reg [127:0] data,
  output reg         data_last
);
  reg        v1;
  reg [31:0] line1;                    // rows of a square before this one
  assign idle = !(pix_valid || v1 || addr_push || data_push);
  always @(posedge clk) begin
    if (pix_valid)
      data <= {pix_back[8] ? 8'd255 : pix_back[7:0], pix_rgb, data[127:32]};
    data_push <= !reset && pix_valid && pix_addr[1:0] == 2'd3;
    data_last <= pix_addr[5:2] == 4'd15;
    v1        <= !reset && pix_valid && pix_addr[5:0] == 6'd0;
    line1     <= {22'd0, row, pix_addr[11:6]} * COLS + {28'd0, col};
    addr_push <= !reset && v1;
    addr      <= base + {line1[23:0], 8'd0};
  end
endmodule
