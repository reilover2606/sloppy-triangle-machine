// The triangle budget: picks the simplest version of an object whose error on
// screen stays within the budget. Level 0 is the simplest, 3 the full mesh.
//
//   error in pixels = mesh_error * focal_scale / distance  <=  budget
//
// Multiplying both sides by the distance avoids a divider.
module lod_select (
  input             enable,
  input      [6:0]  budget,       // pixels,      4 fraction bits
  input      [15:0] err0, err1, err2, // world units, 12 fraction bits, per level
  input      [15:0] focal_scale,  // focal length in pixels * object scale, 4 fraction bits
  input      [19:0] distance,     // world units, 12 fraction bits
  output     [1:0]  level
);
  wire [31:0] limit = {25'd0, budget} * {12'd0, distance};
  wire ok0 = {16'd0, err0} * {16'd0, focal_scale} <= limit;
  wire ok1 = {16'd0, err1} * {16'd0, focal_scale} <= limit;
  wire ok2 = {16'd0, err2} * {16'd0, focal_scale} <= limit;
  assign level = (!enable || budget == 0) ? 2'd3 :
                 ok0 ? 2'd0 : ok1 ? 2'd1 : ok2 ? 2'd2 : 2'd3;
endmodule
