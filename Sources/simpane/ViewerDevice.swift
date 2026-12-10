import Foundation
import SimBridge
import SimpaneCore

extension Viewer {
    // MARK: Simulator

    static let duoNotice = "iPhone Duo support is experimental (--no-duo turns it off)"

    func attach(_ info: DeviceInfo) {
        detach()
        device = info
        host = info.open()
        link = .connecting("Connecting to the \(info.platform.deviceWord)")
        if (host as? IOSDevice)?.duo != nil { note(Self.duoNotice, ok: true) }
        bootRequested = nil; powerCheckedAt = 0
        firstFrameShown = false; fps = 0; fpsSample = (0, uptime()); frameTurn = 0; screenPixels = nil
        let source = host.makeScreen()
        switch host.makeInput() {
        case .success(let made):
            input = made; inputProblem = ""
            (made as? AndroidInput)?.screen = source as? AndroidScreen
            var mode = options.typing
            if case .keys = mode, let layout = host.keyboardLayout { mode = .keys(layout) }
            let typist = Typist(input: made, mode: mode)
            typist.onError = { [weak self] message in self?.post { self?.note(message, ok: false) } }
            self.typist = typist
        case .failure(let problem): input = nil; inputProblem = problem.description
        }
        let renderer = Renderer(writer: writer, source: source, metrics: metrics)
        renderer.maxFPS = options.maxFPS
        renderer.convertsColor = options.convertColor
        let metrics = metrics, clock = touchClock, flag = frameFlag, input = input, id = info.id
        source.onChange = { [weak renderer] in
            metrics.update { $0.changed += 1 }
            if let sent = clock.take() { let elapsed = uptime() - sent; metrics.update { $0.touchToChange.add(elapsed) } }
            renderer?.noteChange()
        }
        source.onState = { [weak self] reason in
            if reason == nil { input?.reconnect() }
            self?.post { self?.sourceState(reason, id: id) }
        }
        // Wake the UI for the first frame and whenever frames start flowing again, not for every frame.
        renderer.onFrame = { [weak self] in if flag.raise() { self?.post { self?.chromeDirty = true } } }
        // A screen that turns (Android in landscape) needs the phone drawn the other way round.
        let shape = Locked<Int?>(nil), size = Locked<[Int]?>(nil), android = source as? AndroidScreen
        renderer.onFrameSize = { [weak self, weak android] width, height in
            // A device with a second screen (the iPhone Duo) shows one of another size.
            if android == nil, info.pixelWidth > 0 {
                let sorted = [width, height].sorted(), own = [info.pixelWidth, info.pixelHeight].sorted()
                let other: [Int]? = sorted == own ? nil : sorted
                if size.update({ previous in defer { previous = other }; return previous != other }) {
                    self?.post { self?.screenSizeChanged(other.map { ($0[0], $0[1]) }) }
                }
            }
            // The emulator says which way it is turned; otherwise only the frame's shape tells.
            var turn = android?.current?.rotation ?? 0
            if android == nil, (width > height) != (info.pixelWidth > info.pixelHeight), info.pixelWidth > 0 { turn = 1 }
            guard shape.update({ previous in defer { previous = turn }; return previous != turn }) else { return }
            self?.post { self?.frameTurned(turn) }
        }
        self.source = source; self.renderer = renderer
        renderer.start()
        source.start()
        config.lastDevice = info.configKey; config.save()
        if ready { relayout(clear: true) }
    }

    func detach() {
        source?.stop(); source = nil
        renderer?.stop(); renderer = nil
        input = nil; typist = nil
    }

    /// The device switched screens (the iPhone Duo folding or unfolding).
    func screenSizeChanged(_ pixels: (width: Int, height: Int)?) {
        guard pixels.map({ [$0.width, $0.height] }) != screenPixels.map({ [$0.width, $0.height] }) else { return }
        screenPixels = pixels
        relayout(clear: true)
    }

    /// The screen turned between portrait and landscape.
    func frameTurned(_ turn: Int) {
        guard turn != frameTurn else { return }
        frameTurn = turn
        relayout(clear: true)
    }

    func sourceState(_ reason: String?, id: String) {
        guard id == device.id else { return }
        if let reason {
            if link == .live { note(reason, ok: false) }
            // Once asked to start, say so until the screen is back, whatever the screen's own reasons are.
            // Off stays off until the device's own state says otherwise (checkPower).
            let shown = bootRequested != nil ? startingText : reason
            if link != .off, link != .waiting(shown) { link = .waiting(shown); firstFrameShown = false; chromeDirty = true }
            checkPower()
        } else {
            switch link {
            case .waiting, .off: note("\(device.platform == .ios ? "Simulator" : "Emulator") is back", ok: true)
            default: break
            }
            link = .live; bootRequested = nil
            if let info = host.refreshedInfo() { device = info }
            relayout()
            chromeDirty = true
        }
        renderer?.setVeiled(link != .live)
    }

    /// The screen is gone: find out whether the device is off, or only on its way (booting, restarting).
    /// The screen's own retries call this about once a second, then less often.
    func checkPower() {
        let now = uptime()
        guard !powerCheckRunning, now - powerCheckedAt >= 1 else { return }
        powerCheckRunning = true; powerCheckedAt = now
        let host = host, id = device.id
        background({ host.refreshedInfo() }) { [weak self] result in
            guard let self else { return }
            self.powerCheckRunning = false
            guard id == self.device.id, self.link != .live, case .success(let info) = result else { return }
            // Asked to start a moment ago: it is not off, it is starting, even before it says so.
            let starting = self.bootRequested.map { uptime() - $0 < 90 } ?? false
            // A device that no longer exists is as good as off.
            if info?.isOff ?? true, !starting {
                if self.link != .off { self.link = .off; self.firstFrameShown = false; self.chromeDirty = true }
            } else if self.link == .off {
                self.link = .waiting(starting ? self.startingText : "\(self.device.name) is starting"); self.chromeDirty = true
            }
            self.renderer?.setVeiled(self.link != .live)
        }
    }
}
