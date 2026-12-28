#!/usr/bin/env python3
"""Doom, Quake and Quake III on the circuit: how long a frame takes, and videos of that next to the first machine.

  chip/benchmark.py time OUT [JOBS [GAME]]    30 moments of each clip on the circuit, every pixel checked
  chip/benchmark.py first OUT TIMES           takes over the first machine's times, ten moments of each clip: the times.json that `make benchmark` leaves on the branch `shaders`
  chip/benchmark.py film OUT [GAME]           every frame, side by side, with frames a second as they were at the last of those moments. Needs both times, Pillow and ffmpeg
  chip/benchmark.py table OUT                 what came out

Clips are 10 seconds at 30 frames a second, in 1008x672, and both machines had the same simulated memory. The benches come from make: see `make benchmark`."""
import concurrent.futures, json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAMES = {  # name, what it needs, first frame, what the game is told
    "doom": ("Doom", ["build/freedoom-0.13.0/freedoom1.wad"], 700, ["-playdemo", "demo1"]),
    "quake": ("Quake", ["build/librequake-0.09/lite"], 30, open(HERE + "/chip/quake_walk.txt").read().split()),
    "quake3": ("Quake III", ["build/openarena/openarena-0.8.8", "baseoa"], 200, ["+demo", "demo088-test1"]),
}
NEW = {"exact": "exact", "sloppy": "mask-24-chip"}
FRAMES, MOMENTS, CHUNK = 300, 30, 5
EVERY = FRAMES // MOMENTS


def run(out, name, bench, game, options):
    at = f"{out}/{name}"
    os.makedirs(at, exist_ok=True)
    r = subprocess.run([bench, *GAMES[game][1], at, *options.split(), "--", *GAMES[game][3]], capture_output=True, text=True, errors="replace", cwd=HERE)
    if r.returncode or "FAILED" in r.stdout:
        sys.exit(f"FAILED: {name} {options}:\n{r.stdout[-600:]}")
    return at, r.stdout


def time_all(out, jobs, only):
    file = f"{out}/new.json"
    times = json.load(open(file)) if os.path.exists(file) else {}

    def chunk(game, i):
        at, text = run(out, f"new-{game}-{i}", f"{HERE}/build/{game}-circuit-bench", game, f"frames {CHUNK} skip {GAMES[game][2] + i * EVERY} every {EVERY} time try {' '.join(NEW.values())}")
        got = {s: [float(m) for m in re.findall(rf"^time {t} \d+ ([\d.]+) ms", text, re.M)] for s, t in NEW.items()}
        shutil.rmtree(at)
        print(game, i, *(f"{s}: {' '.join(map(str, t))}" for s, t in got.items()), flush=True)
        return game, i, got

    with concurrent.futures.ThreadPoolExecutor(jobs) as pool:              # the longest first
        for f in [pool.submit(chunk, g, i) for g in reversed([only] if only else list(GAMES)) for i in range(0, MOMENTS, CHUNK)]:
            game, i, got = f.result()
            for s, t in got.items():
                if len(t) != CHUNK:
                    sys.exit(f"FAILED: {game} has {len(t)} times, not {CHUNK}")
                times.setdefault(game, {}).setdefault(s, [0] * MOMENTS)[i:i + CHUNK] = t
    json.dump(times, open(file, "w"), indent=1)


def take_first(out, file):
    times = json.load(open(file))
    json.dump({g: {s: [t["ms"] for t in times[g][s]] for s in ("exact", "sloppy")} for g in GAMES}, open(f"{out}/first.json", "w"), indent=1)


def film(out, only):
    from PIL import Image, ImageDraw, ImageFont
    big, small = ImageFont.load_default(40), ImageFont.load_default(22)
    first, new = (json.load(open(f"{out}/{m}.json")) for m in ("first", "new"))
    sides = [("First machine", "sloppy: 4x4 pixels share a color", "old-sloppy", first, (255, 170, 90)), ("New machine", "sloppy: 2x2 share, corrected", NEW["sloppy"], new, (120, 230, 140))]
    for game in [only] if only else GAMES:
        w, h, top = 1008, 672, 64
        made = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{2 * w + 8}x{h + top}", "-framerate", "30", "-i", "-", "-c:v", "libx264", "-preset", "medium",
                                 "-crf", "20", "-pix_fmt", "yuv420p", "-movflags", "+faststart", f"{out}/{game}.mp4"], stdin=subprocess.PIPE)
        for part in range(0, FRAMES, 50):                                 # a few at a time: they're large
            def draw(side):
                return run(out, f"film-{game}-{side[2]}", f"{HERE}/build/{game}-bench", game, f"frames 50 skip {GAMES[game][2] + part} every 1 movie try {side[2]}")[0]
            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                at = list(pool.map(draw, sides))
            for i in range(50):
                sheet = Image.new("RGB", (2 * w + 8, h + top), (16, 16, 16)); d = ImageDraw.Draw(sheet)
                for k, (name, how, _, times, color) in enumerate(sides):
                    ms, x = times[game]["sloppy"][(part + i) * len(times[game]["sloppy"]) // FRAMES], k * (w + 8)
                    sheet.paste(Image.open(f"{at[k]}/movie_{i:05d}.ppm"), (x, top))
                    d.text((x + 14, 6), f"{GAMES[game][0]}, {name.lower()}", font=small, fill=(240, 240, 240)); d.text((x + 14, 33), how, font=small, fill=(150, 150, 150))
                    d.text((x + w - 14, 8), f"{1000 / ms:.0f} FPS", font=big, fill=color, anchor="ra"); d.text((x + w - 240, 22), f"{ms:.1f} ms a frame", font=small, fill=(150, 150, 150), anchor="ra")
                made.stdin.write(sheet.tobytes())
                if part + i in (45, 145, 245):
                    sheet.save(f"{out}/{game}_{part + i}.png")
            for a in at:
                shutil.rmtree(a)
        made.stdin.close()
        if made.wait():
            sys.exit("FAILED: ffmpeg")
        print(f"{out}/{game}.mp4", flush=True)


def table(out):
    print("| | | Moments | A frame, on average | The slowest | Frames a second |\n|---|---|---|---|---|---|")
    for g in GAMES:
        for m, name in (("first", "First machine"), ("new", "New machine")):
            if not os.path.exists(f"{out}/{m}.json"):
                continue
            for s, t in json.load(open(f"{out}/{m}.json"))[g].items():
                ms = sum(t) / len(t)
                print(f"| {GAMES[g][0]} | {name}, {s} | {len(t)} | {ms:.1f} ms | {max(t):.1f} ms | {1000 / ms:.0f} |")


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) < 2 or a[0] not in ("time", "first", "film", "table") or (a[0] == "first" and len(a) != 3):
        sys.exit(__doc__)
    place = os.path.abspath(a[1])
    os.makedirs(place, exist_ok=True)
    if a[0] == "time":
        time_all(place, int(a[2]) if len(a) > 2 else 4, a[3] if len(a) > 3 else None)
    elif a[0] == "first":
        take_first(place, a[2])
    elif a[0] == "film":
        film(place, a[2] if len(a) > 2 else None)
    else:
        table(place)
