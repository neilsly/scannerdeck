import Foundation
@testable import ScannerKit
import XCTest

/// Lines taken from a real SDS100 (firmware 1.27.00) Trunk Discovery run on MPSCS.
final class DiscoveryLogTests: XCTestCase {
    static let system = "Michigan's Public Safety Communications System (MPSCS)"

    static let summary = [
        "RunInfo_T\t40.759722\t-73.991825\t1.0\t2\tAll\tOn\t30\tKent County\t\(system)\t\tP25Standard\t\tKent County Simulcast\t0\tOn\tA",
        "Summary_T_Log\t13699\tENCRYPTED\t30\t3\t\t1\t0",
        "Summary_T_Log\t3100\tDIGITAL\t30\t3\t\t1\t0",
        "Summary_T_Log\t13532\tDIGITAL\t0\t1\tFire North\t1\t0",
        "Summary_T_Log\t1397\tDIGITAL\t30\t1\t\t1\t0",
        "Summary_T_Log\t1397\tENCRYPTED\t30\t1\t\t1\t0",
    ].joined(separator: "\r\n")

    static let detail = [
        "Detail_T_Log\t12/04/2026 01:19:35\t13699\tENCRYPTED\t4\t11413433\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 01:19:56\t3100\tDIGITAL\t1\t9343047\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 01:20:00\t3100\tDIGITAL\t6\t3002150\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 01:24:57\t13699\tENCRYPTED\t2\t0\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 02:10:11\t13532\tDIGITAL\t0\t3000101\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 03:00:00\t1397\tDIGITAL\t5\t0\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 03:05:00\t1397\tENCRYPTED\t7\t0\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 09:07:51\t3100\tDIGITAL\t0\t0\t\t\tNone\tNone",
        "Detail_T_Log\t12/04/2026 09:07:52\t13699\tENCRYPTED\t0\t0\t\t\tNone\tNone",
    ].joined(separator: "\r\n")

    let tz = TimeZone(identifier: "America/Detroit")!
    let folder = URL(fileURLWithPath: "/tmp/A_RUN0001")

    func testParsesRunHeaderAndCalls() throws {
        let run = try DiscoveryLog.parse(summary: Self.summary, detail: Self.detail, folder: folder, timeZone: tz)
        XCTAssertEqual(run.runName, "A_RUN0001")
        XCTAssertEqual(run.system, Self.system)
        XCTAssertEqual(run.site, "Kent County Simulcast")
        XCTAssertEqual(run.systemType, "P25Standard")
        XCTAssertEqual(run.recordLimit, 30)
        XCTAssertEqual(run.calls.count, 9)
        XCTAssertEqual(run.summary.count, 5)
        XCTAssertEqual(run.summary.first { $0.tgid == "13532" }?.name, "Fire North")

        let first = run.calls[0]
        XCTAssertEqual(first.tgid, "13699")
        XCTAssertTrue(first.encrypted)
        XCTAssertEqual(first.unitID, "11413433")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        XCTAssertEqual(cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: first.time),
                       DateComponents(year: 2026, month: 12, day: 4, hour: 1, minute: 19, second: 35))
        XCTAssertEqual(run.calls[3].unitID, "", "unit 0 means unknown")
    }

    func testEncryptionSets() throws {
        let run = try DiscoveryLog.parse(summary: Self.summary, detail: Self.detail, folder: folder, timeZone: tz)
        XCTAssertEqual(run.talkgroups, ["13699", "3100", "13532", "1397"])
        XCTAssertEqual(run.encryptedOnly, ["13699"])
        XCTAssertEqual(run.partlyEncrypted, ["1397"])
    }

    func testCallRecordsEstimateDurationAndCarrySource() throws {
        let run = try DiscoveryLog.parse(summary: Self.summary, detail: Self.detail, folder: folder, timeZone: tz)
        let records = run.callRecords()
        XCTAssertEqual(records.count, 9)
        XCTAssertTrue(records.allSatisfy { $0.source == "discovery:\(run.key)" && $0.site == "Kent County Simulcast" })
        // Counted seconds are used when present...
        XCTAssertEqual(records[2].duration, 6)
        // ...otherwise the talkgroup's median counted length in the run (3100: 1 and 6 → 6).
        XCTAssertEqual(records[7].duration, 6)
        // Talkgroup with no counted seconds at all falls back to 3 s.
        XCTAssertEqual(records[4].duration, 3)
        XCTAssertEqual(records[4].name, "Fire North")

        let summaries = ActivityAnalyzer.summarize(records)
        XCTAssertEqual(summaries.first { $0.tgid == "13699" }?.heardEncryption, .full)
        XCTAssertEqual(summaries.first { $0.tgid == "1397" }?.heardEncryption, .partial)
        XCTAssertEqual(summaries.first { $0.tgid == "3100" }?.heardEncryption, RREncryption.none)
    }

    func testLiveRecordsHaveUnknownEncryption() {
        let r = CallRecord(start: Date(), end: Date(), system: "S", site: "X", tgid: "1")
        XCTAssertNil(ActivityAnalyzer.summarize([r]).first?.heardEncryption)
    }

    func testOldHistoryLinesStillDecode() throws {
        let line = #"{"department":"","end":"2026-12-03T10:00:05Z","frequency":"","name":"","site":"S","start":"2026-12-03T10:00:00Z","system":"Sys","tgid":"5","unitID":""}"#
        let r = try ActivityLogFile.decoder.decode(CallRecord.self, from: Data(line.utf8))
        XCTAssertNil(r.source)
        XCTAssertNil(r.encrypted)
    }

    func testLoadsFolderWithClips() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("disc-\(UUID().uuidString)")
        let runDir = root.appendingPathComponent("discovery/Trunk/A_RUN0001")
        let clipDir = runDir.appendingPathComponent("3100_D")
        try FileManager.default.createDirectory(at: clipDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.summary.write(to: runDir.appendingPathComponent("summary.log"), atomically: true, encoding: .utf8)
        try Self.detail.write(to: runDir.appendingPathComponent("detail.log"), atomically: true, encoding: .utf8)
        for name in ["00-20-01_04-12-2026.wav", "56-19-01_04-12-2026.wav"] {
            try Data([0]).write(to: clipDir.appendingPathComponent(name))
        }

        XCTAssertEqual(DiscoveryLog.trunkRunFolders(in: root).map(\.lastPathComponent), ["A_RUN0001"])
        let run = try DiscoveryLog.load(runDir, timeZone: tz)
        XCTAssertEqual(run.calls.count, 9)
        XCTAssertEqual(run.clips["3100"]?.map(\.lastPathComponent), ["56-19-01_04-12-2026.wav", "00-20-01_04-12-2026.wav"])
    }

    /// Run against a real card: `DISCOVERY_RUN=/Volumes/.../A_RUN0001 swift test --filter DiscoveryLogTests`.
    func testRealRunIfAvailable() throws {
        guard let path = ProcessInfo.processInfo.environment["DISCOVERY_RUN"] else { throw XCTSkip("DISCOVERY_RUN not set") }
        let run = try DiscoveryLog.load(URL(fileURLWithPath: path))
        print("Real run: \(run.system) / \(run.site): \(run.calls.count) calls, \(run.talkgroups.count) TGs, "
            + "\(run.encryptedOnly.count) encrypted, \(run.partlyEncrypted.count) partial, \(run.clips.values.map(\.count).reduce(0, +)) clips, "
            + "\(run.start.map { "\($0)" } ?? "-") → \(run.end.map { "\($0)" } ?? "-")")
        XCTAssertFalse(run.calls.isEmpty)
        XCTAssertEqual(run.callRecords().count, run.calls.count)
    }

    func testClipTimeCollisionSuffixAndNumericRunPrefix() {
        let utc = TimeZone(identifier: "UTC")!
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 4; c.hour = 1; c.minute = 19; c.second = 56
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        let t = cal.date(from: c)!
        func time(_ name: String) -> Date? { DiscoveryLog.clipTime(URL(fileURLWithPath: "/c/\(name)"), timeZone: utc) }
        XCTAssertEqual(time("56-19-01_04-12-2026.wav"), t)
        XCTAssertEqual(time("LIVE_56-19-01_04-12-2026.wav"), t)
        XCTAssertEqual(time("LIVE_56-19-01_04-12-2026_2.wav"), t, "collision suffix ignored")
        XCTAssertEqual(time("A_RUN0002_56-19-01_04-12-2026.wav"), t)
        // A run name that is itself a number must not shift the fields (it used to give no time; never a wrong one).
        XCTAssertNil(time("7_56-19-01_04-12-2026.wav"))
    }
}
