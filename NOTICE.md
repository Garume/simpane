# Third-party notices

simpane itself is under the MIT License (see LICENSE). It was written with these projects open. Where a file is adapted from one of them, the
file says so at the top.

## terminal-phone — MIT

Copyright (c) 2026 Govijr · https://github.com/govijr/terminal-phone (commit 2e9b906)

Adapted: the device frame's dimensions, colours and drawing (`Sources/SimpaneCore/Geometry.swift`,
`BodyArtist` in `Sources/simpane/Renderer.swift`), the text styling helpers
(`Sources/SimpaneCore/Theme.swift`), the tool list (`Sources/simpane/ViewerActions.swift`), the log tail (`Sources/simpane/LogTail.swift`) and the
Ghostty split script (`Sources/simpane/Split.swift`). terminal-phone credits pixel (MIT, Zenbu Labs)
for that script's Apple Event codes. simpane's video and input paths share no code with it.

> Permission is hereby granted, free of charge, to any person obtaining a copy of this software
> and associated documentation files (the "Software"), to deal in the Software without
> restriction, including without limitation the rights to use, copy, modify, merge, publish,
> distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
> Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or
> substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
> BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
> NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
> DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## serve-sim — Apache License 2.0

Copyright 2026 Evan Bacon · https://github.com/EvanBacon/serve-sim (commit 5d75ec4)
License text: https://www.apache.org/licenses/LICENSE-2.0

Adapted, with changes: how to reach the simulator's framebuffer and be told when it changes,
including the re-check after an early callback (`Sources/SimBridge/ScreenSource.swift`, from
`FrameCapture.swift`, `FramebufferSurfaceSelector.swift` and `SeedRecheckSchedule.swift`); how to
send touches, keys and buttons (`Sources/SimBridge/SimHID.swift`, from `HIDInjector.swift`); how
to load the private frameworks (`Sources/SimBridge/SimRuntime.swift`, from `SimFrameworks.swift`
and `Xcode.swift`); turning wheel steps into a continuous drag
(`Sources/SimpaneCore/Touch.swift`); and the iPhone Duo: its panels and digitizers, SpringBoard's panel
log, and the in-simulator helper that sends the hinge angle (`Sources/SimpaneCore/Duo.swift` and
`Sources/simpane/Duo.swift`, from `DevicePose.swift`, `duo-state.ts` and `SimDuoHID/main.m`, serve-sim 0.1.49). The code was rewritten for simpane's threading and trimmed
to what a terminal viewer needs.

## idb — MIT

Copyright (c) Meta Platforms, Inc. and affiliates. · https://github.com/facebook/idb

No code is copied. idb's `FBSimulatorControl` was the reference for the Indigo HID message
functions that serve-sim, and through it simpane, call.

## Android Emulator gRPC interface — Apache 2.0

Copyright (C) The Android Open Source Project ·
https://android.googlesource.com/platform/external/qemu/ (`android/android-grpc/.../emulator_controller.proto`)

`Sources/EmuBridge` speaks the emulator's `EmulatorController` service. It does not include the
`.proto` file or generated code; the service, method and field numbers it uses come from that file,
which is licensed under the Apache License, Version 2.0 (https://www.apache.org/licenses/LICENSE-2.0).

The HPACK static table and Huffman code in `Sources/EmuBridge/HPACK.swift` are the ones defined in
RFC 7541.
