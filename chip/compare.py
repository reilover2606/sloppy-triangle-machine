#!/usr/bin/env python3
"""Doom, Quake and Quake III on the model: ten seconds of each, as on the branch `shaders`.

  chip/compare.py numbers OUT SETTING...        ten moments of each clip, at each setting
  chip/compare.py film OUT LEFT RIGHT [GAME]    every frame, side by side. Needs Pillow and ffmpeg

For settings, see dial() in chip/game.h. The benches come from make: see `make compare`."""
import concurrent.futures, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAMES = {
    "doom": ("Doom", ["build/freedoom-0.13.0/freedoom1.wad"], 700, ["-playdemo", "demo1"]),
    "quake": ("Quake", ["build/librequake-0.09/lite"], 30, open(HERE + "/chip/quake_walk.txt").read().split()),
    "quake3": ("Quake III", ["build/openarena/openarena-0.8.8", "baseoa"], 200, ["+demo", "demo088-test1"]),
}
NAMES = {"exact": "Exact", "old-sloppy": "Old machine, sloppy: 4x4 colors"}
FRAMES = 300


def run(out, game, options):
    os.makedirs(out, exist_ok=True)
    r = subprocess.run([f"{HERE}/build/{game}-bench", *GAMES[game][1], out, *options.split(), "--", *GAMES[game][3]], capture_output=True, text=True, errors="replace", cwd=HERE)
    if r.returncode or "FAILED" in r.stdout:
        sys.exit(f"FAILED: {game} {options}:\n{r.stdout[-500:]}")
    return r.stdout[re.search(rf"{game}, \d+ frames", r.stdout).start():]


def at_once(work):
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        return [f.result() for f in [pool.submit(*w) for w in work]]


def numbers(out, settings):
    for text in at_once([(run, out, g, f"frames 10 skip {GAMES[g][2] + 15} every 30 check try {' '.join(settings)}") for g in GAMES]):
        print(text)


def film(out, left, right, only=None):
    from PIL import Image, ImageDraw, ImageFont
    font = ImageFont.load_default(26)
    for game, (name, _, first, _) in GAMES.items():
        if only not in (None, game):
            continue
        at = [f"{out}/{game}-{s}" for s in (left, right)]
        said = at_once([(run, a, game, f"frames {FRAMES} skip {first} every 1 movie try {s}") for a, s in zip(at, (left, right))])
        labels = []
        for s, text in zip((left, right), said):
            n = re.search(r"\n" + re.escape(s) + r" +(.*)", text).group(1).split()
            labels.append(f"{name}   {NAMES.get(s, 'New machine, sloppy')}   {float(n[2]) * 1000:,.0f} visits, {n[-1]} off")
        both = f"{out}/{game}-both"
        os.makedirs(both, exist_ok=True)

        def pair(i):
            sheet = Image.new("RGB", (2024, 720), (16, 16, 16))
            for k in range(2):
                sheet.paste(Image.open(f"{at[k]}/movie_{i:05d}.ppm"), (k * 1016, 48))
                ImageDraw.Draw(sheet).text((k * 1016 + 14, 8), labels[k], font=font, fill=(240, 240, 240))
            sheet.save(f"{both}/{i:05d}.ppm")
        at_once([(pair, i) for i in range(FRAMES)])
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", "30", "-i", f"{both}/%05d.ppm", "-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p", "-movflags", "+faststart", f"{out}/{game}.mp4"], check=True)
        for d in (*at, both):
            shutil.rmtree(d)
        print(*labels, sep="\n", flush=True)


if __name__ == "__main__":
    if len(sys.argv) < 4 or sys.argv[1] not in ("numbers", "film") or (sys.argv[1] == "film" and len(sys.argv) not in (5, 6)):
        sys.exit(__doc__)
    place = os.path.abspath(sys.argv[2])
    numbers(place, sys.argv[3:]) if sys.argv[1] == "numbers" else film(place, *sys.argv[3:])
