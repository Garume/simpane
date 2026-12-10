import Foundation
import SimpaneCore

extension Viewer {
    // MARK: SimFleet

    /// Reads SimFleet's agents now and every 5 seconds. Without SimFleet each read fails at once (nothing listens).
    /// The timer's queue is serial for one handler at a time: a slow read delays the next instead of piling up.
    func watchFleet() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: 5, leeway: .seconds(1))
        // SimFleet's status can take a few seconds when it is busy: one slow or failed read keeps the last answer,
        // three in a row (about 15 seconds) mean SimFleet is gone.
        let misses = Locked(0), last = Locked<[String: [SimFleet.Agent]]?>(nil)
        timer.setEventHandler { [weak self] in
            var agents = SimFleet.agents(timeout: 4)
            if agents == nil, misses.update({ $0 += 1; return $0 }) < 3 { agents = last.get() } else if agents != nil { misses.set(0) }
            last.set(agents)
            self?.post {
                guard let self, agents != self.fleetAgents else { return }
                self.fleetAgents = agents; self.chromeDirty = true; self.previousChrome = ""
            }
        }
        timer.resume()
        fleetTimer = timer
    }

    /// The agents SimFleet has on a device, claims first.
    func agents(on info: DeviceInfo) -> [SimFleet.Agent] {
        fleetAgents?[info.platform == .ios ? info.id.uppercased() : info.id] ?? []
    }
    /// One line for the header and the device list: the first agent and how many more.
    func agentSummary(_ info: DeviceInfo) -> String? {
        let list = agents(on: info)
        guard let first = list.first else { return nil }
        return first.label + (list.count > 1 ? " +\(list.count - 1)" : "")
    }
}
