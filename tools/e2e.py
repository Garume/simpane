"""End-to-end checks that need a booted simulator. Usage: e2e.py SIMPANE UDID OUTPUT_PREFIX"""
import sys, time, os, subprocess, hashlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal
binary, udid, out = sys.argv[1], sys.argv[2], sys.argv[3]
failures = []
def check(name, ok, detail=""):
    print("%s %s%s" % ("ok  " if ok else "FAIL", name, (" — " + str(detail)) if detail else ""))
    if not ok: failures.append(name)
def simctl(*args, **kw): return subprocess.run(["xcrun", "simctl"] + list(args), capture_output=True, text=True, **kw)

# 1. Cell-coordinate mouse (a terminal without pixel reports): a click still lands.
t = FakeTerminal([binary, "view", udid], columns=60, rows=50, pixel_mouse=False)
check("first frame without pixel mouse", t.wait_frames(1, 30)); time.sleep(1)
t.send(b"\x02"); time.sleep(1.5)        # start from the home screen
rx, ry, rw, rh = t.screen_rect()
before = hashlib.md5(t.screen_image().data).hexdigest()
t.click(int(rx + 0.845 * rw), int(ry + 0.485 * rh)); time.sleep(1.5)
check("click in cell coordinates opens Settings", hashlib.md5(t.screen_image().data).hexdigest() != before)
t.send(b"\x02"); time.sleep(1.5)
check("clean exit", t.close() == 0)

# 2. Typing in bursts: every burst arrives once, in order, with keys in between.
t = FakeTerminal([binary, "view", udid], columns=60, rows=50)
check("first frame", t.wait_frames(1, 30)); time.sleep(1)
rx, ry, rw, rh = t.screen_rect()
t.drag(int(rx + 0.5 * rw), int(ry + 0.4 * rh), int(rx + 0.5 * rw), int(ry + 0.6 * rh), seconds=0.25); time.sleep(1.5)   # Spotlight
for burst in ["one ", "two ", "three ", "四 ", "five"]:
    t.send(burst); time.sleep(0.03)
t.send(b"\x7f"); time.sleep(0.02); t.send("E!")
time.sleep(2.5)
simctl("io", udid, "screenshot", "--type=png", out + "-typing.png")

# 3. The simulator shuts down and boots again: the viewer waits, then comes back by itself.
frames = t.frames
simctl("shutdown", udid); time.sleep(2.5)
text = t.words() + t.header()
check("shows that it is off after shutdown", "OFF" in t.header() and "is shut down" in text, t.header())
check("the last frame stays, dimmed", t.screen_image() is not None and 7 in t.images)
simctl("boot", udid); simctl("bootstatus", udid, "-b", timeout=120)
came_back = False
for _ in range(100):
    time.sleep(0.2)
    if t.frames > frames and ("LIVE" in t.header() or "IDLE" in t.header()): came_back = True; break
check("frames resume after boot", came_back, "frames %d -> %d" % (frames, t.frames))
# bootstatus returns before SpringBoard can take touches; wait until it can start an app.
for _ in range(90):
    if subprocess.run(["xcrun", "simctl", "launch", udid, "com.apple.Preferences"], capture_output=True).returncode == 0: break
    time.sleep(2)
subprocess.run(["xcrun", "simctl", "terminate", udid, "com.apple.Preferences"], capture_output=True)
time.sleep(3)
# Input works on the new boot too (the HID client was rebuilt).
rx, ry, rw, rh = t.screen_rect()
before = hashlib.md5(t.screen_image().data).hexdigest()
t.click(int(rx + 0.845 * rw), int(ry + 0.485 * rh)); time.sleep(2.0)
check("touch works after the reboot", hashlib.md5(t.screen_image().data).hexdigest() != before)
t.send(b"\x02"); time.sleep(1.5)
check("clean exit after reconnect", t.close() == 0)
check("terminal saw no malformed images", not t.errors, t.errors[:2])
print("ALL OK" if not failures else "FAILED: " + ", ".join(failures))
sys.exit(1 if failures else 0)
