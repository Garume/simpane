"""End-to-end checks against a running Android emulator. Usage: e2e_android.py SIMPANE AVD OUTPUT_PREFIX

Sends input to the emulator: use one you do not mind changing (or start it with -read-only).
Checks the screen, touches, keys, typing, rotation, the side bar buttons, screenshots, recording,
the tools and the logs, against what the emulator itself reports through adb.
"""
import sys, time, os, glob, hashlib, html, re, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal
binary, avd, out = sys.argv[1], sys.argv[2], sys.argv[3]
failures = []
def check(name, ok, detail=""):
    print("%s %s%s" % ("ok  " if ok else "FAIL", name, (" — " + str(detail)) if detail else ""))
    if not ok: failures.append(name)

sdk = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Library/Android/sdk")
adb_path = os.path.join(sdk, "platform-tools/adb")
serial = None
for line in subprocess.run([adb_path, "devices"], capture_output=True, text=True).stdout.splitlines():
    if line.startswith("emulator-") and line.endswith("device"):
        name = subprocess.run([adb_path, "-s", line.split()[0], "emu", "avd", "name"], capture_output=True, text=True).stdout.split()[0]
        if name == avd: serial = line.split()[0]
if not serial: sys.exit("%s is not running" % avd)
def adb(*args): return subprocess.run([adb_path, "-s", serial] + list(args), capture_output=True, text=True).stdout
def shell(command): return adb("shell", command)
def top_activity(): return (re.search(r"topResumedActivity=\S+ \S+ (\S+)", shell("dumpsys activity activities")) or [None, ""])[1]
def ui():
    """The view tree. The dump fails now and then while the screen animates; try again."""
    for _ in range(6):
        if "ERROR" not in shell("uiautomator dump /sdcard/ui.xml 2>&1"):
            xml = shell("cat /sdcard/ui.xml")
            if "<hierarchy" in xml: return xml
        time.sleep(0.5)
    return ""
def bounds(xml, text):
    """The centre of the first node whose text is `text`, as fractions of the screen."""
    width, height = map(int, re.search(r"(\d+)x(\d+)", shell("wm size")).groups())
    if re.search(r'<hierarchy rotation="[13]"', xml): width, height = height, width
    m = re.search(r'text="%s"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"' % re.escape(html.escape(text, quote=True)), xml)
    if not m: return None
    x0, y0, x1, y1 = map(int, m.groups())
    return (x0 + x1) / 2 / width, (y0 + y1) / 2 / height
def at(t, fx, fy):
    rx, ry, rw, rh = t.screen_rect()
    return int(rx + fx * rw), int(ry + fy * rh)
desktop = os.path.expanduser("~/Desktop")
def ours(ext): return set(glob.glob(os.path.join(desktop, "simpane * %s" % ext)))

shell("am force-stop com.android.settings"); shell("input keyevent KEYCODE_WAKEUP"); shell("wm dismiss-keyguard")
shell("settings put system accelerometer_rotation 0"); shell("settings put system user_rotation 0")
shell("am start -W -a android.settings.SETTINGS >/dev/null"); time.sleep(1.5)

t = FakeTerminal([binary, "view", "android:" + avd], columns=110, rows=50)
check("first frame", t.wait_frames(1, 8)); time.sleep(1.5)
check("the header names the device", avd in t.header() and "Android" in t.header(), t.header())
rx, ry, rw, rh = t.screen_rect()
check("the screen is drawn upright at the display's shape", abs(rw / rh - 1080 / 2400) < 0.02, (rw, rh))
check("frames come at the size drawn", t.screen_image().width == rw, t.screen_image().width)
for label in ["Home", "Back", "Power", "Reload"]:
    try: t.button(label); check("side bar has " + label, True)
    except KeyError: check("side bar has " + label, False)
t.composite(out + "-settings.png")

# A tap on a row opens it; Escape (Back) comes back.
where = bounds(ui(), "Network & internet")
check("Settings shows Network & internet", where is not None)
before = top_activity()
t.click(*at(t, *where)); time.sleep(1.5)
check("a tap opens the row", "Network & internet" not in ui() or top_activity() != before or "Internet" in ui(), top_activity())
t.send(b"\x1b"); time.sleep(1.5)
check("Escape is Back", bounds(ui(), "Network & internet") is not None)

# A drag scrolls.
xml = ui()
t.drag(*at(t, 0.5, 0.75), *at(t, 0.5, 0.3), seconds=0.4); time.sleep(1.5)
check("a drag scrolls the list", ui() != xml and bounds(ui(), "Network & internet") is None)
t.wheel(*at(t, 0.5, 0.5), up=True, count=120, interval=0.01); time.sleep(1.5)
check("the wheel scrolls back up", bounds(ui(), "Network & internet") is not None)

# Typing: keys for ASCII, the clipboard for the rest. Wi-Fi's Add network dialog has a focused text field.
shell("am start -W -a android.settings.WIFI_SETTINGS >/dev/null"); time.sleep(2)
add = None
for _ in range(5):
    m = re.search(r'text="Add network"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', ui())
    if m: add = list(map(int, m.groups())); break
    time.sleep(1)
if add:
    shell("input tap %d %d" % ((add[0] + add[2]) // 2, (add[1] + add[3]) // 2)); time.sleep(2)
    for burst in ["wi", "Fi "]:
        t.send(burst); time.sleep(0.05)
    t.send(b"\x7f"); time.sleep(0.05); t.send("日本"); time.sleep(0.05); t.send("-ok!")
    typed = None
    for _ in range(10):
        time.sleep(1)
        xml = ui()
        field = re.search(r'<node [^>]*class="android.widget.EditText"[^>]*focused="true"[^>]*>', xml) or re.search(r'<node [^>]*class="android.widget.EditText"[^>]*>', xml)
        typed = re.search(r'text="([^"]*)"', field.group(0)).group(1) if field else None
        if typed == "wiFi日本-ok!": break
    check("typing reaches the focused field (keys, a paste, keys again, in order)", typed == "wiFi日本-ok!", typed)
    t.composite(out + "-typing.png")
    t.send(b"\x1b"); time.sleep(0.5); t.send(b"\x1b"); time.sleep(1)
else: check("Wi-Fi settings shows Add network", False)

# Home and Back from the side bar.
t.press("Home"); time.sleep(1.5)
check("Home goes to the launcher", "launcher" in top_activity().lower() or "nexuslauncher" in top_activity().lower(), top_activity())

# Rotation: the phone is drawn on its side and touches still land.
shell("am start -W -a android.settings.SETTINGS >/dev/null"); time.sleep(1)
# The emulator turned as a whole (as its rotate button does), not an app asking for landscape.
shell("settings put system accelerometer_rotation 1")
adb("emu", "rotate"); time.sleep(3)
rx, ry, rw, rh = t.screen_rect()
check("a turned screen is drawn sideways", rw > rh, (rw, rh))
t.composite(out + "-landscape.png")
where = bounds(ui(), "Network & internet")
if where:
    before = ui()
    t.click(*at(t, *where)); time.sleep(1.5)
    check("a tap lands in landscape", bounds(ui(), "Network & internet") is None, top_activity())
    t.send(b"\x1b"); time.sleep(1)
else: check("Settings visible in landscape", False)
adb("emu", "rotate"); adb("emu", "rotate"); time.sleep(3)
where = bounds(ui(), "Network & internet")
if where:
    t.click(*at(t, *where)); time.sleep(1.5)
    check("a tap lands in the other landscape", bounds(ui(), "Network & internet") is None)
    t.send(b"\x1b"); time.sleep(1)
adb("emu", "rotate"); time.sleep(3)
rx, ry, rw, rh = t.screen_rect()
check("and back upright", rh > rw, (rw, rh))

# Capture.
before = ours("*.png"); t.press("Shot"); time.sleep(2.5)
new = ours("*.png") - before
check("Shot saves a screenshot", len(new) == 1 and os.path.getsize(next(iter(new))) > 10000, [os.path.basename(p) for p in new])
for path in new: os.remove(path)
before = ours("*.mov"); t.send(b"\x12"); time.sleep(1.0)
check("Ctrl+R starts recording", "REC 0:0" in t.header(), t.header())
t.drag(*at(t, 0.5, 0.75), *at(t, 0.5, 0.3), seconds=0.4); time.sleep(2.5); t.send(b"\x12"); time.sleep(4.0)
new = ours("*.mov") - before
if len(new) == 1:
    movie = next(iter(new))
    info = subprocess.run(["mdls", "-name", "kMDItemDurationSeconds", "-name", "kMDItemPixelWidth", movie], capture_output=True, text=True).stdout
    check("and saves the movie", os.path.getsize(movie) > 10000, info.replace("\n", " "))
    os.rename(movie, out + "-recording.mov")
else: check("and saves the movie", False, new)

# Tools.
def tool(name):
    t.send(b"\x14"); time.sleep(0.8); t.press("row:" + name); time.sleep(2.5)
    words = t.words(); t.send(b"\x1b"); time.sleep(0.4)
    return words
check("the tools card is titled for the emulator", "Emulator tools" in (t.send(b"\x14"), time.sleep(0.8), t.words())[2]); t.send(b"\x1b"); time.sleep(0.4)
t.send(b"\x14"); time.sleep(0.8); t.press("row:Clean status bar")
clean = False
for _ in range(20):
    time.sleep(0.25)
    if "9:41" in t.header(): clean = True; break
check("tool: clean status bar", clean, t.header())
time.sleep(1); t.send(b"\x1b"); time.sleep(0.4)
t.composite(out + "-statusbar.png")
tool("Clean status bar")
was = shell("cmd uimode night").strip()
tool("Dark mode")
check("tool: dark mode", shell("cmd uimode night").strip() != was, shell("cmd uimode night").strip())
tool("Dark mode")
scale = shell("settings get system font_scale").strip()
tool("Larger text")
check("tool: larger text", shell("settings get system font_scale").strip() != scale, shell("settings get system font_scale").strip())
tool("Smaller text")
check("tool: smaller text puts it back", shell("settings get system font_scale").strip() == scale)
words = tool("Location")
check("tool: location", "Cupertino" in words, [l for l in words.split("\n") if "Location" in l])
tool("Test notification")
check("tool: test notification", "simpane" in shell("dumpsys notification --noredact | grep -m1 'pkg=com.android.shell'") or "Notification posted" in t.header(), t.header())
shell("cmd notification cancel_all >/dev/null 2>&1 || service call notification 1 >/dev/null")

t.send(b"\x0f"); time.sleep(3)
check("logs panel shows logcat lines", len([l for l in t.text().split("\n") if re.search(r"\d\d:\d\d:\d\d", l)]) >= 3)
t.send(b"\x0f"); time.sleep(0.5)

# Resizing keeps the picture and asks for frames at the new size.
t.resize(70, 36); time.sleep(1.5)
check("after a resize frames match the new size", t.screen_image() is not None and abs(t.screen_image().width - t.screen_rect()[2]) <= 1, t.screen_rect())
check("no missing images", not t.missing, len(t.missing))
check("clean exit", t.close() == 0)
shell("settings put system accelerometer_rotation 1")
print("\n%d failure(s)%s" % (len(failures), (": " + ", ".join(failures)) if failures else ""))
sys.exit(1 if failures else 0)
