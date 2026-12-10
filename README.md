<p align="center">
  <img src="docs/logo.svg" width="128" height="128" alt="simpane logo">
</p>

<h1 align="center">simpane</h1>

<p align="center">
  The iOS Simulator or Android Emulator in a Ghostty pane — live, touchable, and idle when nothing moves.
</p>

<p align="center">
  <a href="https://simpane.garume.work/">Documentation</a> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img src="docs/demo.gif" width="800" alt="simpane in a Ghostty split: tapping Photos, swiping between pictures and pressing Home from the side bar, in real time">
</p>

---

simpane shows a booted iOS Simulator or a running Android Emulator inside your terminal and lets
you use it with the mouse, trackpad and keyboard. It was made for React Native work: keep the app
next to your editor and your agent, in the same window, without Simulator.app or the emulator's
window in the way.

- **Direct.** One process reads the simulator's framebuffer, or the emulator's screen over its own
  gRPC endpoint, and sends touches straight to it. No helper daemons, no Python, no video encoding.
- **Live touch.** Press, drag and release reach the simulator as they happen, so lists follow
  your finger and flicks keep their speed.
- **Quiet when still.** Frames are sent only when the screen changes. An idle simulator costs
  close to nothing.
- **Small.** About 20 MB of memory.

## Requirements

- macOS 15.6 or later on Apple silicon (what Xcode 26 needs; Xcode 27 needs macOS 26.6)
- Xcode 26 or 27 (checked with 26.6 and 27.2)
- For Android: the Android SDK's emulator (from Android Studio or the command-line tools) and
  platform-tools (adb). simpane finds the SDK through `ANDROID_HOME`, `ANDROID_SDK_ROOT` or
  `~/Library/Android/sdk`. Android Emulators only; physical Android devices are not supported.
- [Ghostty](https://ghostty.org) 1.3 or later. simpane draws with the kitty graphics protocol over
  shared memory and reads pixel-precise mouse reports; other terminals are not supported.

## Install

```sh
brew install garume/tap/simpane
simpane doctor                  # checks Xcode, the Android SDK, the terminal and a running device
```

Upgrade with `brew upgrade simpane`. To build from source instead:

```sh
git clone https://github.com/Garume/simpane.git
cd simpane
swift build -c release
cp .build/release/simpane ~/.local/bin/   # or anywhere on your PATH
```

## Usage

```sh
simpane                          # the only running device, or the one shown last
simpane view "iPhone 17"         # a simulator by name or UDID
simpane view android:Pixel_8_API_35      # an emulator by AVD name (as `emulator -list-avds` shows it)
simpane view "iPhone 17" --split right   # open in a new Ghostty split beside this pane
simpane list                     # every simulator and Android virtual device
simpane record --duration 30 --output demo.mp4   # .mp4, .mov or .gif
```

simpane does not create devices. It shows one that is already running, booted with Xcode, `xcrun simctl boot`,
Android Studio or `emulator -avd NAME` (`-no-window` keeps the emulator's own window out of the way), or one that
is off: `simpane view NAME` then says so and starts it when you press `⏎`. When a device shuts down while you
watch, its last frame stays, dimmed, with the same `⏎` to start it again; a device started anywhere else comes
back by itself.

When [SimFleet](https://www.npmjs.com/package/simfleet) is running, the header and the `⌃P` list show which
agent sessions hold each device, and Tools can open the device on SimFleet's dashboard or in Simulator.app.

The iPhone Duo (Xcode 27) works too: simpane shows whichever of its two screens is in use, turns the inner
screen's landscape picture upright, and a **Fold** button in the side bar (also in Tools) closes it, opens it flat or half opens it. A fold made
in Device Hub is followed as well. Duo support is **experimental**: please [report problems](https://github.com/Garume/simpane/issues),
and `--no-duo` turns it off.

### In the viewer

Click, drag and scroll on the phone. Drag up from the bottom edge to go home. With the phone
zoomed in, scrolling moves the view and ⌥-scrolling scrolls the app.

The side bar beside the phone has large buttons for Home, Lock, Reload (⌘R), Screenshot, Record,
Zoom in and out (the level between them switches Fit and actual size), Tools, Logs and Control
(input on or off). Its › button folds it to a small handle and gives the phone the room; the
handle opens it again, and simpane remembers which you chose.

The header shows the device — click its name to switch between running simulators and
emulators — and whether frames are flowing.
Panels such as Tools open as cards beside their button, and results such as a saved screenshot
appear for a moment over the top of the phone. In a pane too narrow for the side bar, the
header's ⋯ button lists the same actions.

| Key | Action |
| --- | --- |
| `⌃]` | Quit |
| `⌃P` | Switch to another simulator or emulator; one that is off starts |
| `⏎` | Start the device, while it is off |
| `⌃B` / `⌃L` | Home / Lock (Power on Android) |
| `esc` | Back (Android) |
| `⌃S` / `⌃R` | Screenshot / start or stop recording (saved to the Desktop) |
| `⌃T` | Tools: reload (⌘R), developer menu (⌘D), shake, clean status bar, dark mode, text size, location, scroll speed, fold (iPhone Duo), open in SimFleet or Simulator.app |
| `⌃O` | Logs, beside or below the phone |
| `⌃F` | Frame colour |
| `⌃G` | Focus mode: hide the header and side bar |
| `⌃N` | Timing: where the time goes between the simulator and the terminal |
| `⌃Space` | Switch the device's keyboard (for example Japanese ↔ English) |

### Typing

Letters, digits and symbols are sent as key presses, like a hardware keyboard, using your Mac's
keyboard layout (US or JIS). Anything a key cannot type — text committed by an input method,
emoji, or a paste into the terminal — goes through the simulator's pasteboard and ⌘V. That takes
about a tenth of a second and replaces the simulator's pasteboard.

If the simulator's own keyboard is set to a language that converts keys (Japanese kana, for
example), press `⌃Space` to switch it.

### Android

Everything above works the same with an emulator, with these differences:

- The side bar has Back as well, and Lock is Power. `esc` is Back.
- Reload sends R twice, as React Native expects on Android; the developer menu is the Menu key.
- Keys are typed with a US layout, as the emulator's virtual keyboard expects, and pastes go through
  the emulator's clipboard and Ctrl+V.
- A virtual device made with "Enable keyboard input" off (`hw.keyboard=no` in its `config.ini`)
  ignores every key the emulator is sent, Home and Back included. simpane notices and sends keys
  through `adb shell input` instead, which works but adds a few hundred milliseconds per batch of
  keys. Turn keyboard input on in the device's settings for typing as fast as on iOS.
- Tools: the clean status bar uses SystemUI's demo mode; text size steps through Android's font
  scales; location sets the emulator's GPS; Test notification posts one from the shell; with
  `--app PACKAGE`, permissions are granted or revoked with `pm` and logs come from `adb logcat`.
  Shake is not available.
- When the emulator is turned (its rotate button, or `adb emu rotate`), the phone is drawn on its
  side. Recording writes the emulator's frames into a movie itself, without screenrecord's
  three-minute limit.

### Options

| Option | |
| --- | --- |
| `--split right\|left\|down\|up` | Open in a new Ghostty split |
| `--read-only` | Show only; ignore clicks and keys |
| `--focus` | Start in focus mode |
| `--frame NAME` | Frame colour: graphite, black, silver, white, gold, orange, red, pink, yellow, green, blue, purple |
| `--app BUNDLE_ID` | The app you are working on (its package name on Android): filters the logs and enables its tools |
| `--max-fps N` | Upper limit on frames per second (default 60) |
| `--scroll-gain X` | Scroll speed (default 1; also in `⌃T`, where it is remembered) |
| `--typing keys\|keys-us\|keys-jis\|paste` | How text is typed |
| `--stats` | Log timing every 5 s to `~/Library/Logs/simpane/` |

`simpane --help` lists them all.

## How it works

```
Simulator framebuffer (IOSurface)
   │  SimulatorKit "screen changed" callback
   ▼
render thread ── scale + convert (Accelerate) ──► shared memory ──► Ghostty (kitty graphics)
                                                                       │
Ghostty mouse reports (SGR, pixels) ──► input ──► Indigo HID ──► Simulator
```

- The screen is read in place from the simulator's framebuffer when SimulatorKit says it changed.
  A late re-check catches the last frame of an animation, which the callback can announce early.
- Each frame is scaled to the pane's real pixel size and handed to Ghostty through a fresh
  shared-memory object. At most one frame is in flight; Ghostty's reply releases the next.
- The device frame, the header, the side bar and any open panel are separate images, drawn
  with CoreGraphics only when they change.
- Mouse events become touches immediately. Scroll-wheel steps become one continuous drag. When the
  finger comes to rest it is reported still a few times, because iOS otherwise flings the content
  at the speed it had before stopping.

simpane relies on Apple's private CoreSimulator and SimulatorKit frameworks. All of that code is in
`Sources/SimBridge`, and `simpane doctor` reports whether this Xcode has what it needs. Expect an
Xcode update to break it now and then.

For Android, simpane talks to the emulator's gRPC endpoint (the one Android Studio uses to embed it),
found through the discovery file each running emulator writes. The screen arrives as a stream of
frames that the emulator scales to the size the phone is drawn, so a small pane costs small frames.
Touches and keys go over one ordered input stream. The HTTP/2, HPACK and protobuf code for this is
in `Sources/EmuBridge`, written for simpane so that it still has no dependencies. Everything else
(appearance, demo mode, permissions, logs) uses adb.

## Development

```sh
swift build                 # debug build
swift test                  # unit tests; no simulator needed
tools/e2e.sh                # end-to-end suites against a throwaway simulator
python3 tools/e2e_android.py .build/debug/simpane AVD OUT   # against a running emulator
python3 tools/e2e_power.py .build/debug/simpane android:AVD OUT   # starting and stopping a throwaway emulator
python3 tools/e2e_duo.py .build/debug/simpane UDID          # against a booted iPhone Duo (Xcode 27)
(cd e2e && npm ci) && tools/e2ecom.sh   # e2e.com checks in Settings, against a throwaway simulator
cd site && npm install && npm run dev   # the documentation site
```

`tools/e2e.sh` creates a new iPhone simulator, runs the suites through a fake terminal that plays
Ghostty's part (`tools/fake_terminal.py`), and deletes the simulator afterwards. The suites send
real touches and keys, so never point them at a simulator you are using. `tools/e2e_android.py`
does the same against an emulator that is already running; start it with `-read-only` so nothing
it changes is kept. On Xcode 27, `tools/e2e.sh` also creates a throwaway iPhone Duo and runs the
fold suite on it.

`tools/e2ecom.sh` checks the other side with [e2e](https://e2e.com): simpane taps, types and
scrolls in Settings (through `tools/drive.py`), and e2e reads the result from the simulator's
accessibility tree. It uses locators and `expect` only, with no AI model, and turns e2e's telemetry
off. It needs Node 22.22.3+ or 24.8+.

| Module | Contents |
| --- | --- |
| `SimpaneCore` | Terminal input parsing, layout, the touch state machine, flow control, statistics. No simulator, no terminal; unit tested. |
| `SimBridge` | The private-framework calls: screen capture, input, the device list. |
| `EmuBridge` | The Android Emulator: finding AVDs and running emulators, a small gRPC client, screen, input. |
| `simpane` | The render thread, the viewer and its UI, the iOS and Android devices behind one interface (`Device.swift`), recording, logs, the commands. |
| `CShim` | C APIs Swift cannot call directly (`shm_open`, work intervals). |

`simpane bench` sends a fixed scroll gesture so that viewers can be compared under the same load.

To release, set `version` in `Sources/simpane/main.swift`, commit, and push a tag such as `v0.2.0`.
The release workflow builds and tests the binary, publishes it on GitHub, and updates the
[Homebrew tap](https://github.com/Garume/homebrew-tap).

## Acknowledgements

simpane builds on what these projects worked out; see [NOTICE.md](NOTICE.md) for what was adapted
from each and their licences.

- [terminal-phone](https://github.com/govijr/terminal-phone) — the viewer's look, layout and keys
- [serve-sim](https://github.com/EvanBacon/serve-sim) — framebuffer access and HID injection
- [idb](https://github.com/facebook/idb) — the original map of the simulator's private interfaces

## License

[MIT](LICENSE)
