import Foundation
import SimpaneCore

/// SimFleet, a local manager for a fleet of simulators and emulators shared by coding agents
/// (https://www.npmjs.com/package/simfleet). When it runs, it knows which agent session holds or last
/// touched each device; simpane shows that, and opens a device in SimFleet's dashboard.
/// Everything here is optional: without SimFleet, `agents()` returns nil and nothing is shown.
enum SimFleet {
    /// Where SimFleet serves its dashboard and API. `SIMFLEET_URL` overrides it.
    static let base: URL = {
        let value = ProcessInfo.processInfo.environment["SIMFLEET_URL"].flatMap { $0.isEmpty ? nil : $0 } ?? "http://127.0.0.1:8790"
        return URL(string: value.hasSuffix("/") ? String(value.dropLast()) : value) ?? URL(string: "http://127.0.0.1:8790")!
    }()

    typealias Agent = FleetAgent

    /// The agents on each device, keyed by simulator UDID (upper case) or AVD name. Nil when SimFleet is not running.
    static func agents(timeout: Double = 1.5) -> [String: [Agent]]? {
        guard let data = get("/api/v1/status", timeout: timeout),
              let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return FleetAgent.byDevice(status)
    }

    /// The device's page on the dashboard.
    static func dashboardURL(device id: String) -> URL {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id
        return URL(string: base.absoluteString + "/#device/" + encoded)!
    }

    static func openDashboard(device id: String) throws {
        try Shell.run("/usr/bin/open", [dashboardURL(device: id).absoluteString], timeout: 10)
    }

    /// Shows the simulator in Simulator.app (Device Hub from Xcode 27). Through SimFleet when it runs, which
    /// picks the right app; otherwise straight with `open`.
    static func openSimulatorWindow(udid: String) throws {
        if post("/api/v1/simulators/\(udid)/open", timeout: 10) { return }
        try Shell.run("/usr/bin/open", ["-a", "Simulator", "--args", "-CurrentDeviceUDID", udid], timeout: 10)
    }

    // MARK: HTTP

    private static func get(_ path: String, timeout: Double) -> Data? {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = "GET"
        return send(request, timeout: timeout)
    }

    /// True when SimFleet took the request.
    private static func post(_ path: String, timeout: Double) -> Bool {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = Data("{}".utf8)
        return send(request, timeout: timeout) != nil
    }

    private static func send(_ request: URLRequest, timeout: Double) -> Data? {
        let done = DispatchSemaphore(value: 0)
        let box = Locked<Data?>(nil)
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            if let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) { box.set(data ?? Data()) }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + timeout + 0.5) == .timedOut { task.cancel(); return nil }
        return box.get()
    }
}
