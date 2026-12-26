// Shows a picture from memory on a screen: reads it over the read half of an AXI4
// port and sends it out with the usual sync signals, in the middle of the screen,
// over a plain background color.
//
// The screen has its own clock, pclk. The defaults are 1280x720, 60 times a
// second, at 74.25 MHz.
//
// A new base or background takes effect between two screen frames, so a picture
// never changes halfway down. If memory is too slow and a pixel isn't there in
// time, the rest of that frame is background, missed goes up by one, and the next
// frame starts afresh.
module screen_out #(
  parameter WIDTH = 360, parameter HEIGHT = 240,       // the picture, multiples of 8
  parameter H_SHOW = 1280, parameter H_FRONT = 110, parameter H_SYNC = 40, parameter H_BACK = 220,
  parameter V_SHOW = 720,  parameter V_FRONT = 5,   parameter V_SYNC = 5,  parameter V_BACK = 20
) (
  input              clk, reset,
  input              on,
  input      [31:0]  base,             // a multiple of 4096
  input      [23:0]  background,       // {red, green, blue}
  output reg [31:0]  shown,            // the picture being read now; any other is free
  output reg         between,          // high for one clock after each screen frame
  output reg [31:0]  missed,           // frames that memory was too slow for
  // AXI4, 128 bits
  output reg         arvalid,
  input              arready,
  output reg [31:0]  araddr,
  output reg [7:0]   arlen,
  input              rvalid,
  output             rready,
  input      [127:0] rdata,
  // screen
  input              pclk, preset,
  output             vid_de,           // a visible pixel
  output             vid_hsync, vid_vsync,
  output reg [23:0]  vid_rgb
);
  localparam LOG = 9;                  // 512 beats: 2048 pixels
  localparam H_ALL = H_SHOW + H_FRONT + H_SYNC + H_BACK, V_ALL = V_SHOW + V_FRONT + V_SYNC + V_BACK;
  localparam X0 = (H_SHOW - WIDTH) / 2, Y0 = (V_SHOW - HEIGHT) / 2;
  localparam BURSTS = (WIDTH + 63) / 64;
  localparam [31:0] SHORT = (WIDTH - (BURSTS-1)*64) / 4 - 1;     // the row's last burst

  // ------------------------------------------------------------- on the screen's clock
  // Frames are numbered 0, 1, 3, 2, one bit changing at a time, so that the other
  // side can read the number safely. Every beat carries the number of the frame it
  // was read for; whatever doesn't belong to this frame is thrown away.
  reg  [1:0]   frame;
  reg          turn, lost;             // these flip at the end of a frame, and of a missed one
  reg  [11:0]  h, v;
  reg          show, broken;
  (* async_reg = "true" *) reg on1, on2;
  reg  [23:0]  bg_held, bg;            // bg_held is on clk, and stays put when bg is taken
  wire         h_last = h == H_ALL[11:0] - 12'd1, v_last = v == V_ALL[11:0] - 12'd1;
  wire         frame_end = h_last && v == V_SHOW[11:0] - 12'd1;
  always @(posedge pclk)
    if (preset) begin
      h <= 0; v <= 0; frame <= 2'd0; turn <= 1'b0; lost <= 1'b0; show <= 1'b0; on1 <= 1'b0; on2 <= 1'b0; bg <= 24'd0;
    end else begin
      on1 <= on; on2 <= on1;
      h <= h_last ? 12'd0 : h + 12'd1;
      if (h_last) v <= v_last ? 12'd0 : v + 12'd1;
      if (frame_end) begin
        turn <= !turn; show <= on2;
        if (on2) frame <= {frame[0], !frame[1]};
        if (broken) lost <= !lost;
      end
      if (h_last && v_last) bg <= bg_held;
    end

  // 1: where on the screen
  reg         want1, de1, hs1, vs1;
  always @(posedge pclk) begin
    want1 <= !preset && show && h >= X0[11:0] && h < X0[11:0] + WIDTH[11:0] && v >= Y0[11:0] && v < Y0[11:0] + HEIGHT[11:0];
    de1   <= !preset && h < H_SHOW[11:0] && v < V_SHOW[11:0];
    hs1   <= !preset && h >= H_SHOW[11:0] + H_FRONT[11:0] && h < H_SHOW[11:0] + H_FRONT[11:0] + H_SYNC[11:0];
    vs1   <= !preset && v >= V_SHOW[11:0] + V_FRONT[11:0] && v < V_SHOW[11:0] + V_FRONT[11:0] + V_SYNC[11:0];
  end

  // 2: the pixel
  wire         q_valid;
  wire [129:0] q;
  wire         mine = q_valid && q[129:128] == frame;
  reg  [1:0]   lane;
  wire         use_it = want1 && mine && !broken;
  wire         pop    = (use_it && lane == 2'd3) || (q_valid && !mine);
  reg  [23:0]  rgb2;
  reg  [7:0]   back2;
  always @(posedge pclk) begin
    {back2, rgb2} <= use_it ? q[lane*32 +: 32] : {8'd255, 24'd0};
    if (preset || frame_end) begin lane <= 2'd0; broken <= 1'b0; end
    else begin
      if (use_it) lane <= lane + 2'd1;
      if (want1 && !mine) broken <= 1'b1;
    end
  end

  // 3 and 4: the background, where it shows through. 255 stands for all of it.
  reg  [23:0]  rgb3;
  reg  [50:0]  under3;
  wire [8:0]   part = {1'b0, back2} + {8'd0, back2 == 8'd255};
  wire [26:0]  total;                  // three of 9 bits
  genvar       g;
  generate
    for (g = 0; g < 3; g = g + 1) begin : g_add
      assign total[g*9 +: 9] = {1'b0, rgb3[g*8 +: 8]} + {1'b0, under3[g*17+8 +: 8]};
    end
  endgenerate
  integer      i;
  always @(posedge pclk) begin
    rgb3 <= rgb2;
    for (i = 0; i < 3; i = i + 1) begin
      under3[i*17 +: 17] <= {8'd0, part} * {9'd0, bg[i*8 +: 8]};
      vid_rgb[i*8 +: 8] <= total[i*9+8] ? 8'd255 : total[i*9 +: 8];
    end
  end
  delay #(.DW(3), .N(3)) hold_sync (.clk(pclk), .d({de1, hs1, vs1}), .q({vid_de, vid_hsync, vid_vsync}));

  // ----------------------------------------------------------- on the machine's clock
  (* async_reg = "true" *) reg [1:0] f1, f2;
  (* async_reg = "true" *) reg [2:0] t, l;
  reg  [1:0]  now;                     // the frame being read
  reg         busy;
  reg  [9:0]  row;
  reg  [4:0]  burst;
  reg  [31:0] row_base;
  reg  [LOG:0] owed;                   // beats asked for and not here yet
  reg  [4:0]  just;
  reg         room;
  wire [LOG:0] used;
  wire        last_burst = burst == BURSTS[4:0] - 5'd1;
  wire [7:0]  len = last_burst ? SHORT[7:0] : 8'd15;
  // if the screen has moved on, there's no point in reading the rest
  wire        ask = busy && room && !arvalid && f2 == now;
  assign rready = 1'b1;
  crossing_fifo #(.DW(130), .LOG(LOG)) queue (
    .wclk(clk), .wreset(reset), .push(rvalid), .din({now, rdata}), .used(used),
    .rclk(pclk), .rreset(preset), .pop(pop), .head(q), .valid(q_valid));

  always @(posedge clk) begin
    if (ask) begin araddr <= row_base + {19'd0, burst, 8'd0}; arlen <= len; end
    if (reset) begin
      f1 <= 2'd0; f2 <= 2'd0; t <= 3'd0; l <= 3'd0; now <= 2'd0; busy <= 1'b0; arvalid <= 1'b0;
      owed <= 0; just <= 5'd0; room <= 1'b0; between <= 1'b0; missed <= 32'd0; shown <= 32'd0; bg_held <= 24'd0;
    end else begin
      f1 <= frame; f2 <= f1; t <= {t[1:0], turn}; l <= {l[1:0], lost};
      between <= t[2] != t[1];
      if (t[2] != t[1]) bg_held <= background;
      if (l[2] != l[1]) missed <= missed + 32'd1;
      just <= ask ? len[4:0] + 5'd1 : 5'd0;
      owed <= owed + {{(LOG-4){1'b0}}, just} - {{LOG{1'b0}}, rvalid};
      room <= !ask && just == 0 && {1'b0, used} + {1'b0, owed} <= (1 << LOG) - 24;
      if (ask) arvalid <= 1'b1; else if (arready) arvalid <= 1'b0;
      if (ask) begin
        burst <= last_burst ? 5'd0 : burst + 5'd1;
        if (last_burst) begin
          row <= row + 10'd1; row_base <= row_base + {19'd0, BURSTS[4:0], 8'd0};
          if (row == HEIGHT[9:0] - 10'd1) busy <= 1'b0;
        end
      end
      // the last frame's beats must all be here first, as they take their number from now
      if (f2 != now && owed == 0 && just == 0 && !arvalid) begin
        now <= f2; busy <= 1'b1; row <= 10'd0; burst <= 5'd0; row_base <= base; shown <= base;
      end
    end
  end
endmodule
