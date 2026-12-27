// A cook's arithmetic: one step for four numbers at once, a new one every clock, 9 clocks later.
//
// Numbers have 18 bits, 12 of them after the point, and stop at -32 and 32 instead of going around. See engine/recipe.h for
// what the steps do. A texel that comes back goes through the last two clocks, for its scale and its place, whenever there's a clock without a
// result: late_free says so.
module cook_math (
  input             clk,
  input      [3:0]  kind,
  input      [1:0]  scale,             // 0, 1, 2: as it is, twice, 4 times. 3: half
  input             sat,               // keep it from 0 to 1
  input      [71:0] a, b, c,           // x lowest
  output reg        less,              // a.x < b.x, 2 clocks later
  // 7 clocks after a, b and c, a texel can take their place
  input             late,
  input      [71:0] late_value,
  input      [1:0]  late_scale,
  input             late_sat,
  output     [71:0] result
);
  localparam ADD = 4'd1, MUL = 4'd2, MAD = 4'd3, DP3 = 4'd4, MIN = 4'd5, MAX = 4'd6, GE = 4'd7, MIX = 4'd8, FRC = 4'd9, EXP = 4'd13;
  reg  [3:0]  kind1, kind2, kind3, kind4, kind5;
  wire [3:0]  how7;                    // {which kind of answer it is, scale, sat}
  wire signed [17:0] found7;
  wire [3:0]  which = kind - 4'd10;
  cook_table lookup (.clk(clk), .kind(which[1:0]), .x($signed(a[17:0])), .y(found7));
  delay #(.DW(4), .N(7)) hold_how (.clk(clk), .d({kind > FRC && kind <= EXP, scale, sat}), .q(how7));
  always @(posedge clk) begin kind1 <= kind; kind2 <= kind1; kind3 <= kind2; kind4 <= kind3; kind5 <= kind4; end

  wire signed [35:0] times [0:3];
  reg  signed [37:0] two4, one4, dot5;
  always @(posedge clk) begin
    two4 <= $signed({{2{times[0][35]}}, times[0]}) + $signed({{2{times[1][35]}}, times[1]}); one4 <= $signed({{2{times[2][35]}}, times[2]});
    dot5 <= two4 + one4;
  end
  wire [3:0]  smaller;
  always @(posedge clk) less <= smaller[0];
  reg  [1:0]  scale8;
  reg         sat8;
  always @(posedge clk) begin scale8 <= late ? late_scale : how7[2:1]; sat8 <= late ? late_sat : how7[0]; end
  genvar g;
  generate
    for (g = 0; g < 4; g = g + 1) begin : g_part
      wire signed [17:0] p = a[18*g +: 18], q = b[18*g +: 18], r = c[18*g +: 18];
      wire signed [18:0] p_wide = {p[17], p}, q_wide = {q[17], q};
      reg  signed [18:0] left1, far1, both1, simple2, simple3, simple4, simple5;
      reg  signed [17:0] right1, more1, more2, more3, p1, q1;
      reg  signed [36:0] m2, m3;
      reg  signed [37:0] sum4, sum5;
      reg  signed [25:0] r6, r7;
      assign             times[g] = m3[35:0];
      assign             smaller[g] = far1[18];
      reg  signed [25:0] v8;
      reg         [17:0] out;
      wire signed [27:0] big = scale8 == 2'd0 ? {{2{v8[25]}}, v8} : scale8 == 2'd1 ? {v8[25], v8, 1'b0} : scale8 == 2'd2 ? {v8, 2'd0} : {{3{v8[25]}}, v8[25:1]};
      always @(posedge clk) begin
        left1 <= kind == MIX ? q_wide - p_wide : p_wide; right1 <= kind == MIX ? r : q; more1 <= kind == MIX ? p : kind == MAD ? r : 18'sd0;
        far1 <= p_wide - q_wide; both1 <= p_wide + q_wide; p1 <= p; q1 <= q;
        m2 <= left1 * right1; more2 <= more1; m3 <= m2; more3 <= more2;
        case (kind1)
          ADD:     simple2 <= both1;
          MIN:     simple2 <= far1[18] ? {p1[17], p1} : {q1[17], q1};
          MAX:     simple2 <= far1[18] ? {q1[17], q1} : {p1[17], p1};
          GE:      simple2 <= far1[18] ? 19'sd0 : 19'sd4096;
          FRC:     simple2 <= {7'd0, p1[11:0]};
          default: simple2 <= {p1[17], p1};
        endcase
        simple3 <= simple2; simple4 <= simple3; simple5 <= simple4;
        sum4 <= {m3[36], m3} + $signed({{8{more3[17]}}, more3, 12'd0}); sum5 <= sum4;
        r6 <= kind5 == DP3 ? dot5[37:12] : kind5 == MUL || kind5 == MAD || kind5 == MIX ? sum5[37:12] : {{7{simple5[18]}}, simple5};
        r7 <= r6;
        v8 <= late ? {{8{late_value[18*g+17]}}, late_value[18*g +: 18]} : how7[3] ? {{8{found7[17]}}, found7} : r7;
        if (sat8 && big[27]) out <= 18'd0;
        else if (sat8 && big > 28'sd4096) out <= 18'd4096;
        else if (big > 28'sd131071) out <= 18'h1ffff;
        else if (big < -28'sd131071) out <= 18'h20001;
        else out <= big[17:0];
      end
      assign result[18*g +: 18] = out;
    end
  endgenerate
endmodule
