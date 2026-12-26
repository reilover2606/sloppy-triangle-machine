// root = floor(sqrt(value)), one result bit per clock (N clocks).
module serial_sqrt #(parameter N = 22) (
  input                clk, reset, start,
  input  [2*N-1:0]     value,
  output reg           busy,
  output reg [N-1:0]   root
);
  reg [2*N-1:0] v;
  reg [N+1:0]   rem;
  reg [5:0]     left;
  wire [N+1:0] shifted = {rem[N-1:0], v[2*N-1 -: 2]};
  wire [N+1:0] trial   = {root, 2'b01};
  wire [N+2:0] diff    = {1'b0, shifted} - {1'b0, trial};
  wire         fits    = !diff[N+2];
  always @(posedge clk)
    if (reset) begin
      busy <= 1'b0; root <= 0; v <= 0; rem <= 0; left <= 0;
    end else if (start) begin
      busy <= 1'b1; root <= 0; v <= value; rem <= 0; left <= N[5:0] - 6'd1;
    end else if (busy) begin
      rem  <= fits ? diff[N+1:0] : shifted;
      root <= {root[N-2:0], fits};
      v    <= v << 2;
      left <= left - 1'b1;
      if (left == 0) busy <= 1'b0;
    end
endmodule
