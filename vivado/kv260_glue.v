// The odds and ends between sloppy_system and the KV260's processor chip.
module kv260_glue (
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 pclk CLK" *)
  input             pclk,
  input             vid_de, vid_hsync, vid_vsync,
  input      [23:0] vid_rgb,           // {red, green, blue}
  // To the chip's own DisplayPort circuit, 12 bits a color with the 8 we have at
  // the top. This sends red, blue, green from high to low. The circuit most likely
  // wants red, green, blue, as Linux's driver has it, but nobody has checked on a
  // board, and software/kv260/display.c puts any order right.
  output reg        dp_de, dp_hsync, dp_vsync,
  output reg [35:0] dp_pixel,
  // both clocks are steady
  input             locked_a, locked_p,
  output            locked,
  // fan speed, from one of the processor's timers
  input      [2:0]  timer,
  output            fan
);
  always @(posedge pclk) begin
    dp_de <= vid_de; dp_hsync <= vid_hsync; dp_vsync <= vid_vsync;
    dp_pixel <= {vid_rgb[23:16], 4'd0, vid_rgb[7:0], 4'd0, vid_rgb[15:8], 4'd0};
  end
  assign locked = locked_a && locked_p;
  assign fan    = timer[2];
endmodule
