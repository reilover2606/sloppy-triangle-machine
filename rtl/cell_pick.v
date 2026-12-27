// Finds the four texels that each pixel lies between, its cell. Used by light_unit for
// light maps, and by texture_unit for smooth textures.
//
// The first visible pixel of a block chooses the size of the texture and the cell for
// all of them. Each still blends for its own place, up to the cell's edge. So what a
// block shares stays smooth, and is wrong only where it changes a lot within a block.
//
// The 16 last cells are kept at hand, in cell_blend. This is where it's decided whether
// a pixel's cell is one of those. If not, it's put in a queue of cells to look up.
module cell_pick #(parameter TW = 26) (
  input              clk, reset,
  input              in_valid,
  output             in_ready,       // doesn't depend on in_valid
  input              in_on,          // when low, this pixel needs no cell
  input      [TW-1:0] in_tag,        // which texture. With another one, the cells at hand are forgotten
  input      [20:0]  in_off_u, in_off_v,     // added to u and to v, in 1/256 texel
  input              in_fresh,       // first of its block
  input      [3:0]   in_block,
  input      [3:0]   in_level,       // how many times to halve u and v
  input      [15:0]  in_u, in_v,     // texels, 4 fraction bits
  // to cell_blend, for each pixel
  output             out_valid,
  output reg         out_miss,       // the cell isn't at hand yet
  output reg [3:0]   out_place,      // where it goes there
  output reg [8:0]   out_fu, out_fv, // how far right and down the pixel is in it, up to 256
  input              out_hold,       // stop soon: up to 8 more may come
  // cells to look up
  output             want_empty,
  output     [23:0]  want,           // {level, row, column}
  output     [TW-1:0] want_tag,
  input              want_pop
);
  wire         hold;
  assign       in_ready = !out_hold && !hold;
  reg  [6:1]   v;
  assign       out_valid = v[6];
  // 1: the size of the texture, its own or the block's
  reg  [3:0]   level_of [0:15];
  reg  [3:1]   fresh;
  reg  [5:1]   on;
  reg  [TW-1:0] tag1, tag2, tag3, tag4, tag5, tag6, last_tag;
  reg          other4;                       // not the last pixel's texture
  reg  [20:0]  off_u1, off_v1, off_u2, off_v2;
  reg  [3:0]   block1, block2, block3, level1, level2, level3, level4, level5, level6;
  reg  [15:0]  u1, v1;
  // 2, 3: the place on it, signed
  reg  [19:0]  u2, v2;
  reg  [20:0]  u3, v3, u4, v4;
  // 4: the cell, its own or the block's
  reg  [25:0]  chosen [0:15];
  wire [25:0]  own3 = {v3[20:8], u3[20:8]};
  reg  [25:0]  cell4;
  reg  [19:0]  cell5, cell6;                 // from here on, 10 bits each way do
  // 5: what is in the cell's place now, and how far into the cell the pixel is
  reg  [19:0]  marks [0:15];                 // {level, rest of the cell's number}
  reg  [15:0]  known;                        // which of those mean something
  reg  [20:0]  mark5;
  reg  [21:0]  du5, dv5;
  // 6: is it there? And the shares of its right and lower side
  wire [3:0]   place4 = {cell4[14:13], cell4[1:0]}, place5 = {cell5[11:10], cell5[1:0]};
  wire [19:0]  rest4 = {level4, cell4[22:15], cell4[9:2]}, rest5 = {level5, cell5[19:12], cell5[9:2]};
  function [8:0] part(input [21:0] d);
    part = d[21] ? 9'd0 : d[20:8] != 0 ? 9'd256 : {1'b0, d[7:0]};
  endfunction
  always @(posedge clk) begin
    v <= reset ? 6'd0 : {v[5:1], in_valid && in_ready};
    fresh <= {fresh[2:1], in_fresh}; on <= {on[4:1], in_on};
    tag1 <= in_tag; tag2 <= tag1; tag3 <= tag2; tag4 <= tag3; tag5 <= tag4; tag6 <= tag5;
    off_u1 <= in_off_u; off_v1 <= in_off_v; off_u2 <= off_u1; off_v2 <= off_v1;
    other4 <= tag3 != last_tag;
    if (v[3] && on[3]) last_tag <= tag3;
    level1 <= in_fresh ? in_level : level_of[in_block]; block1 <= in_block; u1 <= in_u; v1 <= in_v;
    if (in_valid && in_ready && in_fresh) level_of[in_block] <= in_level;
    u2 <= {u1, 4'd0} >> level1; v2 <= {v1, 4'd0} >> level1; block2 <= block1; level2 <= level1;
    u3 <= {1'b0, u2} + off_u2; v3 <= {1'b0, v2} + off_v2; block3 <= block2; level3 <= level2;
    cell4 <= fresh[3] ? own3 : chosen[block3]; u4 <= u3; v4 <= v3; level4 <= level3;
    if (v[3] && fresh[3]) chosen[block3] <= own3;
    mark5 <= {known[place4] && !other4, marks[place4]}; cell5 <= {cell4[22:13], cell4[9:0]}; level5 <= level4;
    du5 <= {u4[20], u4} - {cell4[12], cell4[12:0], 8'd0}; dv5 <= {v4[20], v4} - {cell4[25], cell4[25:13], 8'd0};
    if (v[4] && on[4]) marks[place4] <= rest4;
    if (reset) known <= 16'd0;
    else if (v[4] && on[4]) known <= (other4 ? 16'd0 : known) | (16'd1 << place4);
    out_miss <= on[5] && mark5 != {1'b1, rest5}; out_place <= place5; cell6 <= cell5; level6 <= level5;
    out_fu <= part(du5); out_fv <= part(dv5);
  end
  sync_fifo #(.DW(24+TW), .LOG(4), .ROOM(8)) wanted (
    .clk(clk), .reset(reset), .push(v[6] && out_miss), .pop(want_pop), .din({tag6, level6, cell6}),
    .head({want_tag, want}), .empty(want_empty), .quiet(), .nearly_full(hold));
endmodule
