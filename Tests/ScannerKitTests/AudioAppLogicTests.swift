import Foundation
@testable import ScannerKit
import XCTest

final class AudioInputChoiceTests: XCTestCase {
    private let builtIn = AudioInputChoice.Candidate(uid: "BuiltInMic", name: "MacBook Pro Microphone")
    private let line = AudioInputChoice.Candidate(uid: "USB-1", name: "CUBILUX HLMS-C4 Line IN")
    private let other = AudioInputChoice.Candidate(uid: "USB-2", name: "Studio Interface")

    func testPrefersLineInputByName() {
        XCTAssertEqual(AudioInputChoice.choose([builtIn, line], savedUID: nil, systemDefaultUID: "BuiltInMic"), "USB-1")
    }

    func testNameMatchIsCaseInsensitive() {
        let lower = AudioInputChoice.Candidate(uid: "x", name: "usb line-in")
        XCTAssertEqual(AudioInputChoice.choose([builtIn, lower], savedUID: nil, systemDefaultUID: nil), "x")
    }

    func testSavedChoiceWinsWhenConnected() {
        XCTAssertEqual(AudioInputChoice.choose([builtIn, line, other], savedUID: "USB-2", systemDefaultUID: nil), "USB-2")
    }

    /// An unplugged saved device means "wait for it", never "use something else".
    func testMissingSavedChoiceWaits() {
        XCTAssertNil(AudioInputChoice.choose([builtIn, line], savedUID: "gone", systemDefaultUID: "BuiltInMic"))
    }

    /// Automatic never picks the Mac's microphone (or any non-Line device) on its own.
    func testAutomaticNeverFallsBackToMicrophone() {
        XCTAssertNil(AudioInputChoice.choose([builtIn, other], savedUID: nil, systemDefaultUID: "BuiltInMic"))
        XCTAssertNil(AudioInputChoice.choose([builtIn], savedUID: "", systemDefaultUID: "BuiltInMic"))
        XCTAssertNil(AudioInputChoice.choose([], savedUID: "USB-1", systemDefaultUID: "USB-1"))
        XCTAssertEqual(AudioInputChoice.choose([builtIn, other], savedUID: "BuiltInMic"), "BuiltInMic", "explicit choice is honoured")
    }
}

final class ClipHitMatcherTests: XCTestCase {
    private struct Hit {
        var system: String
        var tgid: String
        var start: Date
        var end: Date
        var clip: URL?
    }

    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func clip(system: String = "Metro", tgid: String = "2101", callStart: TimeInterval, start: TimeInterval? = nil,
                      duration: TimeInterval, continuation: Bool = false) -> CallClipRecorder.FinishedClip {
        CallClipRecorder.FinishedClip(
            url: URL(fileURLWithPath: "/clips/\(callStart).wav"),
            info: .init(system: system, site: "North", tgid: tgid),
            start: t0.addingTimeInterval(start ?? callStart - 0.5), duration: duration,
            callStart: t0.addingTimeInterval(callStart), isContinuation: continuation)
    }

    private func hit(_ start: TimeInterval, _ end: TimeInterval, tgid: String = "TGID:2101", system: String = "Metro",
                     clip: URL? = nil) -> Hit {
        Hit(system: system, tgid: tgid, start: t0.addingTimeInterval(start), end: t0.addingTimeInterval(end), clip: clip)
    }

    private func match(_ c: CallClipRecorder.FinishedClip, _ hits: [Hit]) -> [Int] {
        ClipHitMatcher.indices(for: c, in: hits, system: \.system, tgid: \.tgid, start: \.start, end: \.end,
                               hasClip: { $0.clip != nil })
    }

    func testMatchesOverlappingHitWithNormalisedTGID() {
        // Clip: pre-roll from 9.5, call 10…14, post-roll to 14.7.
        let c = clip(callStart: 10, duration: 5.2)
        XCTAssertEqual(match(c, [hit(10, 14)]), [0])
        XCTAssertEqual(match(c, [hit(10, 14, tgid: "2101")]), [0])
    }

    func testRejectsOtherTalkgroupOrSystem() {
        let c = clip(callStart: 10, duration: 5.2)
        XCTAssertEqual(match(c, [hit(10, 14, tgid: "TGID:2102"), hit(10, 14, system: "County"), hit(10, 14, tgid: "TGID:---")]), [])
    }

    func testPreviousCallInsidePreRollDoesNotMatch() {
        // An earlier call on the same talkgroup ended 1 s before this call started.
        let c = clip(callStart: 10, duration: 5.2)
        XCTAssertEqual(match(c, [hit(8, 9), hit(10, 14)]), [1])
    }

    func testToleratesClampedEventTimes() {
        // The recorder clamped the call start to the audio it had (a little after the hit).
        let c = clip(callStart: 10.1, start: 9.6, duration: 1.8)
        XCTAssertEqual(match(c, [hit(10, 10)]), [0])
    }

    func testOneClipCoversHitsWithinPostRoll() {
        // Two hits on one talkgroup (frequency change) recorded as one clip.
        let c = clip(callStart: 10, duration: 9)
        XCTAssertEqual(match(c, [hit(15, 18), hit(10, 14.8)]), [0, 1])
    }

    func testContinuationMapsToSameHitButKeepsFirstClip() {
        let first = clip(callStart: 10, duration: 300)
        var hits = [hit(10, 400)]
        XCTAssertEqual(match(first, hits), [0])
        hits[0].clip = first.url
        let cont = clip(callStart: 309.5, start: 309.5, duration: 91, continuation: true)
        XCTAssertTrue(ClipHitMatcher.matches(cont, system: "Metro", tgid: "TGID:2101", start: hits[0].start, end: hits[0].end))
        XCTAssertEqual(match(cont, hits), [], "the hit keeps its first clip")
    }
}

final class MonitorBufferTests: XCTestCase {
    private func read(_ b: MonitorBuffer, _ n: Int) -> (real: Int, samples: [Float]) {
        var out = [Float](repeating: -9, count: n)
        let real = out.withUnsafeMutableBufferPointer { b.read(into: $0.baseAddress!, frames: n) }
        return (real, out)
    }

    func testPrimesBeforePlaying() {
        let b = MonitorBuffer(capacity: 100, startLevel: 10, maxLevel: 40)
        b.write([1, 2, 3, 4])
        let r = read(b, 4)
        XCTAssertEqual(r.real, 0)
        XCTAssertEqual(r.samples, [0, 0, 0, 0])
        b.write([5, 6, 7, 8, 9, 10, 11, 12])
        // Start level is 1.5× the largest block (8) = 12.
        XCTAssertEqual(b.startLevel, 12)
        let r2 = read(b, 5)
        XCTAssertEqual(r2.real, 5)
        XCTAssertEqual(r2.samples, [1, 2, 3, 4, 5])
    }

    func testUnderrunPadsWithSilenceAndReprimes() {
        let b = MonitorBuffer(capacity: 100, startLevel: 4, maxLevel: 40)
        b.write([1, 2])
        b.write([3, 4])
        let r = read(b, 6)
        XCTAssertEqual(r.real, 4)
        XCTAssertEqual(r.samples, [1, 2, 3, 4, 0, 0])
        XCTAssertEqual(b.underruns, 1)
        b.write([5, 6])
        XCTAssertEqual(read(b, 2).real, 0, "re-priming after an underrun")
        b.write([7, 8])
        XCTAssertEqual(read(b, 4).samples, [5, 6, 7, 8])
    }

    func testDropsOldestToBoundLatency() {
        let b = MonitorBuffer(capacity: 100, startLevel: 4, maxLevel: 10)
        for i in 0 ..< 6 { b.write([Float(2 * i), Float(2 * i + 1)]) } // 12 samples > max 10
        XCTAssertEqual(b.bufferedCount, 4, "dropped back to the start level")
        XCTAssertEqual(b.droppedSamples, 8)
        XCTAssertEqual(read(b, 4).samples, [8, 9, 10, 11], "newest samples kept, in order")
    }

    func testWrapsAroundTheRing() {
        let b = MonitorBuffer(capacity: 8, startLevel: 1, maxLevel: 8)
        var expected: [Float] = [-1, -2, -3]
        var got: [Float] = []
        var next: Float = 0
        b.write(expected) // primes (start level 1.5 × 3 = 4 with the next block)
        for _ in 0 ..< 20 {
            let block = (0 ..< 3).map { _ -> Float in next += 1; return next }
            expected += block
            b.write(block)
            got += read(b, 3).samples
        }
        XCTAssertEqual(got, Array(expected.prefix(got.count)))
        XCTAssertEqual(b.underruns, 0)
    }

    func testOversizedBlockKeepsNewestCapacity() {
        let b = MonitorBuffer(capacity: 4, startLevel: 1, maxLevel: 4)
        b.write([1, 2, 3, 4, 5, 6])
        XCTAssertEqual(read(b, 4).samples, [3, 4, 5, 6])
    }
}
