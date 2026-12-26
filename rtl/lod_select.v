// The triangle budget: picks the simplest version of an object whose error on
// screen stays within the budget. Level 0 is the simplest, 3 the full mesh.
// The answer is ready 4 clocks after the object's numbers are put in.
//
//   error in pixels = mesh_error * focal_scale / distance  <=  budget
//
// Multiplying both sides by the distance avoids a divider.
module lod_select (
  input             clk,
  input             enable,
  input      [6:0]  budget,       // pixels,      4 fraction bits
  input      [15:0] err0, err1, err2, // world units, 12 fraction bits, per level
  input      [15:0] focal_scale,  // focal length in pixels * object scale, 4 fraction bits
  input      [19:0] distance,     // world units, 12 fraction bits
  output reg [1:0]  level
);
  reg [15:0] e0, e1, e2, f;
  reg [19:0] d;
  reg [6:0]  b;
  reg [16:0] low, high;               // two halves, so that each is one small product
  reg [31:0] limit, p0, p1, p2, q0, q1, q2;
  always @(posedge clk) begin
    e0 <= err0; e1 <= err1; e2 <= err2; f <= focal_scale; d <= distance; b <= budget;
    low <= {10'd0, b} * {7'd0, d[9:0]}; high <= {10'd0, b} * {7'd0, d[19:10]};
    limit <= {15'd0, low} + {5'd0, high, 10'd0};
    p0 <= {16'd0, e0} * {16'd0, f};
    p1 <= {16'd0, e1} * {16'd0, f};
    p2 <= {16'd0, e2} * {16'd0, f};
    q0 <= p0; q1 <= p1; q2 <= p2;
    level <= (!enable || b == 0) ? 2'd3 :
             q0 <= limit ? 2'd0 : q1 <= limit ? 2'd1 : q2 <= limit ? 2'd2 : 2'd3;
  end
endmodule
