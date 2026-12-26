// Turns "draw count triangles starting at addr" into requests for records.
module list_reader #(parameter SIZE_LOG = 5) (    // a record is 2^SIZE_LOG bytes
  input              clk, reset,
  input              draw_valid,
  output             draw_ready,
  input      [31:0]  draw_addr,        // a multiple of the record size
  input      [23:0]  draw_count,
  output reg         ask_valid,
  input              ask_ready,
  output reg [31:0]  ask_addr,
  output reg [4:0]   ask_count,
  output             idle
);
  reg [23:0] left;
  reg [31-SIZE_LOG:0] at;              // the address, counted in records
  reg [4:0]  count;
  // choose how many to ask for, then ask, then move on: three clocks at best, for
  // up to 16 records
  localparam S_IDLE = 2'd0, S_COUNT = 2'd1, S_ASK = 2'd2, S_NEXT = 2'd3;
  reg [1:0]  state;
  // stop at the end of an aligned group of 16
  wire [4:0] line = 5'd16 - {1'b0, at[3:0]};
  assign draw_ready = state == S_IDLE;
  assign idle       = state == S_IDLE && !ask_valid;
  always @(posedge clk)
    if (reset) begin
      state <= S_IDLE; ask_valid <= 1'b0;
    end else begin
      if (ask_ready) ask_valid <= 1'b0;
      case (state)
        S_IDLE: begin
          left <= draw_count; at <= draw_addr[31:SIZE_LOG];
          if (draw_valid && draw_count != 0) state <= S_COUNT;
        end
        S_COUNT: begin
          count <= left < {19'd0, line} ? left[4:0] : line;
          state <= S_ASK;
        end
        S_ASK: if (!ask_valid || ask_ready) begin
          ask_valid <= 1'b1; ask_addr <= {at, {SIZE_LOG{1'b0}}}; ask_count <= count;
          left <= left - {19'd0, count}; at <= at + {{(27-SIZE_LOG){1'b0}}, count};
          state <= S_NEXT;
        end
        default: state <= left == 0 ? S_IDLE : S_COUNT;
      endcase
    end
endmodule
