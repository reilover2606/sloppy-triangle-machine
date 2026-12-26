// Reads the sorted lists back, square after square, and empties the table. It
// works ahead: while one square is being drawn, the next one's triangles are on
// their way.
module square_reader #(
  parameter SQUARES = 24, parameter SLOG = 8, parameter SIZE_LOG = 5   // see sorter
) (
  input              clk, reset, start,
  input      [31:0]  base,
  // the table: see sorter
  output     [SLOG-1:0] tab_raddr,
  input      [39:0]  tab_q,
  output             tab_we,
  // memory
  output reg         ask_valid,
  input              ask_ready,
  output reg [31:0]  ask_addr,
  output reg [4:0]   ask_count,
  input              rec_valid,
  output             rec_ready,
  input      [(8<<SIZE_LOG)-1:0] rec,
  // triangles. Every square ends with last, on its own if the square is empty.
  output             out_valid,
  input              out_ready,
  output             out_triangle,     // there is a triangle
  output             out_last,
  output     [(8<<SIZE_LOG)-1:0] out_rec
);
  localparam S_IDLE = 3'd0, S_LOOK = 3'd1, S_LENGTH = 3'd2, S_ASK = 3'd3, S_LINK = 3'd4;
  localparam [31:0] FINAL = SQUARES - 1;
  reg [2:0]      state;
  reg [SLOG-1:0] square;
  reg [21:0]     left;
  reg [17:0]     chunk;
  wire           p_full;
  wire           more = left > 22'd16;
  wire           none = left == 0;
  assign tab_raddr = square;
  assign tab_we    = state == S_LENGTH;
  wire [4:0]     count = more ? 5'd16 : left[4:0];
  wire           asked = state == S_ASK && !p_full && !ask_valid;

  // what to expect back
  wire       p_empty, p_last, p_pop;
  wire [4:0] p_count;
  sync_fifo #(.DW(6), .LOG(3)) plan (
    .clk(clk), .reset(reset), .push(asked), .pop(p_pop), .din({!more, count}),
    .head({p_last, p_count}), .empty(p_empty), .quiet(), .nearly_full(p_full));
  reg [4:0]  n;                        // records of this chunk already passed on
  wire       final_rec = n + 5'd1 == p_count;
  assign out_triangle = p_count != 0;
  assign out_valid    = !p_empty && (rec_valid || !out_triangle);
  assign out_last     = p_last && (final_rec || !out_triangle);
  assign out_rec      = rec;
  wire       pass     = out_valid && out_ready;
  assign rec_ready    = !p_empty && out_triangle && out_ready;
  assign p_pop        = pass && (final_rec || !out_triangle);
  wire       link     = p_pop && !p_last;   // a full chunk's last record names the next one

  always @(posedge clk) begin
    if (reset) ask_valid <= 1'b0;
    else if (asked) ask_valid <= !none;
    else if (ask_ready) ask_valid <= 1'b0;
    if (asked) begin
      ask_addr <= base + ({14'd0, chunk} << (SIZE_LOG + 4)); ask_count <= count;
    end
    if (state == S_LENGTH) begin
      left <= tab_q[39:18]; chunk <= {{(18-SLOG){1'b0}}, square};
    end
    if (asked) left <= left - 22'd16;       // only matters if there's more
    if (link) chunk <= rec[233:216];
    if (reset) begin
      state <= S_IDLE; square <= 0; n <= 5'd0;
    end else begin
      if (pass) n <= p_pop ? 5'd0 : n + 5'd1;
      case (state)
        S_IDLE:   if (start) begin state <= S_LOOK; square <= 0; end
        S_LOOK:   state <= S_LENGTH;
        S_LENGTH: state <= S_ASK;
        S_ASK:    if (asked) begin
          if (more) state <= S_LINK;
          else begin
            square <= square + 1'b1;
            state  <= square == FINAL[SLOG-1:0] ? S_IDLE : S_LOOK;
          end
        end
        default:  if (link) state <= S_ASK;
      endcase
    end
  end
endmodule
