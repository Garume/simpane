import Foundation
import SimpaneCore

/// Sends the same scroll gesture every time, so two viewers can be compared under the same load.
/// It talks to the device directly and does not need a viewer; run one beside it and watch
/// that viewer's numbers and CPU.
enum Bench {
    static func run(_ arguments: [String]) {
        let (positional, options) = parse(arguments, flags: [])
        let device = resolve(positional.first)
        guard device.isBooted else { fail("\(device.name) is not booted") }
        let seconds = Double(options["seconds"] ?? "") ?? 10
        let host = device.open()
        guard case .success(let hid) = host.makeInput() else { fail("Cannot send input to \(device.name)") }

        // Watch the screen too: how soon after each touch does the device redraw?
        let source = host.makeScreen()
        (hid as? AndroidInput)?.screen = source as? AndroidScreen
        let clock = TouchClock()
        struct Watch {
            var reaction = Samples(), changes = 0, lastChange = 0.0
            /// How far apart the screen changes are: <2, 2–6, 6–12, 12–20, 20–40, >40 ms.
            var gaps = [Int](repeating: 0, count: 6)
        }
        let watch = Locked(Watch())
        source.onChange = {
            let now = uptime()
            watch.update {
                $0.changes += 1
                if let sent = clock.take() { $0.reaction.add(now - sent) }
                if $0.lastChange > 0 { let ms = (now - $0.lastChange) * 1000; $0.gaps[ms < 2 ? 0 : ms < 6 ? 1 : ms < 12 ? 2 : ms < 20 ? 3 : ms < 40 ? 4 : 5] += 1 }
                $0.lastChange = now
            }
        }
        source.start()
        Thread.sleep(forTimeInterval: 0.5)
        watch.update { $0 = Watch() }

        // Up and down the middle of the screen: 0.4 s per stroke at 120 moves a second, 0.3 s rest.
        let started = uptime()
        var strokes = 0
        while uptime() - started < seconds {
            let down = strokes % 2 == 0, from = down ? 0.7 : 0.3, to = down ? 0.3 : 0.7, steps = 48
            hid.touch(down: true, x: 0.5, y: from, edge: 0); clock.mark(uptime())
            Thread.sleep(forTimeInterval: 0.016)
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                // Ease in and out, like a hand.
                let eased = t * t * (3 - 2 * t)
                hid.touch(down: true, x: 0.5, y: from + (to - from) * eased, edge: 0)
                Thread.sleep(forTimeInterval: 0.4 / Double(steps))
            }
            hid.touch(down: false, x: 0.5, y: to, edge: 0)
            Thread.sleep(forTimeInterval: 0.3)
            strokes += 1
        }
        let elapsed = uptime() - started
        Thread.sleep(forTimeInterval: 0.5)
        let counters = source.snapshotCounters()
        let result = watch.get(), samples = result.reaction, total = result.changes, gaps = result.gaps
        source.stop()
        print(String(format: "strokes %d in %.1f s · screen changes %d (%.0f per second) · callbacks %d, rechecks %d", strokes, elapsed, total, Double(total) / elapsed, counters.notified, counters.rechecks))
        print("touch down → first screen change (median / 99 %): \(samples.summary)")
        print("gaps between changes  <2 ms: \(gaps[0])  2–6: \(gaps[1])  6–12: \(gaps[2])  12–20: \(gaps[3])  20–40: \(gaps[4])  >40: \(gaps[5])")
    }
}
