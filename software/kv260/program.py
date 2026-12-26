# Makes the KV260's program, build/board/sloppy.elf, with AMD's Vitis. Run it in
# the repository's folder, after vivado/build.tcl:
#
#   vitis -s software/kv260/program.py
import glob, os, shutil, sys, zipfile

root = os.getcwd()
xsa = os.path.join(root, "build", "vivado", "sloppy.xsa")
out = os.path.join(root, "build", "board")
if not os.path.exists(os.path.join(root, "software", "demo.c")):
    sys.exit("Run this in the repository's folder.")
if not os.path.exists(xsa):
    sys.exit("There is no build/vivado/sloppy.xsa yet. Run vivado/build.tcl first.")
import vitis

work = os.path.join(out, "work")
if os.path.isdir(work):
    shutil.rmtree(work)
os.makedirs(work)
source = os.path.join(out, "source")          # everything the program needs, in one folder
shutil.rmtree(source, ignore_errors=True)
os.makedirs(source)
for file in glob.glob(os.path.join(root, "software", "*.[ch]")) + glob.glob(os.path.join(root, "software", "kv260", "*.[ch]")):
    with open(file) as f:
        text = f.read().replace('#include "../demo.h"', '#include "demo.h"')
    with open(os.path.join(source, os.path.basename(file)), "w") as f:
        f.write(text)

client = vitis.create_client()
client.set_workspace(path=work)
platform = client.create_platform_component(name="kv260", hw_design=xsa, os="standalone", cpu="psu_cortexa53_0")
platform.build()
found = glob.glob(os.path.join(work, "kv260", "export", "**", "*.xpfm"), recursive=True)
if not found:
    sys.exit("Vitis didn't make the platform. The reason is in the messages above.")
program = client.create_app_component(name="sloppy", platform=found[0], domain="standalone_psu_cortexa53_0",
                                      template="empty_application")
program.import_files(from_loc=source, files=sorted(os.listdir(source)), dest_dir_in_cmp="src")
program.build()

elf = glob.glob(os.path.join(work, "sloppy", "**", "*.elf"), recursive=True)
if not elf:
    sys.exit("The program didn't build. The reason is in the messages above.")
shutil.copy(elf[0], os.path.join(out, "sloppy.elf"))
# the settings for the chip's processor side, which run.tcl loads first
with zipfile.ZipFile(xsa) as z:
    name = [n for n in z.namelist() if os.path.basename(n) == "psu_init.tcl"]
    if not name:
        sys.exit("sloppy.xsa has no psu_init.tcl in it.")
    with open(os.path.join(out, "psu_init.tcl"), "wb") as f:
        f.write(z.read(name[0]))
vitis.dispose()
print("\nBuilt build/board/sloppy.elf")
