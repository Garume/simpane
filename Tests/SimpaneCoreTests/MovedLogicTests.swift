import XCTest
@testable import SimpaneCore

// Logic that used to live in the executable, pinned to how it behaved there.
final class LogLineTests: XCTestCase {
    func testAppleCompactLines() {
        XCTAssertEqual(LogLine.parseAppleLog("2026-11-05 01:03:10.659 I  Hello[99037:58e128] message"),
                       LogLine(time: "01:03:10.659", level: "I", text: "Hello[99037:58e128] message"))
        XCTAssertEqual(LogLine.parseAppleLog("\u{1b}[1mplain\ttext\u{1b}[0m"), LogLine(time: "", level: nil, text: "plain  text"))
        for noise in ["", "   ", "getpwuid_r failed", "Filtering the log data using …", "Timestamp               Ty Process"] {
            XCTAssertNil(LogLine.parseAppleLog(noise), noise)
        }
    }

    func testLogcatThreadtimeLines() {
        XCTAssertEqual(LogLine.parseLogcat("12-07 13:40:01.123  1234  1250 I Tag     : message"),
                       LogLine(time: "13:40:01.123", level: "I", text: "Tag     : message"))
        XCTAssertEqual(LogLine.parseLogcat("something else"), LogLine(time: "", level: nil, text: "something else"))
        XCTAssertNil(LogLine.parseLogcat("--------- beginning of main"))
        XCTAssertNil(LogLine.parseLogcat("  "))
    }
}

final class AndroidLogicTests: XCTestCase {
    func testPackageNames() {
        XCTAssertTrue(AndroidPackage.isName("com.example.app_2"))
        XCTAssertFalse(AndroidPackage.isName("com.example; rm -rf /"))
        XCTAssertFalse(AndroidPackage.isName(""))
    }

    func testRuntimePermissionsFromDumpsys() {
        let dump = """
        Packages:
          Package [com.example] (abc):
            install permissions:
              android.permission.INTERNET: granted=true
            User 0: ceDataInode=1
              runtime permissions:
                android.permission.CAMERA: granted=false, flags=[ USER_SET ]
                android.permission.ACCESS_FINE_LOCATION: granted=true
                android.permission.CAMERA: granted=false
                com.example.permission.CUSTOM: granted=true
              disabledComponents:
                com.example.Foo: granted=true
        """
        XCTAssertEqual(AndroidPackage.runtimePermissions(inDump: dump),
                       ["android.permission.ACCESS_FINE_LOCATION", "android.permission.CAMERA", "com.example.permission.CUSTOM"])
        XCTAssertEqual(AndroidPackage.runtimePermissions(inDump: "Package [x]\n  install permissions:\n"), [])
    }

    func testFontScaleSteps() {
        XCTAssertEqual(FontScale.describe(1.15), "115%")
        XCTAssertEqual(FontScale.next(after: 1.0, larger: true), 1.15)
        XCTAssertEqual(FontScale.next(after: 1.0, larger: false), 0.85)
        XCTAssertEqual(FontScale.next(after: 1.07, larger: true), 1.15)   // between steps
        XCTAssertEqual(FontScale.next(after: 2.0, larger: true), 2.0)     // stays at the ends
        XCTAssertEqual(FontScale.next(after: 0.85, larger: false), 0.85)
    }

    func testKeyCommandsJoinAndBecomeOneScript() {
        var list: [AndroidKeyCommand] = []
        AndroidKeyCommand.append(.keys([29]), to: &list)
        AndroidKeyCommand.append(.keys([30, 31]), to: &list)
        AndroidKeyCommand.append(.combination([113, 29]), to: &list)
        AndroidKeyCommand.append(.keys([66]), to: &list)
        XCTAssertEqual(list, [.keys([29, 30, 31]), .combination([113, 29]), .keys([66])])
        XCTAssertEqual(AndroidKeyCommand.script(list), "input keyevent 29 30 31; input keycombination 113 29; input keyevent 66")
    }
}

final class TextLogicTests: XCTestCase {
    func testShellQuoting() {
        XCTAssertEqual(ShellQuote.quote("simpane"), "simpane")
        XCTAssertEqual(ShellQuote.quote("--device=A1:b2"), "--device=A1:b2")
        XCTAssertEqual(ShellQuote.quote("two words"), "'two words'")
        XCTAssertEqual(ShellQuote.quote("it's"), "'it'\\''s'")
    }

    func testElapsedClock() {
        XCTAssertEqual(Elapsed.clock(0), "0:00")
        XCTAssertEqual(Elapsed.clock(65), "1:05")
        XCTAssertEqual(Elapsed.clock(3600), "60:00")
    }
}

final class ListCursorTests: XCTestCase {
    func testArrowsMoveWithinTheList() {
        XCTAssertEqual(ListCursor.step(2, key: "up", count: 5), 1)
        XCTAssertEqual(ListCursor.step(0, key: "up", count: 5), 0)
        XCTAssertEqual(ListCursor.step(3, key: "down", count: 5), 4)
        XCTAssertEqual(ListCursor.step(4, key: "down", count: 5), 4)
        XCTAssertEqual(ListCursor.step(0, key: "down", count: 0), 0)   // an empty list stays at 0
        XCTAssertNil(ListCursor.step(2, key: "return", count: 5))
    }
}
