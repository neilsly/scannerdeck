import XCTest
@testable import ScannerKit

/// Backlog #1: site activity discovery.
final class ActivityTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Detroit")!
        return c
    }()

    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func call(_ tgid: String, _ start: Date, seconds: Double = 10, site: String = "Grand Rapids Simulcast",
              name: String = "", unit: String = "") -> CallRecord
    {
        CallRecord(start: start, end: start.addingTimeInterval(seconds), system: "MPSCS", site: site,
                   tgid: tgid, name: name, unitID: unit)
    }

    func testNormalizesScannerTGIDFormat() {
        XCTAssertEqual(CallRecord.normalize(tgid: "TGID:2101"), "2101")
        XCTAssertEqual(CallRecord.normalize(tgid: " 2101 "), "2101")
        XCTAssertEqual(call("TGID:7", at(1, 8)).tgid, "7")
    }

    func testSummaryCountsAirtimeHoursAndPatterns() {
        let calls = [
            // Regular: heard on two days.
            call("1201", at(1, 7, 10), seconds: 20, name: "KCSO Disp", unit: "UID:1"),
            call("1201", at(1, 8, 0), seconds: 30, unit: "UID:2"),
            call("1201", at(2, 7, 30), seconds: 10, name: "KCSO Disp"),
            // Visiting: one 1-hour burst on day 3, log spans day 1 → day 3.
            call("5555", at(3, 14, 0)),
            call("5555", at(3, 15, 0)),
            // Learning would apply if history were short; here it's a single call late on day 3.
            call("42", at(3, 23, 0)),
            // Another site is summarised separately.
            call("1201", at(1, 9), site: "Rockford"),
        ]
        let summary = ActivityAnalyzer.summarize(calls, calendar: calendar)
        let gr = summary.filter { $0.site == "Grand Rapids Simulcast" }
        XCTAssertEqual(gr.map(\.tgid), ["1201", "5555", "42"]) // busiest first

        let disp = gr[0]
        XCTAssertEqual(disp.calls, 3)
        XCTAssertEqual(disp.airtime, 60, accuracy: 0.001)
        XCTAssertEqual(disp.distinctDays, 2)
        XCTAssertEqual(disp.pattern, .regular)
        XCTAssertEqual(disp.heardName, "KCSO Disp")
        XCTAssertEqual(disp.unitIDs, ["UID:1", "UID:2"])
        XCTAssertEqual(disp.hourCounts[7], 2)
        XCTAssertEqual(disp.hourCounts[8], 1)
        XCTAssertEqual(disp.busiestHours, "7 AM–9 AM")

        XCTAssertEqual(gr[1].pattern, .visiting)
        XCTAssertEqual(gr[2].pattern, .visiting) // a single call is also a short burst
        XCTAssertEqual(summary.filter { $0.site == "Rockford" }.map(\.calls), [1])
    }

    func testNotEnoughHistoryIsLearning() {
        let summary = ActivityAnalyzer.summarize([call("1", at(1, 8)), call("2", at(1, 9))], calendar: calendar)
        XCTAssertEqual(Set(summary.map(\.pattern)), [.learning])
    }

    func testScannerPlaceholderNamesAreIgnored() {
        let summary = ActivityAnalyzer.summarize([call("9", at(1, 8), name: "TGID 9")], calendar: calendar)
        XCTAssertEqual(summary[0].heardName, "")
    }

    func testHourRangeLabels() {
        XCTAssertEqual(ActivityAnalyzer.hourRange(0, 1), "12 AM")
        XCTAssertEqual(ActivityAnalyzer.hourRange(11, 14), "11 AM–2 PM")
    }

    func testLogFileRoundTripAndTornLine() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ActivityLogFile(url: dir.appendingPathComponent("activity.jsonl"))
        let a = call("1", at(1, 8)), b = call("2", at(1, 9), name: "Two")
        try log.append([a])
        try log.append([b])
        // Simulate a crash mid-write.
        let handle = try FileHandle(forWritingTo: log.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"start\":".utf8))
        try handle.close()
        XCTAssertEqual(log.load(), [a, b])
        try log.rewrite([b])
        XCTAssertEqual(log.load(), [b])
    }

    /// On a trunked site's control channel the scanner shows `TGID:---`; that's not a call.
    func testPlaceholderTalkgroupIsNotACall() throws {
        XCTAssertFalse(CallRecord.isTalkgroupID("TGID:---"))
        XCTAssertFalse(CallRecord.isTalkgroupID("---"))
        XCTAssertFalse(CallRecord.isTalkgroupID(""))
        XCTAssertTrue(CallRecord.isTalkgroupID("TGID:3152"))

        let t = Date()
        let junk = CallRecord(start: t, end: t, system: "S", site: "A", tgid: "---", name: "TGID ---")
        let real = CallRecord(start: t, end: t.addingTimeInterval(5), system: "S", site: "A", tgid: "3152")
        XCTAssertEqual(ActivityAnalyzer.summarize([junk, real]).map(\.tgid), ["3152"])

        let xml = """
        <ScannerInfo Mode="Trunk Scan" V_Screen="trunk_scan">
          <System Name="MPSCS" /><Site Name="Kent County Simulcast" />
          <TGID Name="" TGID="TGID:---" />
          <SiteFrequency Freq=" 853.250000MHz" />
          <Property Sig="5" />
        </ScannerInfo>
        """
        let info = try XCTUnwrap(ScannerInfo(xml: xml))
        XCTAssertNil(info.tgid)
        XCTAssertNil(info.channelName)
        XCTAssertFalse(info.isOnChannel)
    }
}
