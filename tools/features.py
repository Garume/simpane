"""Toolbar features end to end: screenshot, record, tools, logs. Usage: features.py SIMPANE UDID"""
import sys, time, os, glob, hashlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal
binary, udid = sys.argv[1], sys.argv[2]
failures = []
def check(name, ok, detail=""):
    print("%s %s%s" % ("ok  " if ok else "FAIL", name, (" — " + str(detail)) if detail else ""))
    if not ok: failures.append(name)
desktop = os.path.expanduser("~/Desktop")
def ours(ext): return set(glob.glob(os.path.join(desktop, "simpane * %s" % ext)))
t = FakeTerminal([binary, "view", udid], columns=110, rows=50)
check("first frame", t.wait_frames(1, 30)); time.sleep(1)
t.send(b"\x02"); time.sleep(1.5)        # start from the home screen
digest = lambda: hashlib.md5(t.screen_image().data).hexdigest()

before = ours("*.png"); t.press("Shot"); time.sleep(2.5)
new = ours("*.png") - before
check("Ctrl+S saves a screenshot to the Desktop", len(new) == 1 and os.path.getsize(next(iter(new))) > 10000, [os.path.basename(p) for p in new])
check("and says so", "Screenshot saved" in t.header(), t.header())
for path in new: os.remove(path)

before = ours("*.mov"); t.send(b"\x12"); time.sleep(1.0)
check("Ctrl+R starts recording (the header shows REC)", "REC 0:0" in t.header(), t.header())
time.sleep(3.0); t.send(b"\x12"); time.sleep(4.0)
new = ours("*.mov") - before
check("Ctrl+R again saves the movie to the Desktop", len(new) == 1 and os.path.getsize(next(iter(new))) > 1000, [os.path.basename(p) for p in new])
for path in new: os.remove(path)

# Tools: Clean status bar is the fourth row.
plain = digest()
t.send(b"\x14"); time.sleep(0.8); t.send(b"\x1b[B\x1b[B\x1b[B"); time.sleep(0.2); t.send(b"\r"); time.sleep(2.5)
check("tool: clean status bar changes the screen", digest() != plain and "9:41" in t.words(), [l.strip() for l in t.words().split("\n") if "status bar" in l][:1])
t.send(b"\r"); time.sleep(2.0)
check("tool: and restores it", any("Clean status bar" in l and "off" in l for l in t.words().split("\n")))
t.send(b"\x1b"); time.sleep(0.5)

# Panels are cards: a click on a row runs it.
t.send(b"\x14"); time.sleep(0.8)
t.press("row:Dark mode"); time.sleep(2.5)
check("a click on a Tools row runs it", any("Dark mode" in l and "on" in l for l in t.words().split("\n")), [l for l in t.layout().get("card", "").split("\n") if "Dark" in l])
t.press("row:Dark mode"); time.sleep(2.5)
t.send(b"\x1b"); time.sleep(0.5)
check("Esc closes the card", "Simulator tools" not in t.words())
# Too narrow for the side bar: the header's ⋯ opens the same actions as a list.
t.resize(16, 50); time.sleep(1.5)
check("a narrow pane drops the side bar and shows ⋯", 3 not in t.images and any(b["label"] == "More" for b in t.layout().get("buttons", [])))
t.press("More"); time.sleep(0.6)
check("⋯ lists the actions", "Actions" in t.layout().get("card", ""), t.layout().get("card", "")[:60])
t.press("row:Tools"); time.sleep(0.8)
check("and runs them", "Simulator tools" in t.layout().get("card", ""))
t.send(b"\x1b"); time.sleep(0.4)
t.resize(110, 50); time.sleep(1.5)

# Logs: beside the phone in a wide pane; the phone moves over and is redrawn.
rect = t.screen_rect()
t.send(b"\x0f"); time.sleep(3.0)
text = t.words()
check("Ctrl+O opens the logs panel", "Logs · all processes" in text and t.screen_rect() != rect, t.screen_rect())
check("log lines arrive", any(":" in l and "│" in l for l in text.split("\n")[5:40]))
t.send(b"\x0f"); time.sleep(1.0)
check("Ctrl+O closes it and the phone moves back", "Logs ·" not in t.words() and t.screen_rect() == rect)

# Focus mode and frame colour.
t.send(b"\x07"); time.sleep(0.8)
check("Ctrl+G hides the header and the side bar", 4 not in t.images and 3 not in t.images)
t.send(b"\x07"); time.sleep(0.8)
# The side bar folds to a handle and comes back; the phone gets the room.
rect = t.screen_rect(); wide = t.images[3].width
t.press("Hide side bar"); time.sleep(0.8)
check("the side bar folds to a handle", t.images[3].width < wide and "Show side bar" in str(open(t.layout_path).read()), t.images[3].width)
t.press("Show side bar"); time.sleep(0.8)
check("and opens again", t.images[3].width == wide and t.screen_rect() == rect, (t.images[3].width, wide))
t.send(b"\x07"); time.sleep(0.8)
t.send(b"\x07"); time.sleep(0.8)
check("exit", t.close() == 0)
check("terminal saw no malformed images", not t.errors, t.errors[:2])
print("ALL OK" if not failures else "FAILED: " + ", ".join(failures))
sys.exit(1 if failures else 0)
