import Foundation
import SimpaneCore

extension Viewer {
    // MARK: Power

    /// "boot" for a simulator, "start" for an emulator: the words each one's own tools use.
    var startWord: String { device.platform == .ios ? "Boot" : "Start" }
    var startingText: String { "\(device.platform == .ios ? "Booting" : "Starting") \(device.name)…" }
    var offText: String { "\(device.name) is \(device.platform == .ios ? "shut down" : "not running")" }

    /// Starts the device. The screen comes back by itself once it is up.
    func startDevice() {
        bootRequested = uptime()
        link = .waiting(startingText); chromeDirty = true
        renderer?.setVeiled(true)
        let host = host, id = device.id
        background({ try host.boot() }) { [weak self] result in
            guard let self, id == self.device.id, case .failure(let error) = result else { return }
            self.bootRequested = nil
            self.note("Cannot \(self.startWord.lowercased()) \(self.device.name): \(error)", ok: false)
            if self.link != .live { self.link = .off; self.chromeDirty = true }
        }
    }

    func screenshot() {
        let url = outputURL(device: device.name, kind: "screenshot", ext: "png"), host = host
        background({ try host.screenshot(to: url) }) { [weak self] result in
            switch result {
            case .success: self?.note("Screenshot saved to \(url.deletingLastPathComponent().lastPathComponent)", ok: true)
            case .failure(let error): self?.note("Screenshot failed: \(error)", ok: false)
            }
        }
    }

    func startRecording() {
        do { recording = try host.startRecording(); note("Recording…", ok: true) }
        catch { note("Recording failed: \(error)", ok: false) }
    }
    func stopRecording() {
        guard let current = recording else { return }
        recording = nil
        note("Saving the recording…", ok: true)
        background({ current.stop() }) { [weak self] _ in self?.finishRecording(current, announce: true) }
    }
    /// Moves a finished recording to the Desktop.
    func finishRecording(_ finished: ScreenRecording, announce: Bool) {
        let output = outputURL(device: device.name, kind: "recording", ext: "mov")
        do {
            try FileManager.default.moveItem(at: finished.movie, to: output)
            if announce { note("Recording saved to \(output.deletingLastPathComponent().lastPathComponent)", ok: true) }
        } catch { if announce { note("Recording failed: \(error.localizedDescription)", ok: false) } }
    }

    func refreshAppearance() {
        let host = host
        background({ try host.isDark() }) { [weak self] result in
            guard let self, host === self.host else { return }
            self.dark = (try? result.get()) ?? nil
            self.chromeDirty = true
        }
    }
    func toggleAppearance() {
        guard controlAllowed(), let dark else { return }
        let host = host, target = dark ? "light" : "dark"
        background({ try host.setDark(!dark) }) { [weak self] result in
            switch result {
            case .success: self?.dark = !dark; self?.note("\(target) mode", ok: true)
            case .failure(let error): self?.note("Appearance failed: \(error)", ok: false)
            }
        }
    }
}
