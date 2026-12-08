import Foundation
@testable import ScannerKit
import XCTest

final class ClipRetentionTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86400

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("ClipRetentionTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("clips", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root.deletingLastPathComponent())
    }

    /// Writes `bytes` bytes at `rel` (under `base`, default the root) modified `age` seconds before `now`.
    @discardableResult
    private func file(_ rel: String, bytes: Int = 100, age: TimeInterval, base: URL? = nil) throws -> URL {
        let url = (base ?? root).appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func live(_ n: Int, tg: String = "2101", site: String = "Kent") -> String {
        "MPSCS/\(site)/\(tg)/LIVE_\(String(format: "%02d", n % 60))-00-12_01-12-2026.wav"
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func apply(_ policy: ClipRetention.Policy) -> ClipRetention.Result {
        ClipRetention.apply(root: root, policy: policy, now: now, protectRecent: 0)
    }

    // MARK: Names

    func testLiveClipNames() {
        XCTAssertTrue(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026.wav"))
        XCTAssertTrue(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026_2.wav"))
        XCTAssertTrue(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026_13.wav"))
        XCTAssertTrue(ClipRetention.isLiveClipName(ClipPaths.liveClipFileName(start: now, collision: 3)))
        XCTAssertFalse(ClipRetention.isLiveClipName("A_RUN0002_08-18-08_05-12-2026.wav"))
        XCTAssertFalse(ClipRetention.isLiveClipName("08-18-08_05-12-2026.wav"))
        XCTAssertFalse(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026.WAV"))
        XCTAssertFalse(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026.wav.txt"))
        XCTAssertFalse(ClipRetention.isLiveClipName("LIVE_notes.wav"))
        XCTAssertFalse(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026_.wav"))
        XCTAssertFalse(ClipRetention.isLiveClipName("LIVE_05-04-12_07-12-2026_x.wav"))
        XCTAssertFalse(ClipRetention.isLiveClipName("live_05-04-12_07-12-2026.wav"))
    }

    // MARK: Policies

    func testTranscriptSidecarIsDeletedWithItsClip() throws {
        let old = try file(live(1, tg: "3001"), age: 40 * 86400)
        let oldSidecar = ClipTranscript.sidecarURL(for: old)
        try Data("{}".utf8).write(to: oldSidecar)
        let kept = try file(live(2), age: 86400)
        let keptSidecar = ClipTranscript.sidecarURL(for: kept)
        try Data("{}".utf8).write(to: keptSidecar)

        let result = apply(.init(maxAgeDays: 30))
        XCTAssertEqual(result.deleted, [old])
        XCTAssertFalse(exists(oldSidecar))
        XCTAssertFalse(exists(old.deletingLastPathComponent()), "folder emptied by clip + sidecar is pruned")
        XCTAssertTrue(exists(kept))
        XCTAssertTrue(exists(keptSidecar))
    }

    func testMaxAgeDeletesOldLiveClipsOnly() throws {
        let old = try file(live(1), age: 31 * day)
        let older = try file(live(2), age: 90 * day)
        let fresh = try file(live(3), age: 29 * day)
        let r = apply(.init(maxAgeDays: 30))
        XCTAssertEqual(r.deleted, [older, old])
        XCTAssertEqual(r.deletedBytes, 200)
        XCTAssertEqual(r.usage, .init(count: 1, bytes: 100))
        XCTAssertFalse(exists(old))
        XCTAssertFalse(exists(older))
        XCTAssertTrue(exists(fresh))
        XCTAssertTrue(r.failed.isEmpty)
    }

    func testSizeCapDeletesOldestFirst() throws {
        let a = try file(live(1), bytes: 400, age: 5 * day)
        let b = try file(live(2), bytes: 400, age: 4 * day)
        let c = try file(live(3), bytes: 400, age: 3 * day)
        let d = try file(live(4, tg: "3000"), bytes: 400, age: 2 * day)
        let r = apply(.init(maxBytes: 1000))
        XCTAssertEqual(r.deleted, [a, b])
        XCTAssertEqual(r.deletedBytes, 800)
        XCTAssertEqual(r.usage, .init(count: 2, bytes: 800))
        XCTAssertTrue(exists(c))
        XCTAssertTrue(exists(d))
    }

    func testSizeCapExactlyAtLimitKeepsEverything() throws {
        try file(live(1), bytes: 500, age: 2 * day)
        try file(live(2), bytes: 500, age: 1 * day)
        let r = apply(.init(maxBytes: 1000))
        XCTAssertTrue(r.deleted.isEmpty)
        XCTAssertEqual(r.usage, .init(count: 2, bytes: 1000))
    }

    func testAgeThenSize() throws {
        let ancient = try file(live(1), bytes: 100, age: 60 * day)
        let a = try file(live(2), bytes: 300, age: 10 * day)
        let b = try file(live(3), bytes: 300, age: 9 * day)
        let c = try file(live(4), bytes: 300, age: 1 * day)
        let r = apply(.init(maxAgeDays: 30, maxBytes: 650))
        XCTAssertEqual(r.deleted, [ancient, a])
        XCTAssertEqual(r.usage, .init(count: 2, bytes: 600))
        XCTAssertTrue(exists(b))
        XCTAssertTrue(exists(c))
    }

    func testForeverAndUnlimitedDeleteNothing() throws {
        let a = try file(live(1), bytes: 10000, age: 3650 * day)
        let b = try file(live(2), bytes: 10000, age: 1 * day)
        let r = apply(.unlimited)
        XCTAssertTrue(r.deleted.isEmpty)
        XCTAssertEqual(r.usage, .init(count: 2, bytes: 20000))
        XCTAssertTrue(exists(a) && exists(b))
        // Forever with a large enough cap: also nothing.
        XCTAssertTrue(apply(.init(maxAgeDays: nil, maxBytes: 1 << 40)).deleted.isEmpty)
        // No age limit, but a cap: only size matters.
        XCTAssertEqual(apply(.init(maxAgeDays: nil, maxBytes: 10000)).deleted, [a])
    }

    func testDiscoveryAndOtherFilesAreNeverTouchedOrCounted() throws {
        let discovery = try file("MPSCS/Kent/2101/A_RUN0002_08-18-08_05-12-2025.wav", bytes: 5000, age: 400 * day)
        let bare = try file("MPSCS/Kent/2101/08-18-08_05-12-2025.wav", bytes: 5000, age: 400 * day)
        let notes = try file("MPSCS/Kent/2101/LIVE_notes.txt", bytes: 5000, age: 400 * day)
        let upper = try file("MPSCS/Kent/2101/LIVE_01-00-12_01-12-2025.WAV", bytes: 5000, age: 400 * day)
        let topLevel = try file("readme.txt", bytes: 5000, age: 400 * day)
        let liveOld = try file(live(1), bytes: 10, age: 400 * day)
        let r = apply(.init(maxAgeDays: 1, maxBytes: 0))
        XCTAssertEqual(r.deleted, [liveOld])
        XCTAssertEqual(r.usage, .init(count: 0, bytes: 0))
        for url in [discovery, bare, notes, upper, topLevel] { XCTAssertTrue(exists(url), url.lastPathComponent) }
        // Their folder still holds Discovery clips, so it stays.
        XCTAssertTrue(r.removedDirectories.isEmpty)
        XCTAssertEqual(ClipRetention.usage(root: root), .init(count: 0, bytes: 0))
    }

    func testEmptiedDirectoriesArePrunedUpToRoot() throws {
        try file(live(1, tg: "100", site: "A"), age: 40 * day)
        try file(live(2, tg: "200", site: "A"), age: 40 * day)
        let keep = try file(live(3, tg: "300", site: "B"), age: 1 * day)
        try file(live(4, tg: "400", site: "B"), age: 40 * day)
        // Empty folders the retention didn't empty are left alone.
        let untouchedEmpty = root.appendingPathComponent("Other/Site/9", isDirectory: true)
        try fm.createDirectory(at: untouchedEmpty, withIntermediateDirectories: true)

        let r = apply(.init(maxAgeDays: 30))
        XCTAssertEqual(r.deleted.count, 3)
        let sys = root.appendingPathComponent("MPSCS")
        XCTAssertFalse(exists(sys.appendingPathComponent("A/100")))
        XCTAssertFalse(exists(sys.appendingPathComponent("A/200")))
        XCTAssertFalse(exists(sys.appendingPathComponent("A")))
        XCTAssertFalse(exists(sys.appendingPathComponent("B/400")))
        XCTAssertTrue(exists(sys.appendingPathComponent("B")))
        XCTAssertTrue(exists(keep))
        XCTAssertTrue(exists(untouchedEmpty))
        XCTAssertTrue(exists(root))
        XCTAssertEqual(Set(r.removedDirectories.map(\.lastPathComponent)), ["100", "200", "A", "400"])

        // Deleting the last clip removes the system folder too, but never the root.
        let r2 = apply(.init(maxBytes: 0))
        XCTAssertEqual(r2.deleted, [keep])
        XCTAssertFalse(exists(sys))
        XCTAssertTrue(exists(root))
    }

    func testSymlinksAreNotFollowedOrDeleted() throws {
        // Live clips outside the root, reachable only through links.
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
        let outsideClip = try file("S/X/1/LIVE_01-00-12_01-12-2025.wav", bytes: 1000, age: 400 * day, base: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("LinkedSystem"), withDestinationURL: outside)
        let tgDir = root.appendingPathComponent("MPSCS/Kent/2101", isDirectory: true)
        try fm.createDirectory(at: tgDir, withIntermediateDirectories: true)
        let fileLink = tgDir.appendingPathComponent("LIVE_02-00-12_01-12-2025.wav")
        try fm.createSymbolicLink(at: fileLink, withDestinationURL: outsideClip)
        let real = try file(live(3), bytes: 10, age: 400 * day)

        XCTAssertEqual(ClipRetention.scan(root: root).map(\.url), [real])
        let r = apply(.init(maxAgeDays: 1, maxBytes: 0))
        XCTAssertEqual(r.deleted, [real])
        XCTAssertTrue(exists(outsideClip))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: fileLink.path))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("LinkedSystem").path))
        // The talkgroup folder still holds the link, so it isn't pruned.
        XCTAssertTrue(exists(tgDir))
    }

    func testRecentClipsAreProtected() throws {
        let old = try file(live(1), bytes: 100, age: 2 * day)
        let writing = try file(live(2), bytes: 5000, age: 30)
        let r = ClipRetention.apply(root: root, policy: .init(maxBytes: 100), now: now, protectRecent: 600)
        XCTAssertEqual(r.deleted, [old])
        XCTAssertTrue(exists(writing))
        XCTAssertEqual(r.usage, .init(count: 1, bytes: 5000))
    }

    func testMissingRootIsHarmless() {
        let missing = root.appendingPathComponent("nope", isDirectory: true)
        let r = ClipRetention.apply(root: missing, policy: .init(maxAgeDays: 1, maxBytes: 0), now: now)
        XCTAssertEqual(r, ClipRetention.Result())
    }

    func testSelectionIsPure() {
        let u = { (n: String) in URL(fileURLWithPath: "/clips/S/s/1/\(n)") }
        let clips = [
            ClipRetention.Clip(url: u("c"), bytes: 10, modified: now.addingTimeInterval(-1 * day)),
            ClipRetention.Clip(url: u("a"), bytes: 10, modified: now.addingTimeInterval(-3 * day)),
            ClipRetention.Clip(url: u("b"), bytes: 10, modified: now.addingTimeInterval(-2 * day)),
        ]
        XCTAssertEqual(ClipRetention.selectForDeletion(clips, policy: .init(maxBytes: 15), now: now).map(\.url),
                       [u("a"), u("b")])
        XCTAssertEqual(ClipRetention.selectForDeletion(clips, policy: .init(maxAgeDays: 2), now: now).map(\.url),
                       [u("a")])
        XCTAssertEqual(ClipRetention.selectForDeletion(clips, policy: .unlimited, now: now), [])
    }
}
