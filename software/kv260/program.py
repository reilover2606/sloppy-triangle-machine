# Makes the KV260's program, build/board/sloppy.elf, with AMD's Vitis. Run it in
# the repository's folder, after vivado/build.tcl:
#
#   vitis -s software/kv260/program.py
import glob, os, shutil, subprocess, sys, time, zipfile

# Every path gets forward slashes, also on Windows. Some of the tools inside Vitis
# take the \b in C:\build for a special character.
def path(*parts):
    return os.path.join(*parts).replace("\\", "/")

def find(*parts):
    return [path(p) for p in glob.glob(path(*parts), recursive=True)]

root = path(os.getcwd())
xsa = path(root, "build/vivado/sloppy.xsa")
out = path(root, "build/board")
if not os.path.exists(path(root, "software/demo.c")):
    sys.exit("Run this in the repository's folder.")
if not os.path.exists(xsa):
    sys.exit("There is no build/vivado/sloppy.xsa yet. Run vivado/build.tcl first.")
with zipfile.ZipFile(xsa) as z:
    settings = [n for n in z.namelist() if os.path.basename(n) == "psu_init.tcl"]
    if not settings:
        sys.exit("sloppy.xsa has no psu_init.tcl in it.")
    settings = z.read(settings[0])
import vitis

# Short names, because Windows allows only 260 letters and Vitis adds many of its
# own. A failed run can leave Vitis holding on to its folder; then take another.
for n in range(1, 100):
    work = path(root, "build/w%d" % n)
    shutil.rmtree(work, ignore_errors=True)
    if not os.path.exists(work):
        break
os.makedirs(work)
source = path(out, "source")                  # everything the program needs, in one folder
shutil.rmtree(source, ignore_errors=True)
os.makedirs(source, exist_ok=True)
for file in find(root, "software/*.[ch]") + find(root, "software/kv260/*.[ch]"):
    with open(file) as f:
        text = f.read().replace('#include "../demo.h"', '#include "demo.h"')
    with open(path(source, os.path.basename(file)), "w") as f:
        f.write(text)

# When Vitis can't read the design: is Vitis all there, and what does its reader say
# when it runs by itself?
def examine():
    home = path(os.environ.get("XILINX_VITIS") or os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(vitis.__file__)))))
    print("\n--- Vitis in %s" % home)
    reader = find(home, "bin/sdtgen.bat" if os.name == "nt" else "bin/sdtgen")
    for what, there in (("design reader", reader), ("AMD's drivers", find(home, "data/embeddedsw/XilinxProcessorIPLib")),
                        ("compiler", find(home, "gnu/aarch64/**/aarch64-none-elf-gcc*"))):
        print("%-14s %s" % (what, "found" if there else "MISSING"))
    print("%-14s %.0f GB free" % ("disk", shutil.disk_usage(root).free / 1e9))
    print("%-14s %.1f MB" % ("sloppy.xsa", os.path.getsize(xsa) / 1e6))
    if reader:
        print("\n--- %s, by itself" % reader[0])
        try:
            done = subprocess.run([os.path.normpath(reader[0]), "-xsa", xsa, "-dir", path(work, "sdt")], cwd=work, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
            print("\n".join(l[:400] for l in done.stdout.decode(errors="replace").splitlines()[-40:]))
            print("It ended with code %d and made %d files." % (done.returncode, len(find(work, "sdt/**/*.dts*"))))
        except Exception as error:
            print("It didn't run: %s" % error)

# When our program doesn't build: build it again, showing just the compiler's complaints.
def complaints():
    cache = path(work, "sloppy/build/CMakeCache.txt")
    if not os.path.exists(cache):
        return False
    with open(cache, errors="replace") as f:
        make = [l.split("=", 1)[1].strip() for l in f if l.startswith("CMAKE_MAKE_PROGRAM:")]
    if not make:
        return False
    try:
        done = subprocess.run([make[0], "-k", "0"], cwd=path(work, "sloppy/build"), stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
    except Exception as error:
        print("Couldn't build it again: %s" % error)
        return False
    lines = [l[-300:] for l in done.stdout.decode(errors="replace").splitlines()
             if any(w in l for w in ("error:", "undefined reference", "multiple definition", "cannot find", "overflowed", "will not fit"))]
    print("\n--- What the compiler says\n" + "\n".join(lines[:40]))
    return bool(lines)

# Vitis itself often says only that something failed. The reason is in its logs.
began = time.time()
def finish():
    print("==================================================\nPlease send everything between the double lines.")
    try:
        vitis.dispose()
    finally:
        sys.exit(1)
def explain(step, error):
    print("\n==================================================")
    print("Failed while %s: %s" % (step, error))
    if step == "building the program" and complaints():
        finish()
    logs = []
    for place in (path(work, "**/*.log"), path(work, "**/.*/**/*.log"), path(root, "*.log"), path(root, "logs/*.log"),
                  path(os.path.expanduser("~"), ".Xilinx/Vitis/**/*.log")):
        logs += find(place)
    logs = [l for l in set(logs) if os.path.getmtime(l) >= began - 5]
    for log in sorted(logs, key=os.path.getmtime)[-6:]:
        with open(log, errors="replace") as f:
            lines = f.read().splitlines()
        wrong = [i for i, l in enumerate(lines) if any(w in l.lower() for w in ("error", "exception", "traceback", "failed", "cannot"))]
        show = sorted({j for i in wrong[-8:] for j in range(max(0, i - 2), min(len(lines), i + 5))} | set(range(max(0, len(lines) - 5), len(lines))))
        print("\n--- %s" % log)
        for j in show:
            print(lines[j][:400])
    if not logs:
        print("Found no logs in %s" % work)
    installer = [l for l in find(os.path.expanduser("~"), ".Xilinx/xinstall/*.log") if os.path.getmtime(l) >= began - 600]
    if installer:
        print("\nAMD's INSTALLER WAS ACTIVE in the last 10 minutes. Let it finish before trying again.")
    if step == "reading the design":
        examine()
    finish()

step = "starting Vitis"
try:
    client = vitis.create_client()
    client.set_workspace(path=work)
    step = "reading the design"
    platform = client.create_platform_component(name="kv260", hw_design=xsa, os="standalone", cpu="psu_cortexa53_0")
    step = "building AMD's drivers"
    platform.build()
    found = find(work, "kv260/export/**/*.xpfm")
    if not found:
        raise Exception("there is no platform file")
    step = "building the program"
    program = client.create_app_component(name="sloppy", platform=found[0], domain="standalone_psu_cortexa53_0",
                                          template="empty_application")
    program.import_files(from_loc=source, files=sorted(os.listdir(source)), dest_dir_in_cmp="src")
    program.build()
    elf = find(work, "sloppy/**/*.elf")
    if not elf:
        raise Exception("there is no .elf file")
except Exception as error:
    explain(step, error)

shutil.copy(elf[0], path(out, "sloppy.elf"))
with open(path(out, "psu_init.tcl"), "wb") as f:      # the processor's settings, which run.tcl loads first
    f.write(settings)
vitis.dispose()
print("\nBuilt build/board/sloppy.elf")
