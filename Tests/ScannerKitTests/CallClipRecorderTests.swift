import Foundation
@testable import ScannerKit
import XCTest

final class CallClipRecorderTests: XCTestCase {
    /// Drives a recorder with synthetic audio on a simulated clock.
    final class Harness: @unchecked Sendable {
        let root: URL
        let recorder: CallClipRecorder
        let rate: Double
        let block: Int
        private var ticks = 0
        var now: Date { Self.t0 + Double(ticks) / 10 }
        private let lock = NSLock()
        private var _clips: [CallClipRecorder.FinishedClip] = []
        var clips: [CallClipRecorder.FinishedClip] { recorder.waitUntilIdle(); return lock.withLock { _clips } }

        static let t0 = Date(timeIntervalSince1970: 1_780_000_000) // 2026-05-28 20:26:40 UTC

        init(rate: Double = 16000, config: CallClipRecorder.Configuration = .init(preRoll: 0.5)) {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)")
            self.rate = rate
            block = Int(rate / 10)
            recorder = CallClipRecorder(clipsRoot: root, sampleRate: rate, configuration: config,
                                        timeZone: TimeZone(identifier: "UTC")!)
            recorder.onClipFinished = { [weak self] c in self?.lock.withLock { self?._clips.append(c) } }
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// Feeds `seconds` of a constant signal in 100 ms blocks, advancing the clock.
        func feed(_ seconds: Double, value: Float = 0.1) {
            for _ in 0 ..< Int((seconds * 10).rounded()) {
                recorder.append(samples: [Float](repeating: value, count: block), at: now)
                ticks += 1
            }
        }

        func start(_ tgid: String = "2101", system: String = "Metro/North", site: String = "Site: 1", at: Date? = nil) {
            recorder.callStarted(.init(system: system, site: site, tgid: tgid, channel: "Fire Disp"), at: at ?? now)
        }

        func end(at: Date? = nil) { recorder.callEnded(at: at ?? now) }

        func wavFiles() -> [URL] {
            recorder.waitUntilIdle()
            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "wav" }
        }
    }

    private func assertDate(_ d: Date?, _ expected: Date, file: StaticString = #filePath, line: UInt = #line) {
        guard let d else { return XCTFail("nil date", file: file, line: line) }
        XCTAssertEqual(d.timeIntervalSince(expected), 0, accuracy: 1e-4, file: file, line: line)
    }

    private func samples(_ url: URL) throws -> [Int16] {
        AudioPCM.int16(pcm16LE: try Data(contentsOf: url).subdata(in: 44 ..< (try Data(contentsOf: url)).count))
    }

    func testPreRollPostRollAndPath() throws {
        let h = Harness()
        h.feed(2, value: 0.1)
        h.start()
        h.feed(1, value: 0.5)
        h.end()
        h.feed(2, value: 0.2)
        let clips = h.clips
        XCTAssertEqual(clips.count, 1)
        let c = try XCTUnwrap(clips.first)
        XCTAssertEqual(c.duration, 0.5 + 1.0 + 0.7, accuracy: 1e-9)
        assertDate(c.start, Harness.t0 + 1.5)
        assertDate(c.callStart, Harness.t0 + 2)
        XCTAssertEqual(c.info.tgid, "2101")
        XCTAssertFalse(c.isContinuation)
        // 2026-05-28 20:26:41.5 UTC
        XCTAssertEqual(c.url.path, h.root.appendingPathComponent("Metro-North/Site- 1/2101/LIVE_41-26-20_28-05-2026.wav").path)
        XCTAssertEqual(DiscoveryLog.clipTime(c.url, timeZone: TimeZone(identifier: "UTC")!), Harness.t0 + 1)
        let info = try XCTUnwrap(WAVInfo.read(c.url))
        XCTAssertEqual(info.sampleRate, 16000)
        XCTAssertEqual(info.channels, 1)
        XCTAssertEqual(info.duration, 2.2, accuracy: 1e-9)
        let s = try samples(c.url)
        XCTAssertEqual(s.count, 35200)
        XCTAssertEqual(Set(s[0 ..< 8000]), [AudioPCM.int16(0.1)], "pre-roll")
        XCTAssertEqual(Set(s[8000 ..< 24000]), [AudioPCM.int16(0.5)], "call")
        XCTAssertEqual(Set(s[24000...]), [AudioPCM.int16(0.2)], "post-roll")
        XCTAssertFalse(h.recorder.isRecording)
    }

    func testSameTalkgroupWithinPostRollContinuesClip() {
        let h = Harness()
        h.feed(1)
        h.start()
        h.feed(1)
        h.end()
        h.feed(0.3)
        h.start()
        h.feed(1)
        h.end()
        h.feed(2)
        let clips = h.clips
        XCTAssertEqual(clips.count, 1)
        XCTAssertEqual(clips.first?.duration ?? 0, 0.5 + 1 + 0.3 + 1 + 0.7, accuracy: 1e-9)
        XCTAssertEqual(h.wavFiles().count, 1)
    }

    func testSameTalkgroupAfterPostRollStartsNewClip() {
        let h = Harness()
        h.feed(1)
        h.start()
        h.feed(1)
        h.end()
        h.feed(1)
        h.start()
        h.feed(1)
        h.end()
        h.feed(2)
        XCTAssertEqual(h.clips.map(\.duration), [2.2, 2.2])
    }

    func testDifferentTalkgroupSplits() throws {
        let h = Harness()
        h.feed(1)
        h.start("100")
        h.feed(1, value: 0.3)
        h.start("200")
        h.feed(1, value: 0.6)
        h.end()
        h.feed(2)
        let clips = h.clips
        XCTAssertEqual(clips.map(\.info.tgid), ["100", "200"])
        XCTAssertEqual(clips[0].duration, 1.5, accuracy: 1e-9, "closed when the other call started")
        XCTAssertEqual(clips[1].duration, 2.2, accuracy: 1e-9)
        XCTAssertEqual(clips[1].url.deletingLastPathComponent().lastPathComponent, "200")
        // The new clip's pre-roll is the end of the previous call.
        let s = try samples(clips[1].url)
        XCTAssertEqual(Set(s[0 ..< 8000]), [AudioPCM.int16(0.3)])
        XCTAssertEqual(s[8000], AudioPCM.int16(0.6))
    }

    func testDifferentTalkgroupDuringPostRollCutsPostRoll() {
        let h = Harness()
        h.feed(1)
        h.start("100")
        h.feed(1)
        h.end()
        h.feed(0.3)
        h.start("200")
        h.feed(1)
        h.end()
        h.feed(2)
        let clips = h.clips
        XCTAssertEqual(clips.map(\.info.tgid), ["100", "200"])
        XCTAssertEqual(clips[0].duration, 1.8, accuracy: 1e-9)
        XCTAssertEqual(clips[1].duration, 2.2, accuracy: 1e-9)
    }

    func testMaxLengthRollsOver() {
        let h = Harness(config: .init(preRoll: 0.5, maxDuration: 2))
        h.feed(2)
        h.start()
        h.feed(4.5)
        h.end()
        h.feed(2)
        let clips = h.clips
        // 1.5–3.5, 3.5–5.5, 5.5–7.2 (call ended at 6.5, plus post-roll).
        XCTAssertEqual(clips.map(\.duration), [2, 2, 1.7])
        XCTAssertEqual(clips.map(\.isContinuation), [false, true, true])
        XCTAssertEqual(clips.count, 3)
        for (c, t) in zip(clips, [1.5, 3.5, 5.5]) { assertDate(c.start, Harness.t0 + t) }
        XCTAssertEqual(Set(clips.map(\.url)).count, 3)
        XCTAssertEqual(h.wavFiles().count, 3)
    }

    func testShortCallsAreDiscarded() {
        let h = Harness()
        h.feed(1)
        h.start()
        h.feed(0.7)
        h.end()
        h.feed(2)
        XCTAssertEqual(h.clips.count, 0)
        XCTAssertEqual(h.wavFiles().count, 0, "the file is deleted")
        h.start()
        h.feed(0.8)
        h.end()
        h.feed(2)
        XCTAssertEqual(h.clips.count, 1, "0.8 s is long enough")
    }

    func testNameCollisionAddsSuffix() throws {
        let h = Harness()
        let dir = h.root.appendingPathComponent("Metro-North/Site- 1/2101")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let taken = dir.appendingPathComponent("LIVE_41-26-20_28-05-2026.wav")
        FileManager.default.createFile(atPath: taken.path, contents: Data([1]))
        h.feed(2)
        h.start()
        h.feed(1)
        h.end()
        h.feed(1)
        let url = try XCTUnwrap(h.clips.first?.url)
        XCTAssertEqual(url.lastPathComponent, "LIVE_41-26-20_28-05-2026_2.wav")
        XCTAssertEqual(try Data(contentsOf: taken), Data([1]), "existing file untouched")
        XCTAssertEqual(DiscoveryLog.clipTime(url, timeZone: TimeZone(identifier: "UTC")!), Harness.t0 + 1)
    }

    func testLateEventTimestampsReachBackIntoHistory() {
        let h = Harness()
        h.feed(3)
        // Status arrives 0.3 s after the audio started / ended.
        h.start(at: h.now - 0.3)
        h.feed(1)
        h.end(at: h.now - 0.3)
        h.feed(2)
        let c = h.clips.first
        assertDate(c?.start, Harness.t0 + 2.2)
        assertDate(c?.callStart, Harness.t0 + 2.7)
        // Already written past the call end when callEnded arrived: 0.5 + 1.0 + 0.7.
        XCTAssertEqual(c?.duration ?? 0, 2.2, accuracy: 1e-9)
    }

    func testEventBeforeAudioAndPreRollLimitedToHistory() {
        let h = Harness()
        h.start()
        h.feed(1)
        h.end()
        h.feed(1)
        let c = h.clips.first
        assertDate(c?.start, Harness.t0)
        XCTAssertEqual(c?.duration ?? 0, 1.7, accuracy: 1e-9)
    }

    func testResamples48kInput() throws {
        let h = Harness(rate: 48000)
        h.feed(1)
        h.start()
        h.feed(1, value: 0.5)
        h.end()
        h.feed(1)
        let c = try XCTUnwrap(h.clips.first)
        let info = try XCTUnwrap(WAVInfo.read(c.url))
        XCTAssertEqual(info.sampleRate, 16000)
        XCTAssertEqual(info.duration, 2.2, accuracy: 1e-9)
        let s = try samples(c.url)
        XCTAssertEqual(Int(s[16000]), Int(AudioPCM.int16(0.5)), accuracy: 2)
    }

    func testIgnoresStrayEndsAndStopClosesClip() {
        let h = Harness()
        final class Box: @unchecked Sendable { let lock = NSLock(); var values: [Bool] = [] }
        let box = Box()
        h.recorder.onRecordingChanged = { v in box.lock.withLock { box.values.append(v) } }
        h.end()
        h.feed(1)
        h.start()
        h.feed(1)
        h.recorder.waitUntilIdle()
        XCTAssertTrue(h.recorder.isRecording)
        h.recorder.stop()
        XCTAssertEqual(h.clips.map(\.duration), [1.5])
        XCTAssertFalse(h.recorder.isRecording)
        XCTAssertEqual(box.lock.withLock { box.values }, [true, false])
        h.end()
        h.feed(1)
        XCTAssertEqual(h.clips.count, 1)
    }

    func testWriteErrorClosesClipInsteadOfFailingEveryBlock() throws {
        let h = Harness()
        final class Box: @unchecked Sendable { let lock = NSLock(); var errors = 0 }
        let box = Box()
        h.recorder.onError = { _ in box.lock.withLock { box.errors += 1 } }
        // Simulate a full disk: files can't grow past 64 KB (≈ 2 s of 16 kHz PCM16).
        var old = rlimit()
        getrlimit(RLIMIT_FSIZE, &old)
        let oldHandler = signal(SIGXFSZ, SIG_IGN)
        var small = old
        small.rlim_cur = 64 * 1024
        guard setrlimit(RLIMIT_FSIZE, &small) == 0 else { throw XCTSkip("can't set RLIMIT_FSIZE") }
        h.feed(1)
        h.start()
        h.feed(6) // ≈ 60 blocks after the file is full
        h.end()
        h.feed(1)
        h.recorder.waitUntilIdle()
        setrlimit(RLIMIT_FSIZE, &old)
        signal(SIGXFSZ, oldHandler)
        let errors = box.lock.withLock { box.errors }
        XCTAssertGreaterThan(errors, 0)
        XCTAssertLessThanOrEqual(errors, 3, "an error for every block")
        XCTAssertFalse(h.recorder.isRecording)
        // What was written before the disk filled up is kept as a clip.
        XCTAssertEqual(h.clips.count, 1)
        // And recording works again once there's room.
        h.start("2102")
        h.feed(2)
        h.end()
        h.feed(1)
        XCTAssertEqual(h.clips.map(\.info.tgid), ["2101", "2102"])
    }

    func testConcurrentAppendAndEvents() {
        let h = Harness(rate: 48000, config: .init(minDuration: 0))
        let audio = DispatchQueue(label: "audio")
        let done = expectation(description: "audio")
        let start = Date()
        audio.async {
            for i in 0 ..< 300 { // 3 s of 10 ms blocks
                h.recorder.append(samples: Signal.sine(freq: 440, rate: 48000, seconds: 0.01, amplitude: 0.3),
                                  at: start + Double(i) * 0.01)
            }
            done.fulfill()
        }
        DispatchQueue.concurrentPerform(iterations: 50) { i in
            if i % 2 == 0 {
                h.recorder.callStarted(.init(system: "S", site: "X", tgid: "\(i % 3)"), at: Date())
            } else {
                h.recorder.callEnded(at: Date())
            }
            _ = h.recorder.isRecording
        }
        wait(for: [done], timeout: 10)
        h.recorder.stop()
        for c in h.clips {
            XCTAssertEqual(WAVInfo.read(c.url)?.sampleRate, 16000)
        }
        XCTAssertEqual(h.wavFiles().count, h.clips.count)
    }
}

final class ClipPathsTests: XCTestCase {
    func testSafeName() {
        XCTAssertEqual(ClipPaths.safeName("A/B:C"), "A-B-C")
        XCTAssertEqual(ClipPaths.safeName(""), "_")
        XCTAssertEqual(ClipPaths.safeName("Plain Name"), "Plain Name")
    }

    func testLiveClipURLAndCollisions() {
        let root = URL(fileURLWithPath: "/clips")
        let utc = TimeZone(identifier: "UTC")!
        let t = Date(timeIntervalSince1970: 1_778_565_488) // 2026-05-12 05:58:08 UTC
        XCTAssertEqual(ClipPaths.liveClipFileName(start: t, timeZone: utc), "LIVE_08-58-05_12-05-2026.wav")
        var taken: Set<String> = ["/clips/Sys/_/42/LIVE_08-58-05_12-05-2026.wav",
                                  "/clips/Sys/_/42/LIVE_08-58-05_12-05-2026_2.wav"]
        let url = ClipPaths.liveClipURL(clipsRoot: root, system: "Sys", site: "", tgid: "42", start: t, timeZone: utc,
                                        fileExists: { taken.contains($0.path) })
        XCTAssertEqual(url.path, "/clips/Sys/_/42/LIVE_08-58-05_12-05-2026_3.wav")
        taken.removeAll()
        XCTAssertEqual(DiscoveryLog.clipTime(url, timeZone: utc), t)
        XCTAssertEqual(DiscoveryLog.clipRunName(url), "")
        XCTAssertEqual(ClipPaths.directory(clipsRoot: root, system: "a/b", site: nil).path, "/clips/a-b")
    }

    /// Call starts are seen up to ~0.8 s late (status push interval + scanner delay), so the
    /// default pre-roll keeps a full second.
    func testDefaultPreRollIsOneSecond() {
        XCTAssertEqual(CallClipRecorder.Configuration().preRoll, 1.0)
    }
}
