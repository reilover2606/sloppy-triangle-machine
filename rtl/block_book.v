// Keeps the book on blocks of 8x8 pixels that are in a pixel line, from before they're taken apart until each of their pixels has its color.
//
// It's here because of the corrector. A pixel that is sent back arrives late, and mustn't come after a later triangle's pixel at the same place: with
// see-through things, and where depths are equal, the order counts. So a block waits here while one that came before it has pixels in common with it
// and may still send some back. Once those have started again it can go, as from there on everything stays in order. Triangles that only touch don't
// wait for each other.
//
// It also remembers what a pixel that goes back needs to start again, and tells when a block doesn't need its triangle anymore.
module block_book #(parameter SL = 5, parameter EW = 36, parameter TL = 4) (
  input               clk, reset,
  input               in_valid,
  output              in_ready,
  input      [63:0]   in_mask,
  input      [SL-1:0] in_slot,
  input      [2:0]    in_x, in_y,
  input      [3*EW-1:0] in_e,
  input               in_may,           // it may send pixels back
  output              out_valid,
  input               out_ready,
  output     [63:0]   out_mask,
  output     [SL+6+3*EW-1:0] out_with,  // {slot, x, y, e}
  output     [TL-1:0] out_ticket,       // its number here
  // squares on their way, and pixels sent back
  input               sent,             // a square starts,
  input               sent_last,        // its block's last one
  input      [TL-1:0] sent_ticket,
  input               done,             // a square has its colors, or a pixel that was sent back does
  input      [1:0]    done_back,        // and that many of its pixels go back
  input      [TL-1:0] done_ticket,
  input               done_again,       // it had been sent back
  input               resent,           // a pixel that was sent back starts again
  input      [TL-1:0] resent_ticket,
  input      [TL-1:0] again,            // what does this block need to start again? right away
  output     [SL+6+3*EW-1:0] again_with,
  output reg          gone,             // a block is finished
  output reg [SL-1:0] gone_slot,
  output              idle,
  output              ev_wait
);
  localparam TICKETS = 1 << TL, W = SL + 6 + 3*EW;
  integer i;
  // ------------------------------------------------ may it come in? A clock to find out
  reg            c_valid, c_known, c_clash, c_may;
  reg  [63:0]    c_mask;
  reg  [W-1:0]   c_with;
  wire [4:0]     c_place = {c_with[3*EW +: 3], c_with[3*EW+4 +: 2]};
  reg  [63:0]    taken [0:31];           // by place: pixels of blocks that may still send some back
  reg  [TL:0]    many [0:31];            // how many such blocks. At 0, taken doesn't count
  reg  [TICKETS-1:0] in_use, closed, may;       // closed: all its squares are on their way
  reg  [TL-1:0]  newest, oldest, unsure; // unsure: the oldest one that may still send pixels back
  reg  [6:0]     open [0:TICKETS-1];     // its squares that aren't judged yet, and pixels that haven't started again
  reg  [TICKETS-1:0] is_open;
  reg  [6:0]     left [0:TICKETS-1];     // its squares and pixels that are on their way
  reg  [4:0]     place_of [0:TICKETS-1];
  reg  [W-1:0]   with_of [0:TICKETS-1];
  wire           ready = c_valid && c_known && !c_clash && !in_use[newest];
  wire           enter = ready && out_ready;
  wire           none = many[c_place] == 0;
  assign         in_ready = !c_valid || enter;
  assign         out_valid = ready;
  assign         out_mask = c_mask;
  assign         out_with = c_with;
  assign         out_ticket = newest;
  assign         again_with = with_of[again];
  assign         idle = !c_valid && in_use == 0;
  assign         ev_wait = c_valid && c_known && c_clash;
  wire           retire = in_use[oldest] && closed[oldest] && left[oldest] == 7'd0;
  wire           sure = is_open[unsure] && closed[unsure] && open[unsure] == 7'd0;
  wire           leave = sure && may[unsure];
  wire [4:0]     leave_place = place_of[unsure];
  always @(posedge clk) begin
    if (in_ready) begin c_mask <= in_mask; c_with <= {in_slot, in_x, in_y, in_e}; c_may <= in_may; end
    c_valid <= !reset && (in_ready ? in_valid : 1'b1);
    c_known <= !reset && c_valid && !enter;
    c_clash <= !none && (taken[c_place] & c_mask) != 64'd0;
    if (enter && c_may) taken[c_place] <= (none ? 64'd0 : taken[c_place]) | c_mask;
    if (enter) begin with_of[newest] <= c_with; place_of[newest] <= c_place; may[newest] <= c_may; end
    for (i = 0; i < 32; i = i + 1)
      many[i] <= reset ? 0 : many[i] + {{TL{1'b0}}, enter && c_may && c_place == i[4:0]} - {{TL{1'b0}}, leave && leave_place == i[4:0]};
    for (i = 0; i < TICKETS; i = i + 1) begin
      left[i] <= reset ? 7'd0 : left[i] + {6'd0, sent && sent_ticket == i[TL-1:0]} + (done && done_ticket == i[TL-1:0] ? {5'd0, done_back} - 7'd1 : 7'd0);
      open[i] <= reset ? 7'd0 : open[i] + {6'd0, sent && sent_ticket == i[TL-1:0]} - {6'd0, resent && resent_ticket == i[TL-1:0]}
        + (done && !done_again && done_ticket == i[TL-1:0] ? {5'd0, done_back} - 7'd1 : 7'd0);
      if (sent && sent_last && sent_ticket == i[TL-1:0]) closed[i] <= 1'b1;
      if (enter && newest == i[TL-1:0]) closed[i] <= 1'b0;
    end
    gone <= !reset && retire; gone_slot <= with_of[oldest][W-1 -: SL];
    if (reset) begin in_use <= 0; newest <= 0; oldest <= 0; unsure <= 0; is_open <= 0; end
    else begin
      if (sure) begin is_open[unsure] <= 1'b0; unsure <= unsure + 1'b1; end
      if (enter) begin in_use[newest] <= 1'b1; is_open[newest] <= 1'b1; newest <= newest + 1'b1; end
      if (retire) begin in_use[oldest] <= 1'b0; oldest <= oldest + 1'b1; end
    end
  end
endmodule
