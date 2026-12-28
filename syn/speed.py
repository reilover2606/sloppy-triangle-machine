#!/usr/bin/env python3
"""How fast is one part of the circuit, by itself, on a Lattice ECP5, and what's its slowest path?

  syn/speed.py MODULE...        needs Yosys and nextpnr

It's not the Kria's chip, but it's free to try. For scale: the first machine's parts reached 101 to 105 MHz here, and 173.7 MHz on a Kria, by Vivado.
The module gets its inputs from a shift register and its outputs go into another one, so that it needs few pins."""
import concurrent.futures, glob, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = HERE + "/build/speed"


def speed(top):
    d = f"{OUT}/{top}"
    os.makedirs(d, exist_ok=True)
    rtl = " ".join(sorted(glob.glob(HERE + "/rtl/*.v")))
    subprocess.run(["yosys", "-q", "-p", f"read_verilog {rtl}; hierarchy -top {top}; proc; write_json {d}/ports.json"], check=True, stderr=subprocess.DEVNULL)
    modules = json.load(open(d + "/ports.json"))["modules"]
    ports = next(m for m in modules.values() if int(m["attributes"].get("top", "0"), 2))["ports"]
    ins = [(n, len(p["bits"])) for n, p in ports.items() if p["direction"] == "input" and n != "clk"]
    outs = [(n, len(p["bits"])) for n, p in ports.items() if p["direction"] == "output"]
    ni, no = sum(w for _, w in ins), sum(w for _, w in outs)
    wires, at = [], 0
    for n, w in ins:
        wires.append(f".{n}(in[{at} +: {w}])"); at += w
    at = 0
    for n, w in outs:
        wires.append(f".{n}(out[{at} +: {w}])"); at += w
    open(d + "/wrap.v", "w").write(f"""module wrap (input clk, input din, output reg dout);
  reg [{ni-1}:0] in; reg [{no-1}:0] seen, held; wire [{no-1}:0] out; reg [11:0] n; reg first;
  always @(posedge clk) begin in <= {{in, din}}; n <= n + 12'd1; first <= n == 0; seen <= out; held <= first ? seen : {{held, 1'b0}}; dout <= held[{no-1}]; end
  {top} it (.clk(clk), {', '.join(wires)});
endmodule
""")
    subprocess.run(["yosys", "-q", "-p", f"read_verilog {rtl} {d}/wrap.v; synth_ecp5 -abc9 -top wrap -json {d}/wrap.json"], check=True, stderr=subprocess.DEVNULL)
    log = subprocess.run(["nextpnr-ecp5", "--85k", "--package", "CABGA756", "--speed", "8", "--json", d + "/wrap.json", "--lpf-allow-unconstrained",
                          "--freq", "200", "--timing-allow-fail", "--placer-heap-timingweight", "40"], capture_output=True, text=True).stderr
    open(d + "/log.txt", "w").write(log)
    mhz = re.findall(r"Max frequency for clock.*?: ([\d.]+) MHz", log)
    path = log[log.rindex("Critical path report for clock"):]
    path = path[:path.index("Critical path report", 40)] if "Critical path report" in path[40:] else path
    steps = []
    for m in re.finditer(r"(Source|Sink) (\S+)", path):
        if not steps or steps[-1] != m[2]:
            steps.append(m[2])
    return f"{top}: {mhz[-1]} MHz\n    from {steps[0]}\n    " + "\n    ".join(s for s in steps[1:])


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        for text in pool.map(speed, sys.argv[1:]):
            print(text, flush=True)
