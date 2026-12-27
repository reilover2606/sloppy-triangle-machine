// 1/x, 1/root of x, logarithms and powers of 2, a new one every clock, 7 clocks later. They're good to about 1 in 10,000.
//
// All of them go by x's highest bit and what's after it: a table has 64 places between a power of two and the next for each, and how far it is to the
// one after that. What's between two of them is a straight line. Numbers are as in cook_math: 18 bits, 12 of them after the point.
module cook_table (
  input                    clk,
  input      [1:0]         kind,       // 0: 1/x, 1: 1/root, 2: log, 3: 2^x
  input      signed [17:0] x,
  output reg signed [17:0] y
);
  // five tables of 64: 1/x, 1/root of x, 1/root of 2x, log, 2^x
  reg  [29:0] mem [0:511];             // {there, how far to the next}
  reg  [63:0] here, next, v, b;
  integer     f, i, k, h;
  initial begin
    here = 64'd0; next = 64'd0; v = 64'd0; b = 64'd0;
    for (i = 0; i < 512; i = i + 1) mem[i] = 30'd0;
    for (f = 0; f < 5; f = f + 1) begin
      for (i = 0; i <= 64; i = i + 1) begin
        if (f == 0) next = ((64'd16777216 / (64'd64 + {32'd0, i})) + 64'd1) >> 1;
        else if (f < 3) begin          // a root, bit by bit
          v = 64'd1099511627776 / ((64'd64 + {32'd0, i}) * {32'd0, f}); next = 64'd0; b = 64'd262144;
          for (k = 0; k < 19; k = k + 1) begin if ((next + b) * (next + b) <= v) next = next + b; b = b >> 1; end
        end else if (f == 3) begin     // squaring gives a logarithm bit by bit
          v = (64'd64 + {32'd0, i}) << 24; next = 64'd0;
          for (k = 0; k < 17; k = k + 1) begin
            v = (v * v) >> 30; next = next << 1;
            if (v[31]) begin v = v >> 1; next = next + 64'd1; end
          end
          if (i == 64) next = 64'd131072;
        end else begin                 // the 64th root of 2, times itself
          v = i == 0 ? 64'd1073741824 : (v * 64'd1085430258 + 64'd536870912) >> 30;
          next = v >> 14;
        end
        if (i != 0) begin
          v = f == 4 ? v : 64'd0;
          b = next > here ? next - here : here - next;
          mem[f * 64 + i - 1] = {here[17:0], b[11:0]};
        end
        here = next;
      end
    end
  end

  // 1: without its sign
  reg  [16:0] size1;
  reg  [17:0] raw1, raw2;
  reg  [1:0]  kind1, kind2, kind3, kind4, kind5;
  reg         minus1, minus2, minus3, minus4, minus5;
  reg         none1, none2, none3, none4, none5;       // nothing to look up: 0, or less than it
  wire [17:0] flipped = 18'd0 - x;
  // 2: its highest bit
  reg  [4:0]  top, top2;
  reg  [16:0] size2;
  always @* begin
    top = 5'd0;
    for (h = 0; h < 17; h = h + 1) if (size1[h]) top = h[4:0];
  end
  // 3: what's after that bit
  wire [33:0] shifted = {17'd0, size2} << (5'd17 - top2);
  reg  [16:0] rest3;
  wire [16:0] rest2 = kind2 == 2'd3 ? {raw2[11:0], 5'd0} : shifted[16:0];
  wire [2:0]  table2 = kind2 == 2'd0 ? 3'd0 : kind2 == 2'd1 ? (top2[0] ? 3'd2 : 3'd1) : kind2 == 2'd2 ? 3'd3 : 3'd4;
  reg  [2:0]  table3;
  reg  signed [5:0] by3, by4, by5;                      // how far to shift what's found to the right
  reg  signed [17:0] base3, base4, base5;
  reg  [29:0] entry3, entry4;                           // read a clock early, so that it's there in time for the product
  reg  [10:0] part4;
  reg         less4, less5;
  reg  [22:0] far5;
  reg  [17:0] at5;
  wire [17:0] found5 = less5 ? at5 - {6'd0, far5[22:11]} : at5 + {6'd0, far5[22:11]};
  reg  [17:0] found6;
  reg  signed [5:0] by6;
  reg  signed [17:0] base6;
  reg         minus6, none6;
  reg  [1:0]  kind6;
  wire [17:0] moved = found6 >> by6[4:0];
  wire        past = by6 < 0 || moved[17];             // more than there's room for
  wire signed [17:0] whole = past ? 18'sd131071 : $signed(moved);
  always @(posedge clk) begin
    size1 <= x[17] && kind != 2'd3 ? flipped[16:0] : x[16:0]; raw1 <= x; kind1 <= kind; minus1 <= kind == 2'd0 && x[17];
    none1 <= kind != 2'd3 && (x == 18'd0 || (kind != 2'd0 && x[17]));
    top2 <= top; size2 <= size1; raw2 <= raw1; kind2 <= kind1; minus2 <= minus1; none2 <= none1;
    rest3 <= rest2; table3 <= table2; entry3 <= mem[{table2, rest2[16:11]}];
    by3 <= kind2 == 2'd0 ? $signed({1'b0, top2}) - 6'sd7 : kind2 == 2'd1 ? $signed({2'd0, top2[4:1]}) - 6'sd1 : kind2 == 2'd2 ? 6'sd5
         : raw2[17:16] == 2'b10 ? 6'sd31 : 6'sd4 - $signed(raw2[17:12]);
    base3 <= {{1'b0, top2} - 6'd12, 12'd0}; kind3 <= kind2; minus3 <= minus2; none3 <= none2;
    entry4 <= entry3; part4 <= rest3[10:0]; less4 <= table3 < 3'd3; by4 <= by3; base4 <= base3; kind4 <= kind3; minus4 <= minus3; none4 <= none3;
    far5 <= {11'd0, entry4[11:0]} * {12'd0, part4}; at5 <= entry4[29:12]; less5 <= less4; by5 <= by4; base5 <= base4; kind5 <= kind4; minus5 <= minus4; none5 <= none4;
    found6 <= found5; by6 <= by5; base6 <= base5; kind6 <= kind5; minus6 <= minus5; none6 <= none5;
    y <= none6 ? (kind6 == 2'd2 ? -18'sd131071 : 18'sd131071) : kind6 == 2'd2 ? base6 + whole : minus6 ? -whole : whole;
  end
endmodule
