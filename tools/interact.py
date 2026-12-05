"""Mouse, wheel, keys, panels, resize and zoom, end to end. Usage: interact.py SIMPANE UDID OUTPUT_PREFIX

Expects a freshly created iPhone simulator on its first home screen page (Settings bottom right)."""
import sys, time, os, hashlib, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal
binary, udid, out = sys.argv[1], sys.argv[2], sys.argv[3]
extra = sys.argv[4:]
t = FakeTerminal([binary, "view", udid, "--stats"] + extra, columns=80, rows=50)
assert t.wait_frames(1, timeout=6), "no first frame"
time.sleep(1.0)
t.send(b"\x02"); time.sleep(1.5)        # start from the home screen
rx, ry, rw, rh = t.screen_rect()
def at(nx, ny): return int(rx + nx * rw), int(ry + ny * rh)
def digest():
    image = t.screen_image()
    return hashlib.md5(image.data).hexdigest()[:8] if image else None
results = []
def step(name, action, settle=1.2, expect_change=True):
    before, frames = digest(), t.frames
    action(); time.sleep(settle)
    after = digest()
    changed = before != after
    results.append((name, changed == expect_change))
    print("%-34s %s  frames +%d  %s" % (name, "changed" if changed else "same   ", t.frames - frames, "ok" if changed == expect_change else "UNEXPECTED"))

step("click Settings icon", lambda: t.click(*at(0.845, 0.485)))
t.composite(out + "-settings.png", scale=0.5)
# The idle check runs on Settings, which is still once it has loaded; a home screen has live widgets.
began = quiet_since = time.time(); frames = t.frames
while time.time() - quiet_since < 2.0 and time.time() - began < 40:
    time.sleep(0.25)
    if t.frames != frames: frames, quiet_since = t.frames, time.time()
step("idle 2 s draws nothing", lambda: None, settle=2.0, expect_change=False)
step("wheel down x12 (scroll)", lambda: t.wheel(*at(0.5, 0.5), up=False, count=12))
step("wheel up x12 (scroll back)", lambda: t.wheel(*at(0.5, 0.5), up=True, count=12))
step("drag up (scroll list)", lambda: t.drag(*at(0.5, 0.7), *at(0.5, 0.3), seconds=0.3))
step("drag from bottom edge (go home)", lambda: t.drag(*at(0.5, 0.985), *at(0.5, 0.55), seconds=0.2, steps=20), settle=1.8)
home = digest()
step("click Settings again", lambda: t.click(*at(0.845, 0.485)), settle=1.5)
step("Ctrl+B (Home button)", lambda: t.send(b"\x02"), settle=1.8)
t.click(*at(0.845, 0.485)); time.sleep(1.5)
step("Home button in the side bar", lambda: t.press("Home"), settle=1.8)
# The home animation can outlast the settle time; wait for quiet so only the click is measured.
began = quiet_since = time.time(); frames = t.frames
while time.time() - quiet_since < 1.0 and time.time() - began < 10:
    time.sleep(0.2)
    if t.frames != frames: frames, quiet_since = t.frames, time.time()
step("click outside the phone", lambda: t.click(5, 400), expect_change=False)
# Panels: text only, the screen must not change.
t.send(b"\x14"); time.sleep(0.5); tools_text = t.words()
print("tools panel shown:", "Simulator tools" in tools_text, "| rows:", t.layout().get("card", "").split("\n")[1:5])
t.send(b"\x1b"); time.sleep(0.3)
print("tools panel closed:", "Simulator tools" not in t.words())
t.send(b"\x10"); time.sleep(1.0); device = next(line.split(" (")[0].strip() for line in subprocess.run(["xcrun", "simctl", "list", "devices"], capture_output=True, text=True).stdout.splitlines() if udid in line)
menu = t.words()
step_ok = "Booted simulators" in menu and sum(1 for line in menu.split("\n")[1:] if device in line) >= 1
results.append(("simulator menu", step_ok)); print("simulator menu lists this device (%s):" % device, step_ok); t.send(b"\x1b"); time.sleep(0.3)
t.send(b"\x06"); time.sleep(0.4); print("frame picker shown:", "Cosmic Orange" in t.words())
bodies = sum(1 for c in t.commands if c.get("i") == "1" and c.get("a") == "T")
t.send(b"\x1b[B"); time.sleep(0.5)
print("moving in the picker redraws the body:", sum(1 for c in t.commands if c.get("i") == "1" and c.get("a") == "T") > bodies)
t.send(b"\x1b"); time.sleep(0.4)
# Typing: open Spotlight (pull down on the home screen), type, and look at the simulator.
t.drag(*at(0.5, 0.4), *at(0.5, 0.6), seconds=0.25); time.sleep(1.5)
step("type text (paste)", lambda: t.send("hello テスト @_~"), settle=1.5)
subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", "--type=png", out + "-typed.png"], capture_output=True)
step("Backspace x3", lambda: t.send(b"\x7f\x7f\x7f"), settle=0.8)
t.send(b"\x02"); time.sleep(1.5); t.send(b"\x02"); time.sleep(1.5)
t.send(b"\x0e"); time.sleep(1.3); stats = t.words()
print("timing panel:"); print("\n".join(" │ " + l for l in t.layout().get("card", "").split("\n")))
t.send(b"\x0e"); time.sleep(0.5)
# Resize: the phone must be redrawn to fit.
t.resize(40, 30); time.sleep(1.0)
print("after resize to 40x30 screen rect:", t.screen_rect(), "text rows:", len([l for l in t.text().split("\n") if l.strip()]))
t.composite(out + "-small.png", scale=0.5)
t.resize(60, 50); time.sleep(1.0)
# Zoom in with the side bar button.
t.press("Zoom in"); time.sleep(0.8)
zoomed = t.screen_rect()
results.append(("zoom in", zoomed[3] > rh)); print("zoom in makes the phone larger:", zoomed[3] > rh, zoomed)
t.composite(out + "-zoom.png", scale=0.5)
status = t.close()
print("exit status:", status, "| terminal errors:", t.errors[:3])
print("ALL STEPS OK" if all(ok for _, ok in results) else "FAILED: " + ", ".join(n for n, ok in results if not ok))
sys.exit(0 if all(ok for _, ok in results) and status == 0 else 1)
