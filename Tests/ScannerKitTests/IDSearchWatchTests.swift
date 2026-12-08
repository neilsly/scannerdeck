import XCTest
@testable import ScannerKit

final class IDSearchWatchTests: XCTestCase {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A status update as the SDS100 sends it; `text` is the display line ("ID Searching...",
    /// "ID Scanning...", the toggle popup, or "" during a call).
    func info(_ text: String, system: String = "MPSCS", list: String? = "Home", mode: String = "Trunk Scan",
              tgid: String? = nil) throws -> ScannerInfo
    {
        let listXML = list.map { #"<MonitorList Name="\#($0)" />"# } ?? ""
        let tgidXML = tgid.map { #"<TGID Name="Fire" TGID="\#($0)" />"# } ?? ""
        let textXML = text.isEmpty ? "" : #"<ViewDescription><InfoArea1 Text="\#(text)" /></ViewDescription>"#
        return try XCTUnwrap(ScannerInfo(xml: """
        <ScannerInfo Mode="\(mode)" V_Screen="trunk_scan">
          \(listXML)<System Name="\(system)" SystemType="P25 Trunk" />\(tgidXML)\(textXML)
        </ScannerInfo>
        """))
    }

    func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    /// Feeds the same update every half second (the push interval) from `from` to `to`.
    @discardableResult
    func feed(_ w: inout IDSearchWatch, _ i: ScannerInfo, from: TimeInterval, to: TimeInterval) -> [IDSearchWatch.Change] {
        var changes: [IDSearchWatch.Change] = []
        var t = from
        while t <= to {
            let c = w.observe(i, now: at(t))
            if c != .none { changes.append(c) }
            t += 0.5
        }
        return changes
    }

    func testDropOutOfIDSearchIsReportedOnce() throws {
        var w = IDSearchWatch()
        feed(&w, try info("ID Searching..."), from: 0, to: 1)
        XCTAssertEqual(w.current, true)
        XCTAssertEqual(w.wanted, [IDSearchWatch.key(list: "Home", system: "MPSCS")])
        let changes = feed(&w, try info("ID Scanning..."), from: 2, to: 10)
        XCTAssertEqual(changes, [.lost("MPSCS")], "reported once, not on every update")
        XCTAssertEqual(w.lost, "MPSCS")
        XCTAssertEqual(w.current, false)
        // Back on (by the user on the scanner): the warning goes away.
        feed(&w, try info("ID Searching..."), from: 11, to: 11)
        XCTAssertNil(w.lost)
    }

    func testAStrayIDScanReadingIsNotAWarning() throws {
        var w = IDSearchWatch()
        feed(&w, try info("ID Searching..."), from: 0, to: 1)
        _ = w.observe(try info("ID Scanning..."), now: at(1.5))
        feed(&w, try info("ID Searching..."), from: 2, to: 4)
        XCTAssertEqual(feed(&w, try info("ID Scanning..."), from: 4.5, to: 5.5), [], "under lostDelay since the first ID Scan")
        XCTAssertNil(w.lost)
    }

    func testCallsInBetweenDontResetTheTimer() throws {
        var w = IDSearchWatch()
        feed(&w, try info("ID Searching..."), from: 0, to: 0)
        _ = w.observe(try info("ID Scanning..."), now: at(1))
        // On a call the display says neither.
        feed(&w, try info("", tgid: "TGID:11801"), from: 1.5, to: 20)
        XCTAssertNil(w.lost)
        XCTAssertEqual(w.observe(try info("ID Scanning..."), now: at(21)), .lost("MPSCS"))
    }

    func testSystemNeverInIDSearchIsNotAWarning() throws {
        var w = IDSearchWatch()
        XCTAssertEqual(feed(&w, try info("ID Scanning..."), from: 0, to: 10), [])
        XCTAssertTrue(w.wanted.isEmpty)
        XCTAssertEqual(w.current, false)
    }

    func testConventionalSystemAndMenusAreIgnored() throws {
        var w = IDSearchWatch(wanted: [IDSearchWatch.key(list: "Home", system: "MPSCS")])
        XCTAssertEqual(feed(&w, try info("Kent County Fire", system: "Kent Conv", mode: "Conventional Scan"), from: 0, to: 5), [])
        // The menu can mention ID Search; it says nothing about the system's state.
        XCTAssertEqual(feed(&w, try info("ID Search Off", mode: "Menu tree"), from: 6, to: 12), [])
        XCTAssertNil(w.lost)
    }

    /// Scanning two systems, one in ID Search and one not: neither warns, and a lost one
    /// doesn't come and go as the scanner moves between them.
    func testSeveralSystems() throws {
        var w = IDSearchWatch()
        let aOn = try info("ID Searching...", system: "A"), aOff = try info("ID Scanning...", system: "A")
        let bOn = try info("ID Searching...", system: "B"), bOff = try info("ID Scanning...", system: "B")
        for cycle in 0 ..< 3 {
            let base = Double(cycle) * 4
            feed(&w, aOn, from: base, to: base + 1)
            feed(&w, bOff, from: base + 1.5, to: base + 3.5)
        }
        XCTAssertNil(w.lost, "B was never in ID Search")
        // A goes off; the scanner keeps moving between A and B.
        var changes: [IDSearchWatch.Change] = []
        for cycle in 0 ..< 3 {
            let base = 20 + Double(cycle) * 2
            changes += feed(&w, aOff, from: base, to: base + 0.5)
            changes += feed(&w, bOff, from: base + 1, to: base + 1.5)
        }
        XCTAssertEqual(changes, [.lost("A")], "even though A is only shown a moment at a time")
        // B turned on doesn't hide A's warning.
        feed(&w, bOn, from: 30, to: 31)
        XCTAssertEqual(w.lost, "A")
        XCTAssertEqual(w.current, true, "current is B's")
        feed(&w, aOn, from: 32, to: 32)
        XCTAssertNil(w.lost)
    }

    /// ID Search is a setting of a system in a favorites list: the same system in another
    /// list, in ID Scan, isn't a warning.
    func testSameSystemInAnotherFavoritesList() throws {
        var w = IDSearchWatch()
        feed(&w, try info("ID Searching...", list: "Home"), from: 0, to: 1)
        XCTAssertEqual(feed(&w, try info("ID Scanning...", list: "Travel"), from: 2, to: 10), [])
        XCTAssertEqual(feed(&w, try info("ID Scanning...", list: "Home"), from: 11, to: 14), [.lost("MPSCS")])
    }

    func testCurrentIsPerSystemAndForgottenOnDisconnect() throws {
        var w = IDSearchWatch()
        _ = w.observe(try info("ID Searching...", system: "A"), now: at(0))
        XCTAssertEqual(w.current, true)
        _ = w.observe(try info("", system: "B", tgid: "TGID:100"), now: at(1))
        XCTAssertNil(w.current, "B's state isn't known yet")
        _ = w.observe(try info("ID Searching...", system: "B"), now: at(2))
        w.disconnected()
        XCTAssertNil(w.current)
    }

    func testKeepOffAndSettled() throws {
        let key = IDSearchWatch.key(list: "Home", system: "MPSCS")
        var w = IDSearchWatch(wanted: [key])
        XCTAssertEqual(feed(&w, try info("ID Scanning..."), from: 0, to: 3), [.lost("MPSCS")])
        w.keepOff(current: nil)
        XCTAssertNil(w.lost)
        XCTAssertFalse(w.wanted.contains(key))
        XCTAssertEqual(feed(&w, try info("ID Scanning..."), from: 4, to: 10), [], "kept off: no more warnings")

        // Keep Off with no warning showing forgets the system on screen.
        w.settled(true, key: key)
        XCTAssertTrue(w.wanted.contains(key))
        w.keepOff(current: try info("ID Scanning..."))
        XCTAssertTrue(w.wanted.isEmpty)

        // Turned back on by the app: the warning clears; turned off: not wanted any more.
        w = IDSearchWatch(wanted: [key, "other"])
        feed(&w, try info("ID Scanning..."), from: 0, to: 3)
        w.settled(false, key: "other")
        XCTAssertEqual(w.lost, "MPSCS", "another system's change leaves the warning")
        w.settled(true, key: key)
        XCTAssertNil(w.lost)
        w.settled(false, key: key)
        XCTAssertEqual(w.wanted, [])
    }

    /// While the app toggles, the in-between readings don't change what's wanted or warn.
    func testTogglingDoesntWarnOrLearn() throws {
        let key = IDSearchWatch.key(list: "Home", system: "MPSCS")
        var w = IDSearchWatch(wanted: [key])
        w.beginToggle(key: key)
        w.arm(at: at(0))
        XCTAssertEqual(feed(&w, try info("ID Scanning..."), from: 0, to: 2), [])
        XCTAssertEqual(feed(&w, try info("MPSCS&#13;ID Search Off"), from: 2.5, to: 6), [])
        XCTAssertNil(w.lost)
        w.endToggle()
        w.settled(false, key: key)
        XCTAssertEqual(feed(&w, try info("ID Scanning..."), from: 7, to: 12), [])

        w.beginToggle(key: key)
        feed(&w, try info("ID Searching..."), from: 13, to: 14)
        XCTAssertTrue(w.wanted.isEmpty, "only settled(_:key:) records the app's toggle")
    }

    /// The display still shows the old state right after Func, E: only the popup after the
    /// key press is acknowledged (or idle text well after it) confirms the toggle.
    func testToggleConfirmation() throws {
        let key = IDSearchWatch.key(list: "Home", system: "MPSCS")
        let scanning = try info("ID Scanning..."), searching = try info("ID Searching...")
        let popupOn = try info("Michigan&#13;ID Search On"), popupOff = try info("MPSCS&#13;ID Search Off")

        var w = IDSearchWatch()
        w.beginToggle(key: key)
        w.arm(at: at(0))
        _ = w.observe(scanning, now: at(0.1))
        XCTAssertNil(w.confirmation, "stale idle text")
        _ = w.observe(popupOff, now: at(0.2))
        XCTAssertNil(w.confirmation, "a popup before the key is acknowledged may be from the last press")
        w.keyAcknowledged()
        _ = w.observe(popupOn, now: at(0.3))
        XCTAssertEqual(w.confirmation, true)

        // No acknowledgement: the popup counts after popupDelay.
        w.arm(at: at(10))
        _ = w.observe(popupOn, now: at(10.5))
        XCTAssertNil(w.confirmation)
        _ = w.observe(popupOn, now: at(11))
        XCTAssertEqual(w.confirmation, true)

        // Popup missed: the idle text counts once the old text can't still be showing.
        w.arm(at: at(20))
        w.keyAcknowledged()
        _ = w.observe(scanning, now: at(20.5))
        XCTAssertNil(w.confirmation)
        _ = w.observe(searching, now: at(21.5))
        XCTAssertEqual(w.confirmation, true)

        // Another system on screen confirms nothing.
        w.arm(at: at(30))
        w.keyAcknowledged()
        _ = w.observe(try info("ID Search On", system: "Other"), now: at(32))
        XCTAssertNil(w.confirmation)

        // Not armed: nothing to confirm; ending clears it.
        w.endToggle()
        XCTAssertFalse(w.toggling)
        w.keyAcknowledged()
        _ = w.observe(popupOn, now: at(40))
        XCTAssertNil(w.confirmation)
    }

    func testPopupOnlyReading() throws {
        XCTAssertEqual(try info("MPSCS&#13;ID Search On").idSearchPopup, true)
        XCTAssertEqual(try info("MPSCS&#13;ID Search Off").idSearchPopup, false)
        XCTAssertNil(try info("ID Searching...").idSearchPopup)
        XCTAssertNil(try info("ID Scanning...").idSearchPopup)
    }

    func testKeys() {
        XCTAssertEqual(IDSearchWatch.key(list: nil, system: "MPSCS"), "MPSCS")
        XCTAssertEqual(IDSearchWatch.key(list: "", system: "MPSCS"), "MPSCS")
        XCTAssertNotEqual(IDSearchWatch.key(list: "Home", system: "MPSCS"), IDSearchWatch.key(list: "Travel", system: "MPSCS"))
    }
}
