import Foundation
@testable import ScannerKit
import XCTest

/// Feeds a synthetic 48 kHz stereo capture through the same chain the app's `CapturePipeline`
/// uses (interleaved downmix → `AudioResampler` to 16 kHz → `CallClipRecorder` + `LiveAudioHub`),
/// with the scanner's call events lagging the audio, and checks the WAV content and timing.
final class AudioPipelineEndToEndTests: XCTestCase {
    static let inRate = 48000.0
    static let t0 = Date(timeIntervalSince1970: 1_780_000_000)
    static let utc = TimeZone(identifier: "UTC")!

    /// A transmission in the synthetic audio: a tone between `from` and `to` (seconds).
    struct Burst {
        var from: Double
        var to: Double
        var hz: Double
        var amplitude: Float = 0.5
    }

    /// One event the "main actor" sends to the recorder, at wall-clock `at` (seconds).
    enum Event {
        case start(tgid: String, at: Double)
        case end(at: Double)
        var at: Double {
            switch self {
            case let .start(_, at), let .end(at): return at
            }
        }
    }

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var clips: [CallClipRecorder.FinishedClip] = []
    }

    /// Runs the chain. Each 1024-frame tap block reaches the pipeline `tapLatency` after its
    /// last frame was captured (like AVAudioEngine's tap), and events are delivered at their
    /// time, interleaved in delivery order.
    private func run(seconds: Double, bursts: [Burst], events: [Event], tapLatency: Double,
                     root: URL, hub: LiveAudioHub? = nil) -> [CallClipRecorder.FinishedClip] {
        let recorder = CallClipRecorder(clipsRoot: root, sampleRate: AudioResampler.liveRate, timeZone: Self.utc)
        let box = Box()
        recorder.onClipFinished = { c in box.lock.withLock { box.clips.append(c) } }
        let resampler = AudioResampler(inputRate: Self.inRate)
        let block = 1024
        let total = Int(seconds * Self.inRate)
        var pending = events.sorted { $0.at < $1.at }
        var frame = 0
        var noise = SystemRandomNumberGenerator()
        while frame < total {
            let n = min(block, total - frame)
            let delivered = Double(frame + n) / Self.inRate + tapLatency
            while let e = pending.first, e.at <= delivered {
                pending.removeFirst()
                switch e {
                case let .start(tgid, at):
                    recorder.callStarted(.init(system: "Metro", site: "North", tgid: tgid), at: Self.t0 + at)
                case let .end(at):
                    recorder.callEnded(at: Self.t0 + at)
                }
            }
            // Interleaved stereo: both channels carry the signal (as on the scanner's output)
            // plus independent −60 dBFS noise.
            var interleaved = [Float](repeating: 0, count: n * 2)
            for i in 0 ..< n {
                let t = Double(frame + i) / Self.inRate
                var s: Float = 0
                for b in bursts where t >= b.from && t < b.to { s += b.amplitude * Float(sin(2 * .pi * b.hz * t)) }
                interleaved[2 * i] = s + Float.random(in: -0.001 ... 0.001, using: &noise)
                interleaved[2 * i + 1] = s + Float.random(in: -0.001 ... 0.001, using: &noise)
            }
            let mono = interleaved.withUnsafeBufferPointer { AudioDownmix.mono(interleaved: $0, channels: 2) }
            let live = resampler.process(mono)
            recorder.append(samples: live, at: Self.t0 + Double(frame) / Self.inRate)
            hub?.publish(live)
            frame += n
        }
        for e in pending {
            if case let .end(at) = e { recorder.callEnded(at: Self.t0 + at) }
        }
        recorder.stop()
        recorder.waitUntilIdle()
        return box.lock.withLock { box.clips }.sorted { $0.start < $1.start }
    }

    private func samples(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        XCTAssertNotNil(WAVInfo.read(url))
        return AudioPCM.int16(pcm16LE: data.subdata(in: 44 ..< data.count)).map(AudioPCM.float)
    }

    /// Absolute times (seconds since t0) where the clip's audio is loud (tone), as a range.
    private func loudSpan(_ s: [Float], clip: CallClipRecorder.FinishedClip) -> ClosedRange<Double>? {
        guard let first = s.firstIndex(where: { abs($0) > 0.1 }), let last = s.lastIndex(where: { abs($0) > 0.1 }) else { return nil }
        let base = clip.start.timeIntervalSince(Self.t0)
        return (base + Double(first) / 16000) ... (base + Double(last) / 16000)
    }

    private func tmpRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testLaggingEventsStillCaptureTheWholeCall() async throws {
        for tapLatency in [0.0, 0.1] {
            let root = tmpRoot()
            let hub = LiveAudioHub()
            let sub = hub.subscribe()
            // Call audio 2.0–4.0 s; the scanner reports it 0.3 s late at both ends.
            let clips = run(seconds: 7, bursts: [Burst(from: 2, to: 4, hz: 1000)],
                            events: [.start(tgid: "2101", at: 2.3), .end(at: 4.3)], tapLatency: tapLatency, root: root, hub: hub)
            XCTAssertEqual(clips.count, 1, "tap latency \(tapLatency)")
            let clip = try XCTUnwrap(clips.first)
            let info = try XCTUnwrap(WAVInfo.read(clip.url))
            XCTAssertEqual(info.sampleRate, 16000)
            XCTAssertEqual(info.channels, 1)
            XCTAssertEqual(info.duration, clip.duration, accuracy: 1e-6)
            let s = try samples(clip.url)
            let span = try XCTUnwrap(loudSpan(s, clip: clip))
            // The clip's dates line up with the audio within a few ms (resampler delay ≈ 1 ms).
            XCTAssertEqual(span.lowerBound, 2.0, accuracy: 0.005, "tone onset in clip time, latency \(tapLatency)")
            XCTAssertEqual(span.upperBound, 4.0, accuracy: 0.005, "tone end in clip time, latency \(tapLatency)")
            // Some lead-in before the first syllable and the tail after it.
            let clipStart = clip.start.timeIntervalSince(Self.t0)
            let clipEnd = clipStart + clip.duration
            XCTAssertGreaterThanOrEqual(2.0 - clipStart, 0.15, "lead-in, latency \(tapLatency)")
            XCTAssertGreaterThanOrEqual(clipEnd - 4.0, 0.5, "tail, latency \(tapLatency)")
            XCTAssertLessThanOrEqual(clip.duration, 4.1) // ≤ 1 s pre-roll + 2 s call + post-roll
            // Tone level and pitch survive downmix + resample + PCM16.
            let i0 = Int((2.05 - clipStart) * 16000), i1 = Int((3.95 - clipStart) * 16000)
            let tone = Array(s[i0 ..< i1])
            XCTAssertEqual(AudioLevel.measure(tone).rms, AudioLevel.dBFS(Float(0.5 / 2.0.squareRoot())), accuracy: 0.3)
            var crossings = 0
            for i in 1 ..< tone.count where (tone[i - 1] < 0) != (tone[i] < 0) { crossings += 1 }
            XCTAssertEqual(Double(crossings) / (Double(tone.count) / 16000) / 2, 1000, accuracy: 5)
            // Matches the hit as the app would see it.
            XCTAssertTrue(ClipHitMatcher.matches(clip, system: "Metro", tgid: "TGID:2101",
                                                 start: Self.t0 + 2.3, end: Self.t0 + 4.3))
            // File name carries the first sample's local (here UTC) time.
            XCTAssertEqual(DiscoveryLog.clipTime(clip.url, timeZone: Self.utc).map { $0.timeIntervalSince(Self.t0) },
                           floor(clipStart))
            // The live hub saw all the audio, in 100 ms chunks.
            sub.cancel()
            var bytes = 0
            for await chunk in sub.chunks { bytes += chunk.count; XCTAssertEqual(chunk.count, 3200) }
            // Nobody read during the run: the newest 20 chunks (2 s) are kept, older ones dropped.
            XCTAssertEqual(bytes, 20 * 3200)
            XCTAssertEqual(sub.droppedChunks + bytes / 3200, 7 * 10, accuracy: 1)
        }
    }

    func testBackToBackTalkgroupsSplitWithoutLosingOnsets() throws {
        let root = tmpRoot()
        // A talks 1.0–3.0, B answers 3.2–5.0. The scanner switches from A to B at 3.5
        // (A's last status at 3.3), and B ends at 5.3.
        let clips = run(seconds: 8, bursts: [Burst(from: 1, to: 3, hz: 700), Burst(from: 3.2, to: 5, hz: 1300)],
                        events: [.start(tgid: "100", at: 1.3), .end(at: 3.3), .start(tgid: "200", at: 3.5), .end(at: 5.3)],
                        tapLatency: 0.05, root: root)
        XCTAssertEqual(clips.map(\.info.tgid), ["100", "200"])
        guard clips.count == 2 else { return }
        let a = try samples(clips[0].url), b = try samples(clips[1].url)
        let spanA = try XCTUnwrap(loudSpan(a, clip: clips[0]))
        XCTAssertEqual(spanA.lowerBound, 1.0, accuracy: 0.005)
        let aStart = clips[0].start.timeIntervalSince(Self.t0)
        XCTAssertGreaterThanOrEqual(aStart + clips[0].duration, 3.0, "A's last word kept")
        // B's pre-roll reaches back past its first word (into A's tail, which is fine).
        let bStart = clips[1].start.timeIntervalSince(Self.t0)
        XCTAssertLessThanOrEqual(bStart, 3.2 - 0.15, "B's first word kept")
        let firstB = Int((3.21 - bStart) * 16000)
        XCTAssertGreaterThan(AudioLevel.measure(Array(b[firstB ..< firstB + 160])).rms, -12, "B's onset is in the clip")
        let spanB = try XCTUnwrap(loudSpan(b, clip: clips[1]))
        XCTAssertEqual(spanB.upperBound, 5.0, accuracy: 0.005)
        XCTAssertTrue(ClipHitMatcher.matches(clips[1], system: "Metro", tgid: "200", start: Self.t0 + 3.5, end: Self.t0 + 5.3))
        XCTAssertFalse(ClipHitMatcher.matches(clips[1], system: "Metro", tgid: "100", start: Self.t0 + 1.3, end: Self.t0 + 3.3))
        XCTAssertTrue(ClipHitMatcher.matches(clips[0], system: "Metro", tgid: "100", start: Self.t0 + 1.3, end: Self.t0 + 3.3))
    }
}
