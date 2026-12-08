"""Drives a device through simpane, in the fake terminal, for the e2e.com suite in e2e/.

Each call starts simpane on the device, performs one action, waits for it to land and quits:

    python3 tools/drive.py BINARY UDID tap X Y        X and Y from 0 to 1 across the phone's screen
    python3 tools/drive.py BINARY UDID type TEXT      types through the keyboard
    python3 tools/drive.py BINARY UDID scroll X Y N   N wheel steps down (negative: up) at X, Y

Prints the header simpane showed, and exits non-zero when simpane did not draw the phone.
"""
import os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fake_terminal import FakeTerminal

binary, udid, action, *args = sys.argv[1:]
t = FakeTerminal([binary, "view", udid], columns=100, rows=60)
try:
    t.wait_frames(1, 15)
    time.sleep(1)
    rx, ry, rw, rh = t.screen_rect()
    at = lambda x, y: (int(rx + float(x) * rw), int(ry + float(y) * rh))
    if action == "tap":
        t.click(*at(args[0], args[1]))
    elif action == "type":
        t.send(args[0])
    elif action == "scroll":
        steps = int(args[2])
        t.wheel(*at(args[0], args[1]), up=steps < 0, count=abs(steps), interval=0.02)
    else:
        sys.exit("unknown action " + action)
    time.sleep(1.5)
    print(t.header())
finally:
    t.close()
