// The last thing that happens to a pixel's color before the paper: it's looked up in a table, which makes brighter
// colors than white fit, and can hold any color grade. software/sloppy.h has a function that fills one in.
//
// A table is 17x17x17 points: for that much red, green and blue, the color to show. The points are closer together where
// it's dark: 32 apart up to 256, 64 up to 512, and 128 above that. In between, four points are blended. On the
// way from the point before a color to the one after it, the channel that is farthest along goes first.
//
// Those four are always in different ones of eight memories, by whether their places are odd or even.
//
//   memory -> queue -> eight memories        color -> places -> eight points -> the right four -> blend
//
// With graded low, a color only has its extra range cut off. Answers 10 clocks later.
module color_table #(parameter PIPES = 1) (
  input                     clk, reset,
  input                     on,             // the table is used
  input                     wide,           // 510 is white, instead of 255
  input      [PIPES-1:0]    graded,
  input      [PIPES*30-1:0] in_rgb,         // red highest
  output reg [PIPES*24-1:0] out_rgb,
  // the table in memory: 4 bytes a point, blue, green, red of 10 bits with red lowest; red changes fastest, then green
  input                     start,          // read it again
  input      [31:0]         base,
  output reg                loading,
  output                    ask,
  input                     ask_ready,
  output     [31:0]         ask_addr,
  input                     rvalid,
  input      [127:0]        rdata
);
  // ------------------------------------------------------------------ reading it
  localparam [8:0] BLOCKS = 9'd308;         // of 64 bytes
  reg  [8:0]   asked;
  reg  [3:0]   owed;                        // blocks that the queue has kept a place for
  reg  [1:0]   part, beat;
  reg  [4:0]   r, g, b;
  wire         q_empty;
  wire [127:0] q_head;
  wire         put = loading && !q_empty, next = put && part == 2'd3;
  wire         last = r == 5'd16 && g == 5'd16 && b == 5'd16;
  wire         drain = !loading && !q_empty;      // the last block has more than the table
  sync_fifo #(.DW(128), .LOG(5)) blocks (
    .clk(clk), .reset(reset || start), .push(rvalid), .pop(next || drain), .din(rdata),
    .head(q_head), .empty(q_empty), .quiet(), .nearly_full());
  assign ask = loading && asked != BLOCKS && owed != 4'd8;
  assign ask_addr = base + {17'd0, asked, 6'd0};
  wire   gone = (next || drain) && beat == 2'd3;
  reg          w_go;
  reg  [2:0]   w_bank;
  reg  [3:0]   w_r, w_g, w_b;
  reg  [29:0]  w_d, wdata;
  reg  [7:0]   we;
  reg  [9:0]   waddr;
  function [9:0] place(input [3:0] pr, input [3:0] pg, input [3:0] pb);     // 9 of each
    place = {6'd0, pr} + {3'd0, pg, 3'd0} + {6'd0, pg} + {pb, 6'd0} + {2'd0, pb, 4'd0} + {6'd0, pb};
  endfunction
  always @(posedge clk) begin
    w_go <= put; w_bank <= {b[0], g[0], r[0]}; w_r <= r[4:1]; w_g <= g[4:1]; w_b <= b[4:1]; w_d <= q_head[part*32 +: 30];
    we <= w_go ? 8'd1 << w_bank : 8'd0; waddr <= place(w_r, w_g, w_b); wdata <= w_d;
    if (reset) begin loading <= 1'b0; asked <= 9'd0; owed <= 4'd0; part <= 2'd0; beat <= 2'd0; r <= 5'd0; g <= 5'd0; b <= 5'd0; end
    else if (start) begin loading <= on; asked <= 9'd0; owed <= 4'd0; part <= 2'd0; beat <= 2'd0; r <= 5'd0; g <= 5'd0; b <= 5'd0; end
    else begin
      if (ask && ask_ready) asked <= asked + 9'd1;
      owed <= owed + {3'd0, ask && ask_ready} - {3'd0, gone};
      if (next || drain) beat <= beat + 2'd1;
      if (put) begin
        part <= part + 2'd1;
        r <= r == 5'd16 ? 5'd0 : r + 5'd1;
        if (r == 5'd16) begin g <= g == 5'd16 ? 5'd0 : g + 5'd1; if (g == 5'd16) b <= b + 5'd1; end
        if (last) loading <= 1'b0;
      end
    end
  end

  // ----------------------------------------------------------------- looking up
  genvar  p, k, n;
  wire [PIPES*80-1:0]  at3;                 // where to look in each memory
  wire [PIPES*240-1:0] got6;
  generate
    for (n = 0; n < 8; n = n + 1) begin : g_memory
      (* no_rw_check *)          // nothing is read while it changes
      reg [29:0] mem [0:728];
      reg [29:0] q0, q0b;
      wire [9:0] a0 = we[n] ? waddr : at3[n*10 +: 10];       // nothing is looked up while it's filled
      reg [9:0]  a4;
      reg        we4;
      reg [29:0] d4;
      always @(posedge clk) begin
        a4 <= a0; we4 <= we[n]; d4 <= wdata;
        if (we4) mem[a4] <= d4; else q0 <= mem[a4];
        q0b <= q0;
      end
      assign got6[n*30 +: 30] = q0b;
      if (PIPES == 2) begin : g_second
        reg [9:0]  b4;
        reg [29:0] q1, q1b;
        always @(posedge clk) begin b4 <= at3[80 + n*10 +: 10]; q1 <= mem[b4]; q1b <= q1; end
        assign got6[240 + n*30 +: 30] = q1b;
      end
    end

    for (p = 0; p < PIPES; p = p + 1) begin : g_lane
      // 1: which point is before it, 0 to 15, and how far it is from there to the next, in 1/128
      wire [11:0] i1;                       // blue, green, red
      wire [20:0] f1;
      for (k = 0; k < 3; k = k + 1) begin : g_find
        wire [9:0] v = in_rgb[p*30 + (2-k)*10 +: 10];          // red first
        reg  [3:0] i;
        reg  [6:0] f;
        always @(posedge clk)
          if (v[9])      begin i <= {2'b11, v[8:7]};  f <= v[6:0]; end
          else if (v[8]) begin i <= {2'b10, v[7:6]};  f <= {v[5:0], 1'b0}; end
          else           begin i <= {1'b0, v[7:5]};   f <= {v[4:0], 2'b00}; end
        assign i1[k*4 +: 4] = i; assign f1[k*7 +: 7] = f;
      end
      // 2: which channel is farther along than which; the first one if they are equal
      reg        rg2, rb2, gb2;
      reg [20:0] f2;
      reg [11:0] i2;
      reg [11:0] up2;                       // (i + 1) / 2, for the memories with even places
      integer    c;
      always @(posedge clk) begin
        rg2 <= f1[6:0] >= f1[13:7]; rb2 <= f1[6:0] >= f1[20:14]; gb2 <= f1[13:7] >= f1[20:14];
        f2 <= f1; i2 <= i1;
        for (c = 0; c < 3; c = c + 1) up2[c*4 +: 4] <= {1'b0, i1[c*4+1 +: 3]} + {3'd0, i1[c*4]};
      end
      // 3: where that is in each memory; and the order, with how far along each is
      for (n = 0; n < 8; n = n + 1) begin : g_at
        reg [9:0] a;
        always @(posedge clk) a <= place(n[0] ? {1'b0, i2[3:1]} : up2[3:0], n[1] ? {1'b0, i2[7:5]} : up2[7:4], n[2] ? {1'b0, i2[11:9]} : up2[11:8]);
        assign at3[p*80 + n*10 +: 10] = a;
      end
      reg  [2:0] one3, two3, odd3;          // the channels that have gone after one step, and after two
      reg  [6:0] far3, mid3, near3;
      always @(posedge clk) begin
        odd3 <= {i2[8], i2[4], i2[0]};
        one3 <= rg2 && rb2 ? 3'b001 : !rg2 && gb2 ? 3'b010 : 3'b100;
        two3 <= !rb2 && !gb2 ? (rg2 ? 3'b101 : 3'b110) : rg2 && rb2 ? (gb2 ? 3'b011 : 3'b101) : (rb2 ? 3'b011 : 3'b110);
        far3 <= rg2 && rb2 ? f2[6:0] : !rg2 && gb2 ? f2[13:7] : f2[20:14];
        near3 <= !rb2 && !rg2 ? f2[6:0] : rg2 && !gb2 ? f2[13:7] : f2[20:14];
        // the one that's neither
        mid3 <= rg2 ? (gb2 ? f2[13:7] : rb2 ? f2[20:14] : f2[6:0]) : (rb2 ? f2[6:0] : gb2 ? f2[20:14] : f2[13:7]);
      end
      // 4 to 6: the memories answer
      wire [2:0] odd6, one6, two6;
      wire [6:0] far6, mid6, near6;
      delay #(.DW(30), .N(3)) wait_points (.clk(clk), .d({odd3, one3, two3, far3, mid3, near3}), .q({odd6, one6, two6, far6, mid6, near6}));
      // 7: the four points, each with its share of 128
      reg [29:0] c7 [0:3];
      reg [7:0]  w7 [0:3];
      wire [239:0] all6 = got6[p*240 +: 240];
      function [29:0] one_of(input [239:0] all, input [2:0] which);       // written out, or it becomes a shifter many times as large
        case (which)
          3'd0: one_of = all[29:0];    3'd1: one_of = all[59:30];   3'd2: one_of = all[89:60];   3'd3: one_of = all[119:90];
          3'd4: one_of = all[149:120]; 3'd5: one_of = all[179:150]; 3'd6: one_of = all[209:180]; default: one_of = all[239:210];
        endcase
      endfunction
      wire [2:0] m0 = odd6, m1 = odd6 ^ one6, m2 = odd6 ^ two6, m3 = ~odd6;
      always @(posedge clk) begin
        c7[0] <= one_of(all6, m0); c7[1] <= one_of(all6, m1); c7[2] <= one_of(all6, m2); c7[3] <= one_of(all6, m3);
        w7[0] <= 8'd128 - {1'b0, far6}; w7[1] <= {1'b0, far6 - mid6}; w7[2] <= {1'b0, mid6 - near6}; w7[3] <= {1'b0, near6};
      end
      // 8 to 10: times that, together, and rounded to a byte
      wire [29:0] plain9;
      wire        graded9;
      delay #(.DW(31), .N(9)) wait_plain (.clk(clk), .d({graded[p] && on, in_rgb[p*30 +: 30]}), .q({graded9, plain9}));
      for (k = 0; k < 3; k = k + 1) begin : g_blend                       // red is lowest in the table, and highest in a color
        reg [17:0] t0, t1, t2, t3;
        reg [18:0] s01, s23;
        wire [18:0] sum = s01 + s23 + 19'd256;
        wire [9:0]  cut = wide ? {1'b0, plain9[(2-k)*10+1 +: 9]} : plain9[(2-k)*10 +: 10];
        always @(posedge clk) begin
          t0 <= {8'd0, c7[0][k*10 +: 10]} * {10'd0, w7[0]}; t1 <= {8'd0, c7[1][k*10 +: 10]} * {10'd0, w7[1]};
          t2 <= {8'd0, c7[2][k*10 +: 10]} * {10'd0, w7[2]}; t3 <= {8'd0, c7[3][k*10 +: 10]} * {10'd0, w7[3]};
          s01 <= {1'b0, t0} + {1'b0, t1}; s23 <= {1'b0, t2} + {1'b0, t3};
          out_rgb[p*24 + (2-k)*8 +: 8] <= graded9 ? (sum[17] ? 8'd255 : sum[16:9]) : cut[9:8] != 2'd0 ? 8'd255 : cut[7:0];
        end
      end
    end
  endgenerate
endmodule
