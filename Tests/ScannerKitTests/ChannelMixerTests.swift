import XCTest
@testable import ScannerKit

/// The user's line input carries the scanner's voice with opposite polarity on L and R and
/// the hum identically on both (measured: −0.96 / +1.00 correlation).
final class ChannelMixerTests: XCTestCase {
    let rate = 48000.0

    /// `seconds` of stereo: voice (tone bursts) at `voiceAmp` with `voicePolarity` on R,
    /// plus a 375 Hz comb hum in phase on both channels.
    func stereo(seconds: Double, voiceAmp: Float, voicePolarity: Float, humAmp: Float = 0.001) -> ([Float], [Float]) {
        let n = Int(seconds * rate)
        var l = [Float](repeating: 0, count: n), r = l
        for i in 0 ..< n {
            let t = Double(i) / rate
            let voice = voiceAmp * Float(sin(2 * .pi * 700 * t) * 0.6 + sin(2 * .pi * 1300 * t) * 0.4)
            var hum: Float = 0
            for k in [1.0, 3.0, 7.0] { hum += humAmp * Float(sin(2 * .pi * 375 * k * t)) }
            l[i] = voice + hum
            r[i] = voicePolarity * voice + hum
        }
        return (l, r)
    }

    func rmsDB(_ x: ArraySlice<Float>) -> Float { AudioLevel.measure(Array(x)).rms }

    func feed(_ m: ChannelMixer, _ l: [Float], _ r: [Float], block: Int = 1024) -> [Float] {
        var out: [Float] = []
        var i = 0
        while i < l.count {
            let e = min(i + block, l.count)
            out += m.mix(left: Array(l[i ..< e]), right: Array(r[i ..< e]), sampleRate: rate)
            i = e
        }
        return out
    }

    func testOppositePolarityDetectedAndHumCancelled() {
        let m = ChannelMixer()
        var decisions: [(ChannelMix, Double)] = []
        m.onDetect = { decisions.append(($0, $1)) }
        let (ql, qr) = stereo(seconds: 3, voiceAmp: 0, voicePolarity: -1)   // hum only
        let (vl, vr) = stereo(seconds: 3, voiceAmp: 0.3, voicePolarity: -1)  // a call
        _ = feed(m, ql, qr)
        XCTAssertNil(m.detected, "quiet in-phase hum must not decide")
        let call = feed(m, vl, vr)
        XCTAssertEqual(m.detected, .difference)
        XCTAssertEqual(decisions.count, 1)
        XCTAssertLessThan(decisions[0].1, -0.9)
        // After the decision the voice is at its per-channel level…
        let tail = call[call.count / 2 ..< call.count]
        XCTAssertEqual(rmsDB(tail), rmsDB(vl[vl.count / 2 ..< vl.count]), accuracy: 0.5)
        // …and the in-phase hum is gone.
        let quiet = feed(m, ql, qr)
        XCTAssertLessThan(rmsDB(quiet[...]), -120 + 1)
    }

    func testInPhaseInputStaysSum() {
        let m = ChannelMixer()
        _ = feed(m, stereo(seconds: 3, voiceAmp: 0.3, voicePolarity: 1).0, stereo(seconds: 3, voiceAmp: 0.3, voicePolarity: 1).1)
        XCTAssertEqual(m.detected, .sum)
        XCTAssertEqual(m.effective, .sum)
    }

    func testInitialGuessIsUsedUntilDecided() {
        let m = ChannelMixer(initialGuess: .difference)
        XCTAssertEqual(m.effective, .difference)
        let (l, r) = stereo(seconds: 0.5, voiceAmp: 0.3, voicePolarity: -1)
        let out = feed(m, l, r)
        XCTAssertEqual(rmsDB(out[...]), rmsDB(l[...]), accuracy: 0.5, "no quiet first second with a remembered decision")
        XCTAssertEqual(ChannelMixer(initialGuess: .left).effective, .sum, "only sum/difference are remembered guesses")
    }

    func testManualModes() {
        let l: [Float] = [0.5, -0.5], r: [Float] = [0.1, 0.3]
        func run(_ mode: ChannelMix) -> [Float] { ChannelMixer(mode: mode).mix(left: l, right: r, sampleRate: rate) }
        func close(_ a: [Float], _ b: [Float]) { XCTAssertEqual(a.count, b.count); for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-6) } }
        close(run(.sum), [0.3, -0.1])
        close(run(.difference), [0.2, -0.4])
        XCTAssertEqual(run(.left), l)
        XCTAssertEqual(run(.right), r)
    }

    func testInterleavedAndPlanarAgree() {
        let (l, r) = stereo(seconds: 0.1, voiceAmp: 0.3, voicePolarity: -1)
        var inter = [Float](); for i in l.indices { inter += [l[i], r[i]] }
        let a = inter.withUnsafeBufferPointer { ChannelMixer(mode: .difference).mix(interleaved: $0, channels: 2, sampleRate: rate) }
        var lp = l, rp = r
        let b = lp.withUnsafeMutableBufferPointer { lb in
            rp.withUnsafeMutableBufferPointer { rb in
                let ptrs = [lb.baseAddress!, rb.baseAddress!]
                return ptrs.withUnsafeBufferPointer { ChannelMixer(mode: .difference).mix(planar: $0.baseAddress!, channels: 2, frames: l.count, sampleRate: rate) }
            }
        }
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, l.count)
    }

    func testMonoPassesThrough() {
        var x: [Float] = [0.1, 0.2, 0.3]
        let out = x.withUnsafeMutableBufferPointer { xb in
            [xb.baseAddress!].withUnsafeBufferPointer { ChannelMixer().mix(planar: $0.baseAddress!, channels: 1, frames: 3, sampleRate: rate) }
        }
        XCTAssertEqual(out, x)
    }
}
