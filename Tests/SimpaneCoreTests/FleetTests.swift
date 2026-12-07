import Foundation
import XCTest
@testable import SimpaneCore

final class FleetTests: XCTestCase {
    func testAgentsByDevice() throws {
        let json = """
        {"simulators": [{"udid": "1fa0755f-5134", "agents": [
            {"kind": "codex", "title": "", "note": "", "sessionId": "01a2", "via": "touch"},
            {"kind": "claude", "title": "laskoi-7b", "via": "claim"}]},
          {"udid": "AAAA", "agents": []}],
         "emulators": [{"avd": "Pixel_8", "agents": [{"kind": "codex", "title": "", "note": "modal Android QA", "via": "claim"}]}]}
        """
        let status = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let agents = FleetAgent.byDevice(status)
        XCTAssertEqual(agents["1FA0755F-5134"], [FleetAgent(kind: "claude", title: "laskoi-7b", via: "claim"), FleetAgent(kind: "codex", title: "01a2", via: "touch")])
        XCTAssertEqual(agents["AAAA"], [])
        XCTAssertEqual(agents["Pixel_8"]?.first?.label, "Codex · modal Android QA (claim)")
    }
}
