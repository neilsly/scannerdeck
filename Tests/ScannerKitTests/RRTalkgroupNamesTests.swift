import XCTest
@testable import ScannerKit

final class RRTalkgroupNamesTests: XCTestCase {
    static func catalog() -> RRTrunkCatalog {
        func tg(_ id: Int, _ tgid: String, _ alpha: String, _ desc: String, _ cat: Int, _ enc: RREncryption = .none) -> RRTalkgroupItem {
            RRTalkgroupItem(id: id, talkgroup: ImportTalkgroup(name: alpha, tgid: tgid), alpha: alpha, description: desc,
                            categoryId: cat, encryption: enc)
        }
        return RRTrunkCatalog(systemId: 100, name: "MPSCS", type: "P25Standard", sites: [],
                              categories: [RRTalkgroupCategory(id: 7, name: "Kent County (41)"),
                                           RRTalkgroupCategory(id: 8, name: "State Police")],
                              talkgroups: [tg(1, "13533", "41FDE", "Kent County Fire - East", 7),
                                           tg(2, "11806", "41SPHLSEC2", "Spectrum Health Security 2", 7, .partial),
                                           tg(3, "03069", "D6NORTH", "State Police District 6 North", 8),
                                           tg(4, "13533", "DUPLICATE", "ignored", 8)])
    }

    func testBuildsFromCatalogAndLooksUpLikeTheScanner() throws {
        let t = RRTalkgroupNames(catalog: Self.catalog())
        XCTAssertEqual(t.systemId, 100)
        XCTAssertEqual(t.entries.count, 3)
        // The scanner reports "TGID:11806"; the hit stores that string.
        let e = try XCTUnwrap(t.entry(tgid: "TGID:11806"))
        XCTAssertEqual(e.name, "41SPHLSEC2")
        XCTAssertEqual(e.description, "Spectrum Health Security 2")
        XCTAssertEqual(e.category, "Kent County (41)")
        XCTAssertEqual(e.encryption, RREncryption.partial.rawValue)
        XCTAssertEqual(t.entry(tgid: "3069")?.name, "D6NORTH", "leading zeros don't matter")
        XCTAssertEqual(t.entry(tgid: "13533")?.name, "41FDE", "first entry wins")
        XCTAssertNil(t.entry(tgid: "TGID:---"))
        XCTAssertNil(t.entry(tgid: "99999"))
    }

    func testNameFallsBackToDescription() {
        XCTAssertEqual(RRTalkgroupNames.Entry(alpha: " ", description: "Kent Fire", category: "").name, "Kent Fire")
    }

    func testDiskRoundTripAndStaleness() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrnames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = Date(timeIntervalSinceNow: -8 * 24 * 3600)
        let t = RRTalkgroupNames(catalog: Self.catalog(), fetchedAt: old)
        try t.save(in: dir)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("junk.json"))
        let loaded = RRTalkgroupNames.loadAll(from: dir)
        XCTAssertEqual(loaded.count, 1)
        let back = try XCTUnwrap(loaded[100])
        XCTAssertEqual(back.entries, t.entries)
        XCTAssertEqual(back.fetchedAt.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
        XCTAssertTrue(back.isStale())
        XCTAssertFalse(RRTalkgroupNames(catalog: Self.catalog()).isStale())
        XCTAssertTrue(RRTalkgroupNames.loadAll(from: dir.appendingPathComponent("missing")).isEmpty)
    }
}
