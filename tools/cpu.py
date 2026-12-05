#!/usr/bin/env python3
"""CPU time used by processes over an interval: cpu.py SECONDS PID[:label] ...  Prints percent of one core."""
import subprocess, sys, time
def cpu(pid):
    out = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    if not out: return None
    parts = out.replace("-", ":").split(":")
    seconds = float(parts[-1]) + 60 * int(parts[-2]) + (3600 * int(parts[-3]) if len(parts) > 2 else 0)
    return seconds
seconds = float(sys.argv[1]); targets = [a.split(":") + [a] for a in sys.argv[2:]]
before = {t[0]: cpu(t[0]) for t in targets}; start = time.time()
time.sleep(seconds); elapsed = time.time() - start
total = 0
for t in targets:
    after = cpu(t[0])
    if after is None or before[t[0]] is None: print("%-22s gone" % t[1 if len(t) > 2 else 0]); continue
    pct = (after - before[t[0]]) / elapsed * 100; total += pct
    print("%-22s %5.1f %%" % (t[1] if len(t) > 2 else t[0], pct))
print("%-22s %5.1f %%" % ("total", total))
