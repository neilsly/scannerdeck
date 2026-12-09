import Foundation
@testable import ScannerKit
import XCTest

final class ClipTranscriptTests: XCTestCase {
    func testSidecarURLSitsNextToClip() {
        let clip = URL(fileURLWithPath: "/clips/MPSCS/Kent County Simulcast/3159/LIVE_08-18-08_05-12-2026.wav")
        XCTAssertEqual(ClipTranscript.sidecarURL(for: clip).path,
                       "/clips/MPSCS/Kent County Simulcast/3159/LIVE_08-18-08_05-12-2026.json")
        let collided = URL(fileURLWithPath: "/c/LIVE_08-18-08_05-12-2026_2.wav")
        XCTAssertEqual(ClipTranscript.sidecarURL(for: collided).lastPathComponent, "LIVE_08-18-08_05-12-2026_2.json")
    }

    func testBuildsTextAndConfidenceFromSegments() {
        let t = ClipTranscript(segments: [
            .init(start: 1.0, end: 2.9, text: " Engine 3, respond.", confidence: 0.8),
            .init(start: 3.0, end: 3.5, text: "   ", confidence: nil),
            .init(start: 4.9, end: 8.2, text: "10 4. ", confidence: 0.4),
        ], engine: "test", locale: "en-US")
        XCTAssertEqual(t.text, "Engine 3, respond. 10 4.")
        XCTAssertEqual(t.confidence ?? 0, 0.6, accuracy: 1e-9)
        XCTAssertTrue(t.hasSpeech)
        XCTAssertFalse(ClipTranscript(segments: [], engine: "test", locale: "en-US").hasSpeech)
        XCTAssertNil(ClipTranscript(segments: [], engine: "test", locale: "en-US").confidence)
    }

    func testRoundTripsThroughJSON() throws {
        let t = ClipTranscript(text: "Engine 3 med 0 at 237 Jefferson Avenue southeast.",
                               segments: [.init(start: 0.5, end: 6.25, text: "Engine 3 med 0 at 237 Jefferson Avenue southeast.", confidence: 0.74)],
                               confidence: 0.74, engine: "apple-speechtranscriber", locale: "en-US",
                               createdAt: Date(timeIntervalSince1970: 1_796_000_000), audioDuration: 20.5,
                               processingSeconds: 0.12)
        let data = try ClipTranscript.encode(t)
        XCTAssertEqual(try ClipTranscript.decode(data), t)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"createdAt\" : \"2026-11-30T00:53:20Z\""), json)
        XCTAssertTrue(json.contains("\"engine\" : \"apple-speechtranscriber\""))
        XCTAssertTrue(json.contains("\"version\" : 1"))
    }

    func testDecodesMinimalSidecarAndErrorSidecar() throws {
        let minimal = #"{"version":1,"text":"","segments":[],"engine":"x","locale":"en-US","createdAt":"2026-12-07T10:00:00Z"}"#
        let t = try ClipTranscript.decode(Data(minimal.utf8))
        XCTAssertFalse(t.hasSpeech)
        XCTAssertNil(t.confidence)
        XCTAssertNil(t.error)
        let bad = ClipTranscript(text: "", engine: "x", locale: "en-US", error: "not a WAV file")
        XCTAssertEqual(try ClipTranscript.decode(ClipTranscript.encode(bad)).error, "not a WAV file")
    }

    func testWriteLoadAndScan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tg = root.appendingPathComponent("Sys/Site/3159", isDirectory: true)
        try FileManager.default.createDirectory(at: tg, withIntermediateDirectories: true)
        let old = tg.appendingPathComponent("LIVE_00-00-10_06-12-2026.wav")
        let newer = tg.appendingPathComponent("LIVE_00-00-12_07-12-2026.wav")
        let newest = tg.appendingPathComponent("LIVE_30-15-12_07-12-2026.wav")
        let done = tg.appendingPathComponent("LIVE_00-00-09_06-12-2026.wav")
        let fresh = tg.appendingPathComponent("LIVE_00-00-13_07-12-2026.wav")
        for u in [old, newer, newest, done, fresh] { try Data([0]).write(to: u) }
        // Everything but `fresh` is old enough to backfill.
        let past = Date().addingTimeInterval(-3600)
        for u in [old, newer, newest, done] { try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: u.path) }

        XCTAssertNil(ClipTranscript.load(for: done))
        let t = ClipTranscript(text: "copy", engine: "x", locale: "en-US", createdAt: Date(timeIntervalSince1970: 0))
        try t.write(for: done)
        XCTAssertEqual(ClipTranscript.load(for: done), t)
        XCTAssertTrue(ClipTranscript.exists(for: done))

        let scan = TranscriptScan.scan(root: root, minAge: 60)
        XCTAssertEqual(scan.transcribed, 1)
        XCTAssertEqual(scan.pending.map(\.lastPathComponent), [newest, newer, old].map(\.lastPathComponent))
        XCTAssertEqual(TranscriptScan.scan(root: root, minAge: 0).pending.first?.lastPathComponent, fresh.lastPathComponent)
        XCTAssertEqual(TranscriptScan.scan(root: root.appendingPathComponent("missing")).pending, [])
    }

    func testNewestFirstUsesNameTimeThenFallback() {
        let a = URL(fileURLWithPath: "/c/LIVE_00-00-10_07-12-2026.wav")
        let b = URL(fileURLWithPath: "/c/A_RUN0002_59-59-23_06-12-2026.wav")
        let c = URL(fileURLWithPath: "/c/odd.wav")
        let d = URL(fileURLWithPath: "/c/LIVE_00-00-10_07-12-2026_2.wav")
        let order = TranscriptScan.newestFirst([c, b, a, d], timeZone: TimeZone(identifier: "UTC")!,
                                               fallbackTime: { $0 == c ? Date(timeIntervalSince1970: 0) : nil })
        XCTAssertEqual(order, [a, d, b, c])
    }
}

final class TranscriptionQueueTests: XCTestCase {
    func u(_ n: String) -> URL { URL(fileURLWithPath: "/clips/\(n).wav") }

    func testLiveBeforeBackfillNewestFirst() {
        var q = TranscriptionQueue()
        XCTAssertEqual(q.setBackfill([u("b3"), u("b2"), u("b1")]), 3)
        q.enqueueLive(u("l1"))
        q.enqueueLive(u("l2"))
        XCTAssertEqual(q.count, 5)
        XCTAssertEqual(q.liveCount, 2)
        var order: [String] = []
        var kinds: [TranscriptionQueue.Kind] = []
        while let item = q.next() {
            order.append(item.url.deletingPathExtension().lastPathComponent)
            kinds.append(item.kind)
        }
        XCTAssertEqual(order, ["l2", "l1", "b3", "b2", "b1"])
        XCTAssertEqual(kinds, [.live, .live, .backfill, .backfill, .backfill])
        XCTAssertTrue(q.isEmpty)
        XCTAssertNil(q.next())
    }

    func testLiveArrivingMidBackfillJumpsAhead() {
        var q = TranscriptionQueue()
        q.setBackfill([u("b2"), u("b1")])
        XCTAssertEqual(q.next()?.url, u("b2"))
        q.enqueueLive(u("l1"))
        XCTAssertEqual(q.next(), .init(url: u("l1"), kind: .live))
        XCTAssertEqual(q.next()?.url, u("b1"))
    }

    func testNoDuplicatesAndPromotion() {
        var q = TranscriptionQueue()
        XCTAssertTrue(q.enqueueLive(u("a")))
        XCTAssertFalse(q.enqueueLive(u("a")))
        XCTAssertFalse(q.enqueueLive(URL(fileURLWithPath: "/clips/./a.wav")))
        // Backfill skips clips already queued as live, and repeated entries.
        XCTAssertEqual(q.setBackfill([u("b"), u("a"), u("b"), u("c")]), 2)
        XCTAssertEqual(q.count, 3)
        // A backfill clip that is finished live again moves to the live queue.
        XCTAssertFalse(q.enqueueLive(u("c")))
        XCTAssertEqual(q.liveCount, 2)
        XCTAssertEqual(q.backfillCount, 1)
        XCTAssertEqual(q.next(), .init(url: u("c"), kind: .live))
        XCTAssertTrue(q.contains(u("b")))
        // Once taken, a clip can be queued again (e.g. after a failure).
        XCTAssertEqual(q.next()?.url, u("a"))
        XCTAssertTrue(q.enqueueLive(u("a")))
    }

    func testReplacingAndClearingBackfillKeepsLive() {
        var q = TranscriptionQueue()
        q.enqueueLive(u("l"))
        q.setBackfill([u("x"), u("y")])
        q.setBackfill([u("z")])
        XCTAssertFalse(q.contains(u("x")))
        XCTAssertEqual(q.count, 2)
        q.clearBackfill()
        XCTAssertEqual(q.count, 1)
        XCTAssertEqual(q.next()?.url, u("l"))
        q.setBackfill([u("x")])
        q.enqueueLive(u("l2"))
        q.remove { $0.lastPathComponent.hasPrefix("x") }
        XCTAssertFalse(q.contains(u("x")))
        XCTAssertEqual(q.count, 1)
        q.removeAll()
        XCTAssertTrue(q.isEmpty)
    }

    func testStatusText() {
        XCTAssertEqual(TranscriptionStatusText.summary(transcribed: 412, queued: 3), "412 transcribed, 3 queued")
        XCTAssertEqual(TranscriptionStatusText.summary(transcribed: 0, queued: 0), "0 transcribed")
        XCTAssertTrue(TranscriptionStatusText.summary(transcribed: 10, queued: 0, withoutSpeech: 4, failed: 1)
            .hasSuffix("(4 with no speech), 1 failed"))
    }
}

final class TextSearchTests: XCTestCase {
    func testNormalize() {
        XCTAssertEqual(TextSearch.normalize("10-4, Copy."), "10 4 copy")
        XCTAssertEqual(TextSearch.normalize("  Café  --  28th St. "), "cafe 28th st")
        XCTAssertEqual(TextSearch.normalize("!!!"), "")
    }

    func testMatchesTranscriptIgnoringPunctuationAndCase() {
        let fields: [String?] = ["MPSCS", "Kent Fire", "41FDE", "13533", nil, "Dispatch little and you want unseen. 10 4."]
        XCTAssertTrue(TextSearch.matches("", in: fields))
        XCTAssertTrue(TextSearch.matches("   ", in: fields))
        XCTAssertTrue(TextSearch.matches("10-4", in: fields))
        XCTAssertTrue(TextSearch.matches("UNSEEN", in: fields))
        XCTAssertTrue(TextSearch.matches("want unseen", in: fields))
        XCTAssertTrue(TextSearch.matches("kent", in: fields))
        XCTAssertTrue(TextSearch.matches("1353", in: ["1353"]))
        XCTAssertFalse(TextSearch.matches("jefferson", in: fields))
        XCTAssertFalse(TextSearch.matches("10-8", in: fields))
    }

    func testExistingFieldQueriesStillMatch() {
        XCTAssertTrue(TextSearch.matches("774.531", in: ["774.531250MHz"]))
        XCTAssertTrue(TextSearch.matches("UID:300", in: ["UID:3000062"]))
        XCTAssertTrue(TextSearch.matches("Michigan's", in: ["Michigan's Public Safety Communications System (MPSCS)"]))
        // Punctuation-only queries match literally.
        XCTAssertTrue(TextSearch.matches("-", in: ["Kent - East"]))
        XCTAssertFalse(TextSearch.matches("#", in: ["Kent - East"]))
    }
}

final class DeadlineTests: XCTestCase {
    func testReturnsResultBeforeDeadline() async throws {
        let v = try await Deadline.run(seconds: 5) { 42 }
        XCTAssertEqual(v, 42)
    }

    func testPassesErrorsThrough() async {
        struct Boom: Error {}
        do {
            _ = try await Deadline.run(seconds: 5) { () async throws -> Int in throw Boom() }
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is Boom)
        }
    }

    /// Work stuck in a call that ignores cancellation must not block the caller.
    func testTimesOutWorkThatIgnoresCancellation() async {
        let started = Date()
        do {
            _ = try await Deadline.run(seconds: 0.2) { () async throws -> Int in
                Thread.sleep(forTimeInterval: 2) // blocks and ignores cancellation
                return 1
            }
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(error as? DeadlineExceeded, DeadlineExceeded(seconds: 0.2))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}

final class TranscriptSplitTests: XCTestCase {
    private func transcript(_ segs: [(Double, Double, String)]) -> ClipTranscript {
        ClipTranscript(segments: segs.map { .init(start: $0.0, end: $0.1, text: $0.2) }, engine: "t", locale: "en-US")
    }

    func testEachHitGetsOnlyItsOwnWords() {
        let t = transcript([(1.0, 4.0, "Engine 3 responding."), (6.2, 8.0, "Copy, engine 3."), (9.1, 12.0, "On scene.")])
        let hits = [TranscriptSplit.Span(start: 1.0, end: 4.5), .init(start: 6.0, end: 8.3), .init(start: 9.3, end: 12.0)]
        XCTAssertEqual(TranscriptSplit.assign(t, to: hits), ["Engine 3 responding.", "Copy, engine 3.", "On scene."])
    }

    /// Scanner status lags the audio: a segment starting just before its hit still goes to it.
    func testLaggingStatusStillMatches() {
        let t = transcript([(0.4, 3.0, "First."), (4.6, 7.0, "Second.")])
        let hits = [TranscriptSplit.Span(start: 1.0, end: 3.4), .init(start: 5.0, end: 7.5)]
        XCTAssertEqual(TranscriptSplit.assign(t, to: hits), ["First.", "Second."])
    }

    func testSegmentOutsideEveryHitGoesToNearestAndNothingRepeats() {
        let t = transcript([(0.0, 0.5, "Uh"), (2.0, 3.0, "go ahead"), (10.0, 11.0, "clear")])
        let hits = [TranscriptSplit.Span(start: 1.0, end: 3.0), .init(start: 5.0, end: 8.0)]
        XCTAssertEqual(TranscriptSplit.assign(t, to: hits), ["Uh go ahead", "clear"])
    }

    func testHitWithNoSpeechGetsNil() {
        let t = transcript([(1.0, 2.0, "Only one.")])
        XCTAssertEqual(TranscriptSplit.assign(t, to: [.init(start: 0.5, end: 2.5), .init(start: 5, end: 6)]), ["Only one.", nil])
    }

    func testNoSegmentsGivesWholeTextToEarliestHit() {
        let t = ClipTranscript(text: "Whole text", engine: "t", locale: "en-US")
        XCTAssertEqual(TranscriptSplit.assign(t, to: [.init(start: 5, end: 6), .init(start: 1, end: 2)]), [nil, "Whole text"])
    }
}
