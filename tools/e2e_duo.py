"""iPhone Duo end to end: the screen in use is shown, touches reach it, and Fold switches screens.
Usage: e2e_duo.py SIMPANE UDID [OUTPUT_PREFIX]. Needs a booted iPhone Duo (Xcode 27)."""
import sys, time, os, hashlib, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal
binary, udid = sys.argv[1], sys.argv[2]
out = sys.argv[3] if len(sys.argv) > 3 else None
failures = []
def check(name, ok, detail=""):
    print("%s %s%s" % ("ok  " if ok else "FAIL", name, (" — " + str(detail)) if detail else ""))
    if not ok: failures.append(name)

t = FakeTerminal([binary, "view", udid], columns=80, rows=50)
check("first frame", t.wait_frames(1, 30)); time.sleep(2)
def digest(): return hashlib.md5(t.screen_image().data).hexdigest()
def aspect():
    _, _, w, h = t.screen_rect(); return w / h
# The cover is 0.687 wide for its height; the inner screen 0.703 in portrait, 1.424 in landscape.
def is_cover(): return abs(aspect() - 1398 / 2034) < 0.007
def shot(name):
    if out: t.composite("%s-%s.png" % (out, name))
def fold_row():
    lines = [l for l in t.layout().get("card", "").split("\n") if "Fold" in l]
    return lines[0].strip() if lines else ""
def open_tools():
    for _ in range(3):
        t.send(b"\x14"); time.sleep(1)
        if fold_row(): return True
        t.send(b"\x1b"); time.sleep(0.5)
    return False
def fold():
    open_tools()
    before = fold_row()
    t.press("row:Fold"); time.sleep(4)
    t.send(b"\x1b"); time.sleep(0.5)
    return before
def settings_running():
    out = subprocess.run(["xcrun", "simctl", "spawn", udid, "launchctl", "list"], capture_output=True, text=True).stdout
    return any("com.apple.Preferences" in l and not l.startswith("-") for l in out.split("\n"))
def touch_works(at):
    """Taps the search button in the home screen's bottom-right corner and types: the text only
    changes the screen when the tap focused the search field, so a tap that missed the button
    (on the landscape inner screen, one not turned back with the picture) changes nothing. Pressing
    Return opens Settings once Spotlight has indexed it, which a brand-new simulator has not.
    Independent of where the icons happen to be on this simulator."""
    for attempt in range(2):
        subprocess.run(["xcrun", "simctl", "terminate", udid, "com.apple.Preferences"], capture_output=True)
        t.send(b"\x02"); time.sleep(2.5)                   # home screen
        rx, ry, rw, rh = t.screen_rect()
        t.click(int(rx + at[0] * rw), int(ry + at[1] * rh)); time.sleep(2.5)
        before = digest()
        t.send("Settings"); time.sleep(2.5)
        typed = digest() != before
        t.send(b"\r"); time.sleep(3)
        opened = settings_running()
        t.send(b"\x02"); time.sleep(2)
        if typed or opened: return True
    return False
# Where the search button sits on each screen's home screen.
COVER_SEARCH, INNER_SEARCH = (0.89, 0.93), (0.95, 0.92)

t.send(b"\x14"); time.sleep(0.8)
check("Tools offers Fold", bool(fold_row()), fold_row()); t.send(b"\x1b"); time.sleep(0.5)
def is_landscape_inner(): return abs(aspect() - 2853 / 2007) < 0.03
def wait_for(condition, seconds=15):
    """The VM draws about a frame a second when idle: wait for the picture instead of guessing."""
    end = time.time() + seconds
    while time.time() < end:
        if condition(): return True
        time.sleep(0.5)
    return condition()
def wait_settled(condition, seconds=15, settle=2):
    """Like wait_for, but the condition must hold for `settle` seconds: while the Duo switches screens, a frame
    of the right shape can pass by before the picture settles."""
    end = time.time() + seconds
    while time.time() < end:
        if wait_for(condition, max(0.5, end - time.time())):
            since = time.time()
            while condition() and time.time() - since < settle: time.sleep(0.25)
            if condition(): return True
    return condition()
def pose():
    open_tools(); row = fold_row(); t.send(b"\x1b"); time.sleep(0.5)
    return row.split("Fold", 1)[-1].split("→")[0].strip()

# Start from closed, whatever the simulator was left in.
for _ in range(4):
    if pose() == "Closed" and wait_for(is_cover, 6): break
    fold(); time.sleep(2)
wait_settled(is_cover); closed_aspect = aspect(); shot("closed")
check("closed shows the cover screen", is_cover(), "%.3f" % closed_aspect)
check("touch works on the cover screen", touch_works(COVER_SEARCH))

row = fold()
check("Fold opens it", "Closed → Open flat" in row, row)
# The inner screen's home screen is landscape: simpane stands its picture upright.
check("open shows the inner screen, upright", wait_for(is_landscape_inner), "%.3f" % aspect()); shot("open")
# A tap must turn back with the picture to land where it was aimed.
check("touch works on the landscape inner screen, turned with the picture", touch_works(INNER_SEARCH))

row = fold(); shot("book")
check("Fold half opens it", "Open flat → Half open" in row, row)
check("half open still shows the inner screen", wait_for(lambda: not is_cover()), "%.3f" % aspect())
# The side bar's Fold button shows the pose and moves to the next one, without opening Tools.
labels = [b["label"] for b in t.layout().get("buttons", [])]
check("the side bar has a Fold button, showing Half", "Half" in labels, labels)
if "Half" in labels: t.press("Half"); time.sleep(4)
labels = [b["label"] for b in t.layout().get("buttons", [])]
check("the side bar's Fold button closes it", "Closed" in labels, labels)
check("closed again shows the cover screen", wait_for(is_cover), "%.3f" % aspect()); shot("closed-again")
check("touch works after closing", touch_works(COVER_SEARCH))

t.send(b"\x02"); time.sleep(1)
check("clean exit", t.close() == 0)
check("terminal saw no malformed images", not t.errors, t.errors[:2])
print("ALL OK" if not failures else "FAILED: " + ", ".join(failures))
sys.exit(1 if failures else 0)
