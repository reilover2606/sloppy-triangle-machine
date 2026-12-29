#!/usr/bin/env python3
"""Doom, Quake and Quake III on the circuit: how long a frame takes, and videos of that.

  chip/benchmark.py time OUT [JOBS [GAME]]    30 moments of each clip on the circuit, every pixel checked. Skips settings that OUT has already
  chip/benchmark.py film OUT [GAME [PAIR]]    every frame, several settings side by side, with frames a second as they were at the last of those moments. Needs the times, Pillow and ffmpeg.
                                              PAIR: all-four, for exact and sloppy colors with exact and wobbly triangles, or wobbly, for how far off corners may be, six at once and smaller, or sloppiness, for exact and sloppy (what it does by itself), or textures, for whole and squeezed ones
  chip/benchmark.py table OUT                 what came out

Clips are 10 seconds at 30 frames a second, in 1024x768. The benches come from make: see `make benchmark`."""
import concurrent.futures, json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAMES = {  # name, what it needs, first frame, what the game is told
    "doom": ("Doom", ["build/freedoom-0.13.0/freedoom1.wad"], 700, ["-playdemo", "demo1"]),
    "quake": ("Quake", ["build/librequake-0.09/lite"], 30, open(HERE + "/chip/quake_walk.txt").read().split()),
    "quake3": ("Quake III", ["build/openarena/openarena-0.8.8", "baseoa"], 200, ["+demo", "demo088-test1"]),
}
NEW = {  # name: setting, and what else the bench is told
    "whole, blended, exact": ("exact-blend", "unsqueezed"), "whole, blended, sloppy": ("mask-24-chip-blend", "unsqueezed"), "whole, nearest, sloppy": ("mask-24-chip", "unsqueezed"),
    "squeezed, blended, exact": ("exact-blend", ""), "squeezed, blended, sloppy": ("mask-24-chip-blend", ""),
    **{f"the same, corners up to {n} px off": (f"mask-24-chip-blend-wobbly{n}", "") for n in (1, 2, 4, 8, 16)}, "squeezed, blended, exact, corners up to 2 px off": ("exact-blend-wobbly2", "")}
ORANGE, GREEN = (255, 170, 90), (120, 230, 140)
PAIRS = {  # for each side: name, what's under it, setting, color
    "sloppiness": [("exact", "nothing is left wrong. Blended, squeezed textures. 256 MHz", "squeezed, blended, exact", ORANGE), ("sloppy", "budget 24. Blended, squeezed textures. 256 MHz", "squeezed, blended, sloppy", GREEN)],
    "wobbly": [("corners exact", "sloppy colors", "squeezed, blended, sloppy", GREEN)] + [(f"corners {n} px off", "sloppy colors", f"the same, corners up to {n} px off", ORANGE) for n in (1, 2, 4, 8, 16)],
    "all-four": [("exact colors, exact triangles", "", "squeezed, blended, exact", GREEN), ("sloppy colors, exact triangles", "colors up to 24 of 255 off", "squeezed, blended, sloppy", GREEN),
                 ("exact colors, wobbly triangles", "corners up to 2 pixels off", "squeezed, blended, exact, corners up to 2 px off", ORANGE), ("sloppy colors, wobbly triangles", "colors up to 24 of 255 off, corners up to 2 pixels", "the same, corners up to 2 px off", ORANGE)],
    "textures": [("whole textures", "blended, sloppy, budget 24. 256 MHz", "whole, blended, sloppy", ORANGE), ("squeezed textures", "blended, sloppy, budget 24. 256 MHz", "squeezed, blended, sloppy", GREEN)],
}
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

    def chunk(game, i, how):
        todo = {s: t for s, (t, h) in NEW.items() if h == how and s not in times.get(game, {})}
        if not todo:
            return game, i, {}
        at, text = run(out, f"new-{game}-{i}-{how}", f"{HERE}/build/{game}-circuit-bench", game, f"frames {CHUNK} skip {GAMES[game][2] + i * EVERY} every {EVERY} time {how} try {' '.join(todo.values())}")
        got = {s: [float(m) for m in re.findall(rf"^time {t} \d+ ([\d.]+) ms", text, re.M)] for s, t in todo.items()}
        shutil.rmtree(at)
        print(game, i, *(f"{s}: {' '.join(map(str, t))}" for s, t in got.items()), flush=True)
        return game, i, got

    with concurrent.futures.ThreadPoolExecutor(jobs) as pool:              # the longest first
        done = [f.result() for f in [pool.submit(chunk, g, i, h) for g in reversed([only] if only else list(GAMES)) for i in range(0, MOMENTS, CHUNK) for h in ("unsqueezed", "")]]
    for game, i, got in done:
        for s, t in got.items():
            if len(t) != CHUNK:
                sys.exit(f"FAILED: {game} has {len(t)} times, not {CHUNK}")
            times.setdefault(game, {}).setdefault(s, [0] * MOMENTS)[i:i + CHUNK] = t
    json.dump(times, open(file, "w"), indent=1)


def film(out, only, pair):
    from PIL import Image, ImageDraw, ImageFont
    big, small = ImageFont.load_default(40), ImageFont.load_default(22)
    times = json.load(open(f"{out}/new.json"))
    sides = PAIRS[pair]
    for game in [only] if only else GAMES:
        w, h, top, wide = *((1024, 768) if len(sides) <= 4 else (768, 576)), 64, 2 if len(sides) <= 4 else 3
        full = wide * (w + 8) - 8, (len(sides) + wide - 1) // wide * (h + top)
        made = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "%dx%d" % full, "-framerate", "30", "-i", "-", "-c:v", "libx264", "-preset", "medium",
                                 "-crf", "20", "-pix_fmt", "yuv420p", "-movflags", "+faststart", f"{out}/{game}-{pair}.mp4"], stdin=subprocess.PIPE)
        for part in range(0, FRAMES, 50):                                 # a few at a time: they're large
            def draw(side):
                setting, how = NEW[side[2]]
                return run(out, f"film-{game}-{pair}-{setting}-{how}", f"{HERE}/build/{game}-bench", game, f"frames 50 skip {GAMES[game][2] + part} every 1 movie {how} try {setting}")[0]
            with concurrent.futures.ThreadPoolExecutor(4) as pool:
                at = list(pool.map(draw, sides))
            for i in range(50):
                sheet = Image.new("RGB", full, (16, 16, 16)); d = ImageDraw.Draw(sheet)
                for k, (name, how, setting, color) in enumerate(sides):
                    ms, x, y = times[game][setting][(part + i) * MOMENTS // FRAMES], k % wide * (w + 8), k // wide * (h + top)
                    one = Image.open(f"{at[k]}/movie_{i:05d}.ppm")
                    sheet.paste(one if one.size == (w, h) else one.resize((w, h), Image.LANCZOS), (x, y + top))
                    d.text((x + 14, y + 6), f"{GAMES[game][0]}, {name}", font=small, fill=(240, 240, 240)); d.text((x + 14, y + 33), how, font=small, fill=(150, 150, 150))
                    d.text((x + w - 14, y + 8), f"{1000 / ms:.0f} FPS", font=big, fill=color, anchor="ra"); d.text((x + w - 240, y + 22), f"{ms:.1f} ms a frame", font=small, fill=(150, 150, 150), anchor="ra")
                made.stdin.write(sheet.tobytes())
                if part + i in (45, 145, 245):
                    sheet.save(f"{out}/{game}-{pair}_{part + i}.png")
            for a in at:
                shutil.rmtree(a)
        made.stdin.close()
        if made.wait():
            sys.exit("FAILED: ffmpeg")
        print(f"{out}/{game}-{pair}.mp4", flush=True)


def table(out):
    print("| | Textures | A frame, on average | The slowest | Frames a second |\n|---|---|---|---|---|")
    for g, settings in json.load(open(f"{out}/new.json")).items():
        for s, t in settings.items():
            ms = sum(t) / len(t)
            print(f"| {GAMES[g][0]} | {s} | {ms:.1f} ms | {max(t):.1f} ms | {1000 / ms:.0f} |")


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) < 2 or a[0] not in ("time", "film", "table"):
        sys.exit(__doc__)
    place = os.path.abspath(a[1])
    os.makedirs(place, exist_ok=True)
    if a[0] == "time":
        time_all(place, int(a[2]) if len(a) > 2 else 4, a[3] if len(a) > 3 else None)
    elif a[0] == "film":
        film(place, a[2] if len(a) > 2 else None, a[3] if len(a) > 3 else "sloppiness")
    else:
        table(place)
