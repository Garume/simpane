"""Wheel scrolling must move the content as far as the finger and stop when the wheel stops.

Usage: scroll.py SIMPANE UDID

Opens a page in Safari whose colour encodes the scroll position, scrolls it through the viewer in
several patterns, and reads the position back from the pixels simpane drew. This guards against
the fling described in Sources/SimpaneCore/Touch.swift ("Settling"): before that fix a 380-pixel
scroll carried the content 1,900 pixels, most of it after the wheel had stopped.
"""
import http.server, os, subprocess, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal

binary, udid = sys.argv[1], sys.argv[2]
CELL = 38
# 80 bands of 256 CSS pixels: green runs 0…255 down each band, blue numbers the band.
PAGE = ('<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no"><body style="margin:0">' +
        "".join('<div style="height:256px;background:linear-gradient(to bottom,rgb(40,0,%d),rgb(40,255,%d))"></div>' % (i * 3, i * 3) for i in range(80)) +
        "</body>").encode()

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(PAGE))); self.end_headers()
        self.wfile.write(PAGE)
    def log_message(self, *args): pass

server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
subprocess.run(["xcrun", "simctl", "openurl", udid, "http://127.0.0.1:%d/" % server.server_port], check=True)
time.sleep(6)

t = FakeTerminal([binary, "view", udid, "--scroll-gain", "1"], columns=60, rows=50)
assert t.wait_frames(1, 30), "no first frame"
time.sleep(1)
rx, ry, rw, rh = t.screen_rect()
scale = rh / 874.0      # display pixels per CSS pixel on a 402 x 874 point phone

def on_page():
    """Whether the colour page is showing: every pixel of it is rgb(40, green, a multiple of 3)."""
    image = t.screen_image()
    if image is None: return False
    i = (int(image.height * 0.35) * image.width + image.width // 2) * 4
    r, b = image.data[i], image.data[i + 2]
    return abs(r - 40) <= 3 and abs(b - round(b / 3) * 3) <= 1

# Safari can take a while to show it: on its first launch Xcode 27's Safari opens on its Start Page
# and loads the URL behind it. Measuring anything else reads nonsense.
for attempt in range(3):
    deadline = time.time() + 30
    while time.time() < deadline and not on_page(): time.sleep(0.5)
    if on_page(): break
    subprocess.run(["xcrun", "simctl", "openurl", udid, "http://127.0.0.1:%d/" % server.server_port])
assert on_page(), "the colour page never showed"
time.sleep(1)

def position():
    image = t.screen_image()
    i = (int(image.height * 0.35) * image.width + image.width // 2) * 4
    return (round(image.data[i + 2] / 3) * 256 + image.data[i + 1]) * scale

failures = []
def run(label, gaps):
    start = position(); samples = []; done = threading.Event()
    def sampler():
        t0 = time.time()
        while not done.is_set():
            samples.append((time.time() - t0, position() - start)); time.sleep(0.04)
    thread = threading.Thread(target=sampler); thread.start()
    t0 = time.time()
    for gap in gaps:
        t.wheel(int(rx + 0.5 * rw), int(ry + 0.6 * rh), up=False, count=1, interval=gap)
    wheel_end = time.time() - t0
    time.sleep(2.0); done.set(); thread.join()
    finger, final = len(gaps) * CELL, samples[-1][1]
    # Drawing lags the wheel by a few frames; anything later than that is the content moving by itself.
    settled = min(samples, key=lambda s: abs(s[0] - (wheel_end + 0.45)))[1]
    ok = 0.45 <= final / finger <= 1.1 and abs(final - settled) <= 0.05 * finger
    if not ok: failures.append(label)
    print("%s %-26s finger %4d px, content %5.0f px (%.2fx), %4.0f px of it later than 0.45 s after the wheel stopped" %
          ("ok  " if ok else "FAIL", label, finger, final, final / finger, final - settled))
    time.sleep(0.5)

# A warm-up: the first gesture on a page that has just loaded is partly taken by Safari.
t.wheel(int(rx + 0.5 * rw), int(ry + 0.6 * rh), up=False, count=6, interval=0.02); time.sleep(1.5)
t.wheel(int(rx + 0.5 * rw), int(ry + 0.6 * rh), up=True, count=12, interval=0.02); time.sleep(1.5)
run("short and fast", [0.008] * 10)
run("long and fast", [0.008] * 40)
run("slowing, like momentum", [0.006 * 1.12 ** k for k in range(30)])
run("long and steady", [0.02] * 40)
run("slow and deliberate", [0.18] * 10)
t.send(b"\x02"); time.sleep(1.5)
status = t.close()
if status != 0: failures.append("exit status %d" % status)
print("ALL OK" if not failures else "FAILED: " + ", ".join(failures))
sys.exit(1 if failures else 0)
