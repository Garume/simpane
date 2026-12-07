#!/usr/bin/env python3
"""A stand-in for Ghostty, for testing simpane end to end without a screen.

Runs a command in a pty and plays the terminal's part: answers its queries, reads kitty
graphics images out of shared memory (and unlinks them, as Ghostty does), acknowledges them,
and keeps the text grid. Tests then send mouse and key input and look at what was drawn.
"""
import base64, fcntl, mmap, os, pty, re, select, signal, struct, sys, termios, threading, time, zlib
import _posixshmem


class Image:
    def __init__(self, width, height, data, column, row, x, y, z):
        self.width, self.height, self.data = width, height, data
        self.column, self.row, self.x, self.y, self.z = column, row, x, y, z


class FakeTerminal:
    def __init__(self, argv, columns=60, rows=50, cell=(18, 38), pixel_mouse=True, ack_delay=0.002, env=None):
        self.columns, self.rows, self.cell = columns, rows, cell
        self.pixel_mouse, self.ack_delay = pixel_mouse, ack_delay
        self.grid = {}
        self.cursor = (1, 1)
        self.style = (None, None, False)   # foreground, background, bold
        self.images = {}
        self.frames = 0          # screen images (id 2) received
        self.frame_times = []
        self.commands = []       # every graphics control string, for assertions
        self.modes = set()
        self.errors = []
        self.missing = []        # images whose shared memory was gone before we read it (the sender gave up on them)
        self.lock = threading.Lock()
        self.buffer = b""
        import tempfile
        self.layout_path = os.path.join(tempfile.mkdtemp(), "layout.json")
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.environ.update(env or {})
            os.environ["SIMPANE_TEST_LAYOUT"] = self.layout_path
            os.environ["SIMPANE_CONFIG"] = os.path.join(os.path.dirname(self.layout_path), "config.json")
            os.environ["TERM"] = "xterm-ghostty"
            os.execv(argv[0], argv)
        self.resize(columns, rows)
        self.alive = True
        self.thread = threading.Thread(target=self._pump, daemon=True)
        self.thread.start()

    # --- driving -----------------------------------------------------------------------------
    def resize(self, columns, rows):
        self.columns, self.rows = columns, rows
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, columns * self.cell[0], rows * self.cell[1]))
        try:
            os.kill(self.pid, signal.SIGWINCH)
        except ProcessLookupError:
            pass

    def send(self, data):
        if isinstance(data, str):
            data = data.encode()
        os.write(self.fd, data)

    def mouse(self, button, x, y, release=False):
        """x, y in pixels from the grid's top-left (as Ghostty reports with mode 1016)."""
        if not self.pixel_mouse:
            x, y = x // self.cell[0] + 1, y // self.cell[1] + 1
        self.send("\x1b[<%d;%d;%d%s" % (button, x, y, "m" if release else "M"))

    def click(self, x, y, hold=0.05):
        self.mouse(0, x, y); time.sleep(hold); self.mouse(0, x, y, release=True)

    def drag(self, x0, y0, x1, y1, seconds=0.3, steps=30):
        self.mouse(0, x0, y0)
        for i in range(1, steps + 1):
            time.sleep(seconds / steps)
            self.mouse(32, int(x0 + (x1 - x0) * i / steps), int(y0 + (y1 - y0) * i / steps))
        self.mouse(0, x1, y1, release=True)

    def wheel(self, x, y, up=True, count=1, interval=0.01):
        for _ in range(count):
            self.mouse(64 if up else 65, x, y); time.sleep(interval)

    def button(self, label):
        """Grid pixel of the side bar button with this label (as drawn last)."""
        import json
        for item in self.layout().get("buttons", []):
            if item["label"] == label:
                return item["x"], item["y"]
        raise KeyError(label)

    def layout(self):
        """What simpane last wrote to $SIMPANE_TEST_LAYOUT: button positions and the words in its images."""
        import json
        for _ in range(20):
            try:
                return json.load(open(self.layout_path))
            except (OSError, ValueError):
                time.sleep(0.05)
        return {}

    def header(self):
        """What the header says, and the toast over the phone."""
        layout = self.layout()
        return (layout.get("header", "") + "  " + layout.get("toast", "")).strip()

    def words(self):
        """Everything readable: the text grid, the header, the toast and the open panel card."""
        layout = self.layout()
        return "\n".join([self.text(), layout.get("header", ""), layout.get("toast", ""), layout.get("card", "")])

    def press(self, label, hold=0.05):
        self.click(*self.button(label), hold=hold)

    def wait_frames(self, count, timeout=5):
        end = time.time() + timeout
        while time.time() < end:
            with self.lock:
                if self.frames >= count:
                    return True
            time.sleep(0.01)
        return False

    def close(self):
        """Quit with Ctrl+], as a user would, and return the exit status."""
        try:
            self.send(b"\x1d")
        except OSError:
            pass
        end = time.time() + 5
        status = None
        while time.time() < end:
            done, code = os.waitpid(self.pid, os.WNOHANG)
            if done:
                status = os.waitstatus_to_exitcode(code); break
            time.sleep(0.02)
        if status is None:
            os.kill(self.pid, signal.SIGKILL); os.waitpid(self.pid, 0); status = -9
        self.alive = False
        time.sleep(0.1)
        return status

    # --- reading the terminal -----------------------------------------------------------------
    def text(self):
        with self.lock:
            lines = []
            for r in range(1, self.rows + 1):
                lines.append("".join(self.grid.get((r, c), (" ",))[0] for c in range(1, self.columns + 1)).rstrip())
            return "\n".join(lines)

    def screen_image(self):
        with self.lock:
            return self.images.get(2)

    def screen_rect(self):
        """The screen image's rectangle in grid pixels: (x, y, width, height)."""
        image = self.screen_image()
        if image is None:
            return None
        return ((image.column - 1) * self.cell[0] + image.x, (image.row - 1) * self.cell[1] + image.y, image.width, image.height)

    def screenshot(self, path, background=(0x1a, 0x1b, 0x26), foreground=(0xc0, 0xca, 0xf5)):
        """Writes what Ghostty would show, text included, as a PNG (needs tools/render_screen.swift)."""
        import json, tempfile, subprocess
        folder = tempfile.mkdtemp()
        with self.lock:
            images = []
            for key, image in sorted(self.images.items(), key=lambda kv: kv[1].z):
                raw = os.path.join(folder, "%d.rgba" % key)
                open(raw, "wb").write(image.data)
                images.append({"file": raw, "x": (image.column - 1) * self.cell[0] + image.x, "y": (image.row - 1) * self.cell[1] + image.y,
                               "width": image.width, "height": image.height, "z": image.z})
            cells = [{"r": r, "c": c, "t": v[0], "fg": v[1], "bg": v[2], "b": v[3]} for (r, c), v in self.grid.items() if len(v) == 4]
        spec = {"columns": self.columns, "rows": self.rows, "cellWidth": self.cell[0], "cellHeight": self.cell[1],
                "background": background, "foreground": foreground, "images": images, "cells": cells}
        json_path = os.path.join(folder, "screen.json")
        json.dump(spec, open(json_path, "w"))
        script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "render_screen.swift")
        subprocess.run(["swift", script, json_path, path], check=True)

    def composite(self, path, scale=1):
        """Writes what the terminal would show (images only) as a PNG."""
        width, height = self.columns * self.cell[0], self.rows * self.cell[1]
        canvas = bytearray(b"\x1a\x1b\x26\xff" * (width * height))
        with self.lock:
            images = sorted(self.images.values(), key=lambda i: i.z)
        for image in images:
            ox, oy = (image.column - 1) * self.cell[0] + image.x, (image.row - 1) * self.cell[1] + image.y
            for y in range(image.height):
                cy = oy + y
                if cy < 0 or cy >= height:
                    continue
                w = min(image.width, width - ox)
                src = image.data[y * image.width * 4:(y * image.width + w) * 4]
                alpha = src[3::4]
                base = (cy * width + ox) * 4
                if alpha.count(255) == w:
                    canvas[base:base + w * 4] = src
                    continue
                for x in range(w):
                    a = alpha[x]
                    if a == 0:
                        continue
                    p, q = base + x * 4, x * 4
                    if a == 255:
                        canvas[p:p + 4] = src[q:q + 4]
                    else:
                        # The body is premultiplied; the screen's corners are straight. Both blend the same way here closely enough.
                        for k in range(3):
                            canvas[p + k] = min(255, (src[q + k] * a + canvas[p + k] * (255 - a)) // 255)
        if scale != 1:
            step = int(1 / scale)
            rows = [bytes(canvas[y * width * 4:(y + 1) * width * 4])[::1] for y in range(0, height, step)]
            rows = [b"".join(r[x * 4:x * 4 + 4] for x in range(0, width, step)) for r in rows]
            width, height = len(rows[0]) // 4, len(rows)
        else:
            rows = [bytes(canvas[y * width * 4:(y + 1) * width * 4]) for y in range(height)]
        raw = b"".join(b"\x00" + r for r in rows)
        def chunk(kind, body):
            return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xffffffff)
        with open(path, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 3)) + chunk(b"IEND", b""))

    # --- the terminal's side --------------------------------------------------------------------
    def _pump(self):
        while self.alive:
            try:
                ready, _, _ = select.select([self.fd], [], [], 0.1)
                if not ready:
                    continue
                data = os.read(self.fd, 1 << 16)
            except OSError:
                break
            if not data:
                break
            self.buffer += data
            self._parse()

    def _parse(self):
        b = self.buffer
        i, n = 0, len(b)
        while i < n:
            c = b[i]
            if c == 0x1b:
                if i + 1 >= n:
                    break
                kind = b[i + 1:i + 2]
                if kind == b"[":
                    m = re.compile(rb"\x1b\[([0-9;?<$ ]*)([@-~])").match(b, i)
                    if not m:
                        break
                    self._csi(m.group(1).decode(), m.group(2).decode())
                    i = m.end()
                elif kind in (b"_", b"]", b"P"):
                    end = b.find(b"\x1b\\", i)
                    bel = b.find(b"\x07", i) if kind == b"]" else -1
                    if bel != -1 and (end == -1 or bel < end):
                        body, nxt = b[i + 2:bel], bel + 1
                    elif end != -1:
                        body, nxt = b[i + 2:end], end + 2
                    else:
                        break
                    if kind == b"_" and body[:1] == b"G":
                        self._graphics(body[1:].decode())
                    elif kind == b"]" and body.startswith(b"11;?"):
                        self.send("\x1b]11;rgb:1a1a/1b1b/2626\x1b\\")
                    i = nxt
                else:
                    if kind == b"7": self.saved = self.cursor
                    elif kind == b"8": self.cursor = getattr(self, "saved", self.cursor)
                    i += 2
            elif c in (0x0d, 0x0a, 0x07, 0x08):
                i += 1
            else:
                length = 1 if c < 0x80 else 4 if c >= 0xf0 else 3 if c >= 0xe0 else 2
                if i + length > n:
                    break
                with self.lock:
                    r, col = self.cursor
                    self.grid[(r, col)] = (b[i:i + length].decode(errors="replace"),) + self.style
                    self.cursor = (r, col + 1)
                i += length
        self.buffer = b[i:]

    def _csi(self, params, final):
        if final == "m":
            p = [int(x) if x else 0 for x in params.split(";")] if params else [0]
            fg, bg, bold = self.style
            k = 0
            while k < len(p):
                if p[k] == 0: fg, bg, bold = None, None, False
                elif p[k] == 1: bold = True
                elif p[k] in (38, 48) and k + 4 < len(p) and p[k + 1] == 2:
                    color = (p[k + 2], p[k + 3], p[k + 4])
                    if p[k] == 38: fg = color
                    else: bg = color
                    k += 4
                k += 1
            self.style = (fg, bg, bold)
        elif final == "s" or final == "u":
            pass
        elif final == "H":
            p = [int(x) if x else 1 for x in params.split(";")] if params else [1, 1]
            with self.lock:
                self.cursor = (p[0], p[1] if len(p) > 1 else 1)
        elif final == "J" and params == "2":
            with self.lock:
                self.grid.clear(); self.images.clear()
        elif final == "J" and params in ("", "0"):
            # Erase below the cursor. Like Ghostty, this leaves the kitty images alone.
            with self.lock:
                row, column = self.cursor
                for key in [k for k in self.grid if k[0] > row or (k[0] == row and k[1] >= column)]:
                    del self.grid[key]
        elif final == "K" and params == "2":
            with self.lock:
                row = self.cursor[0]
                for key in [k for k in self.grid if k[0] == row]:
                    del self.grid[key]
        elif final == "t" and params == "16":
            self.send("\x1b[6;%d;%dt" % (self.cell[1], self.cell[0]))
        elif final == "t" and params == "14":
            self.send("\x1b[4;%d;%dt" % (self.rows * self.cell[1], self.columns * self.cell[0]))
        elif final == "p" and params.startswith("?") and params.endswith("$"):
            mode = int(params[1:-1])
            known = mode != 1016 or self.pixel_mouse
            self.send("\x1b[?%d;%d$y" % (mode, (1 if mode in self.modes else 2) if known else 0))
        elif final == "c" and params == "":
            self.send("\x1b[?62;22c")
        elif final in "hl" and params.startswith("?"):
            for mode in params[1:].split(";"):
                if mode == "1016" and not self.pixel_mouse:
                    continue
                (self.modes.add if final == "h" else self.modes.discard)(int(mode))

    def _graphics(self, body):
        control, _, payload = body.partition(";")
        keys = dict(pair.split("=", 1) for pair in control.split(",") if "=" in pair)
        self.commands.append(keys)
        action, image_id = keys.get("a", "t"), int(keys.get("i", 0))
        if action == "d":
            with self.lock:
                self.images.pop(image_id, None)
            return
        if action != "T" or keys.get("t") != "s":
            self.errors.append("unexpected graphics command: " + control); return
        name = base64.b64decode(payload).decode()
        width, height = int(keys["s"]), int(keys["v"])
        try:
            fd = _posixshmem.shm_open(name, os.O_RDONLY, mode=0)
            try:
                with mmap.mmap(fd, width * height * 4, prot=mmap.PROT_READ) as m:
                    data = bytes(m[:width * height * 4])
            finally:
                os.close(fd)
                _posixshmem.shm_unlink(name)
            message = "OK"
        except FileNotFoundError as error:
            # The sender unlinks what the terminal has not picked up when it exits or after two seconds.
            self.missing.append(name); data = None; message = "ENOENT:" + str(error)
        except Exception as error:  # too small, or not shared memory at all
            self.errors.append("%s: %s" % (name, error)); data = None; message = "EINVAL:" + str(error)
        with self.lock:
            if data is not None:
                self.images[image_id] = Image(width, height, data, self.cursor[1], self.cursor[0], int(keys.get("X", 0)), int(keys.get("Y", 0)), int(keys.get("z", 0)))
                if image_id == 2:
                    self.frames += 1; self.frame_times.append(time.time())
        if keys.get("q") != "2":
            placement = ",p=" + keys["p"] if "p" in keys else ""
            reply = "\x1b_Gi=%d%s;%s\x1b\\" % (image_id, placement, message)
            if self.ack_delay:
                threading.Timer(self.ack_delay, lambda: self._safe_send(reply)).start()
            else:
                self.send(reply)

    def _safe_send(self, data):
        try:
            self.send(data)
        except OSError:
            pass
