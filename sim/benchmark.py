#!/usr/bin/env python3
"""Doom, Quake and Quake III on the machine, exact and sloppy: how fast, how different, and side by side as videos.

  sim/benchmark.py time OUT [JOBS [GAME]]     the circuit draws 10 moments of each clip at each setting, and checks every pixel
  sim/benchmark.py film OUT [JOBS [GAME]]     the answer key draws every frame of the clips, and ffmpeg makes videos of them; do time first
  sim/benchmark.py table OUT                  what came out

The games and their benches come from make: see `make benchmark`. All clips are 10 seconds at 30 frames a second, in 1008 by 672."""
import concurrent.futures, glob, json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WALK = open(HERE + "/sim/quake_walk.txt").read().split()
GAMES = {  # bench, what it needs, first frame, what the game is told
    "doom": ("Doom", "build/doom-recipes/bench", ["build/freedoom-0.13.0/freedoom1.wad"], 700, ["-playdemo", "demo1"]),
    "quake": ("Quake", "build/quake-recipes/bench", ["build/librequake-0.09/lite"], 30, WALK),
    "quake3": ("Quake III", "build/quake3-recipes-bench/bench", ["build/openarena/openarena-0.8.8", "baseoa"], 200, ["+demo", "demo088-test1"]),
}
SETTINGS = {
    "exact": ("Exact", "budget 0"),
    "gentle": ("Gentle: 1 pixel, 2x2 colors", "budget 16 colors light"),
    "sloppy": ("Sloppy: 4 pixels, 4x4 colors", "budget 64 colors light"),
}
FRAMES, SAMPLES = 300, 10


def run(out, game, setting, name, options):
    _, bench, needs, _, told = GAMES[game]
    at = f"{out}/{game}-{setting}{name}"
    os.makedirs(at, exist_ok=True)
    with open(at + ".log", "w") as log:
        code = subprocess.run([HERE + "/" + bench, *needs, at, *options.split(), "--", *told], stdout=log, stderr=log, cwd=HERE).returncode
    text = open(at + ".log", errors="replace").read()
    if code or "FAILED" in text:
        sys.exit(f"FAILED: {game}, {setting}:\n{text[-600:]}")
    return at, text


def in_parallel(jobs, work):
    with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
        all_of_it = [pool.submit(*w) for w in work]
        for f in concurrent.futures.as_completed(all_of_it):
            if f.exception():                # no need to wait for the rest
                pool.shutdown(wait=False, cancel_futures=True)
                raise f.exception()
        return [f.result() for f in all_of_it]


def earlier(out, what):
    at = f"{out}/{what}.json"
    return json.load(open(at)) if os.path.exists(at) else {}


def time_all(out, jobs, some):
    def one(game, setting, sample):
        skip = GAMES[game][3] + sample * FRAMES // SAMPLES + FRAMES // SAMPLES // 2
        _, text = run(out, game, setting, f"-t{sample}", f"frames 1 skip {skip} {SETTINGS[setting][1]}")
        if "every pixel is right" not in text:
            sys.exit(f"FAILED: {game}, {setting}: not checked")
        n = re.search(r"(\d+) triangles, +(\d+) depth tests, +(\d+) colors, +(\d+) lights, +(\d+) see-through, +(\d+) blocks read, +([\d.]+) ms", text).groups()
        print(game, setting, skip, n[-1], "ms", flush=True)
        return game, setting, dict(zip(("triangles", "tests", "colors", "lights", "layers", "blocks", "ms"), map(float, n)))
    # the longest first
    work = [(one, g, s, i) for g in reversed(some) for s in SETTINGS for i in range(SAMPLES)]
    times = {**earlier(out, "times"), **{g: {s: [] for s in SETTINGS} for g in some}}
    for g, s, n in in_parallel(jobs, work):
        times[g][s].append(n)
    json.dump(times, open(out + "/times.json", "w"), indent=1)


def average(times, what):
    return sum(t[what] for t in times) / len(times)


def film(out, jobs, some):
    from PIL import Image, ImageChops, ImageDraw, ImageFont, ImageStat
    times = json.load(open(out + "/times.json"))
    font = ImageFont.load_default(26)
    off = earlier(out, "off")
    for game in some:
        name, _, _, first, _ = GAMES[game]
        shown = ["exact", "sloppy"]
        at = dict(zip(SETTINGS, [a for a, _ in in_parallel(jobs, [(run, out, game, s, "-film", f"frames 1 skip {first} movie 1 quick every {FRAMES - 1} frames 2 {o}") for s, (_, o) in SETTINGS.items()])]))
        sheets = out + "/both"
        os.makedirs(sheets, exist_ok=True)
        def pair(i):
            pictures = {s: Image.open(f"{at[s]}/movie_{i:05d}.ppm") for s in SETTINGS}
            w, h = pictures["exact"].size
            sheet = Image.new("RGB", (2 * w + 8, h + 48), (16, 16, 16))
            for k, s in enumerate(shown):
                ms = average(times[game][s], "ms")
                sheet.paste(pictures[s], (k * (w + 8), 48))
                ImageDraw.Draw(sheet).text((k * (w + 8) + 14, 8), f"{name}   {SETTINGS[s][0]}   {ms:.1f} ms a picture, {1000 / ms:.0f} a second", font=font, fill=(240, 240, 240))
            sheet.save(f"{sheets}/{i:05d}.ppm")
            return {s: sum(ImageStat.Stat(ImageChops.difference(pictures["exact"], pictures[s])).mean) / 3 / 2.55 for s in SETTINGS}
        d = in_parallel(jobs, [(pair, i) for i in range(FRAMES)])
        off[game] = {s: sum(x[s] for x in d) / len(d) for s in SETTINGS}
        for i in (60, 150, 240):
            Image.open(f"{sheets}/{i:05d}.ppm").save(f"{out}/{game}_{i}.png")
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", "30", "-i", f"{sheets}/%05d.ppm", "-c:v", "libx264", "-preset", "slow", "-crf", "21", "-pix_fmt", "yuv420p", "-movflags", "+faststart", f"{out}/{game}.mp4"], check=True)
        for d in (*at.values(), sheets):
            shutil.rmtree(d)
        print(game, off[game], flush=True)
    json.dump(off, open(out + "/off.json", "w"), indent=1)


def table(out):
    times = json.load(open(out + "/times.json"))
    off = json.load(open(out + "/off.json")) if os.path.exists(out + "/off.json") else {}
    print("| | | Average | Worst | A second | Colors looked up | Lights | Texture blocks read | Away from exact |\n|---|---|---|---|---|---|---|---|---|")
    for g in GAMES:
        for s in SETTINGS:
            t = times[g][s]
            ms = average(t, "ms")
            print(f"| {GAMES[g][0]} | {SETTINGS[s][0]} | {ms:.1f} ms | {max(x['ms'] for x in t):.1f} ms | {1000 / ms:.0f} | {round(average(t, 'colors'), -3):,.0f} | {round(average(t, 'lights'), -3):,.0f} | {average(t, 'blocks'):,.0f} | {off.get(g, {}).get(s, 0):.1f}% |")


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in ("time", "film", "table"):
        sys.exit(__doc__)
    place, jobs = os.path.abspath(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) > 3 else 3
    some = sys.argv[4:5] or list(GAMES)
    os.makedirs(place, exist_ok=True)
    {"time": lambda: time_all(place, jobs, some), "film": lambda: film(place, jobs, some), "table": lambda: table(place)}[sys.argv[1]]()
