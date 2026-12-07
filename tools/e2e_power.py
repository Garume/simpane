"""End-to-end checks of a device that is off. Usage: e2e_power.py SIMPANE DEVICE_KEY OUTPUT_PREFIX

DEVICE_KEY is a simulator's UDID or android:AVD, shut down when this starts. The checks boot it
(⏎, then the hint's button), shut it down from outside twice, and leave it shut down.
Use a throwaway device: it is booted and shut down for real.
"""
import sys, time, os, re, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal
binary, key, out = sys.argv[1], sys.argv[2], sys.argv[3]
android = key.startswith("android:")
failures = []
def check(name, ok, detail=""):
    print("%s %s%s" % ("ok  " if ok else "FAIL", name, (" — " + str(detail)) if detail else ""))
    if not ok: failures.append(name)

sdk = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Library/Android/sdk")
adb = os.path.join(sdk, "platform-tools/adb")
def serial():
    for line in subprocess.run([adb, "devices"], capture_output=True, text=True).stdout.splitlines():
        if line.startswith("emulator-") and line.split()[-1] in ("device", "offline"):
            name = subprocess.run([adb, "-s", line.split()[0], "emu", "avd", "name"], capture_output=True, text=True).stdout.split()
            if name and name[0] == key[8:]: return line.split()[0]
    return None
def shut_down():
    if android:
        s = serial()
        if s: subprocess.run([adb, "-s", s, "emu", "kill"], capture_output=True)
        # The emulator takes a moment to save and quit.
        for _ in range(60):
            if not subprocess.run(["pgrep", "-f", "[-]avd %s( |$)" % key[8:]], capture_output=True).stdout: break
            time.sleep(0.5)
    else:
        subprocess.run(["xcrun", "simctl", "shutdown", key], capture_output=True)

off_text = "is not running" if android else "is shut down"
start_word = "Start" if android else "Boot"
def until(predicate, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if predicate(): return True
        time.sleep(0.2)
    return False
def off_screen(t): return off_text in t.text() and "OFF" in t.header()
def live(t): return any(word in t.header() for word in ("LIVE", "IDLE"))

t = FakeTerminal([binary, "view", key], columns=90, rows=50)
check("opens a device that is off", until(lambda: off_screen(t), 10), t.header())
check("says how to start it", "⏎ %s" % start_word in t.text() and "⌃P Devices" in t.text())
first = t.text(); time.sleep(0.5)
check("nothing spins while it is off", t.text() == first)
t.composite(out + "-off.png")

# ⏎ starts it; the spinner says so until the screen is back.
t.send(b"\r")
check("⏎ starts it", until(lambda: ("Booting" if not android else "Starting") in t.header(), 3), t.header())
started = time.time()
check("the screen comes back", until(lambda: live(t) and t.screen_image() is not None, 240), t.header())
print("     (up after %.0f s)" % (time.time() - started))
check("no veil while live", 7 not in t.images)
time.sleep(5 if not android else 10)
t.composite(out + "-live.png")

# Shut down from outside: the last frame stays, dimmed, and the screen says it is off.
shut_down()
check("an outside shutdown shows it off", until(lambda: off_screen(t), 20), t.header())
check("the last frame stays", t.screen_image() is not None)
check("under a veil", 7 in t.images and t.images[7].z > t.images[2].z)
t.composite(out + "-off-dimmed.png")

# The device list has the stopped devices too.
t.send(b"\x10"); time.sleep(1.5)
card = t.layout().get("card", "")
check("⌃P lists devices that are off", "Devices" in card and "Off ·" in card, card[:200])
t.send(b"\x1b"); time.sleep(0.5)

# Clicking the hint's start button starts it again.
row = next((i + 1 for i, line in enumerate(t.text().split("\n")) if "⏎ %s" % start_word in line), None)
if row:
    column = t.text().split("\n")[row - 1].index("⏎") + 2
    t.click((column - 1) * t.cell[0] + t.cell[0] // 2, (row - 1) * t.cell[1] + t.cell[1] // 2)
    check("the hint's button starts it", until(lambda: live(t), 240), t.header())
else: check("the hint's button starts it", False, "no hint")
shut_down()
check("and it goes off again", until(lambda: off_screen(t), 20), t.header())
check("no missing images", not t.missing, len(t.missing))
check("clean exit", t.close() == 0)
print("\n%d failure(s)%s" % (len(failures), (": " + ", ".join(failures)) if failures else ""))
sys.exit(1 if failures else 0)
