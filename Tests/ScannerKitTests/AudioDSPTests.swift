import Foundation
@testable import ScannerKit
import XCTest

enum Signal {
    static func sine(freq: Double, rate: Double, seconds: Double, amplitude: Float = 1) -> [Float] {
        let n = Int(rate * seconds)
        return (0 ..< n).map { amplitude * Float(sin(2 * Double.pi * freq * Double($0) / rate)) }
    }

    /// Amplitude of the `freq` component of `x` (single-bin DFT with a Hann window).
    static func amplitude(of freq: Double, in x: [Float], rate: Double) -> Double {
        var re = 0.0, im = 0.0, wsum = 0.0
        let n = x.count
        for i in 0 ..< n {
            let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))
            let a = 2 * Double.pi * freq * Double(i) / rate
            re += Double(x[i]) * w * cos(a)
            im -= Double(x[i]) * w * sin(a)
            wsum += w
        }
        return 2 * (re * re + im * im).squareRoot() / wsum
    }
}

final class AudioLevelTests: XCTestCase {
    func testSilenceIsFloor() {
        XCTAssertEqual(AudioLevel.measure([Float](repeating: 0, count: 480)), .silence)
        XCTAssertEqual(AudioLevel.measure([]), .silence)
    }

    func testFullScaleSine() {
        let level = AudioLevel.measure(Signal.sine(freq: 1000, rate: 48000, seconds: 0.1))
        XCTAssertEqual(level.rms, -3.01, accuracy: 0.02)
        XCTAssertEqual(level.peak, 0, accuracy: 0.01)
    }

    func testSpeechAndNoiseLevels() {
        // ~-13 dBFS RMS speech-like sine and a -60 dBFS floor, as measured on the hardware.
        let amp = Float(pow(10, -10.0 / 20)) // -10 dB peak sine = -13 dBFS RMS
        let speech = AudioLevel.measure(Signal.sine(freq: 440, rate: 48000, seconds: 0.1, amplitude: amp))
        XCTAssertEqual(speech.rms, -13.01, accuracy: 0.05)
        XCTAssertEqual(speech.peak, -10, accuracy: 0.05)
        let dc = AudioLevel.measure([Float](repeating: 0.001, count: 100))
        XCTAssertEqual(dc.rms, -60, accuracy: 0.01)
        XCTAssertEqual(dc.peak, -60, accuracy: 0.01)
    }

    func testPeakUsesAbsoluteValueAndIgnoresNaN() {
        let level = AudioLevel.measure([0, -0.5, .nan, 0.25])
        XCTAssertEqual(level.peak, AudioLevel.dBFS(0.5), accuracy: 0.001)
        XCTAssertEqual(AudioLevel.dBFS(0), AudioLevel.floor)
        XCTAssertEqual(AudioLevel.dBFS(2), 6.02, accuracy: 0.01)
    }

    func testMeterAttackReleaseAndPeakHold() {
        var meter = AudioLevelMeter(release: 0.3, peakHold: 1.0)
        let loud = AudioLevel(rms: -13, peak: -1)
        let quiet = AudioLevel(rms: -60, peak: -55)
        XCTAssertEqual(meter.update(loud, duration: 0.01), loud) // instant attack
        // After one release time constant the rms has covered 1 - 1/e of the drop.
        var l = AudioLevel.silence
        for _ in 0 ..< 30 { l = meter.update(quiet, duration: 0.01) }
        XCTAssertEqual(l.rms, -13 + (-47) * Float(1 - exp(-1.0)), accuracy: 0.2)
        XCTAssertEqual(l.peak, -1, "peak held for 1 s")
        for _ in 0 ..< 69 { l = meter.update(quiet, duration: 0.01) }
        XCTAssertEqual(l.peak, -1, "still held at 0.99 s")
        for _ in 0 ..< 200 { l = meter.update(quiet, duration: 0.01) }
        XCTAssertEqual(l.rms, -60, accuracy: 0.1)
        XCTAssertEqual(l.peak, -55, accuracy: 0.5, "peak released after the hold")
        // A new louder peak resets the hold.
        l = meter.update(AudioLevel(rms: -20, peak: -3), duration: 0.01)
        XCTAssertEqual(l.peak, -3)
        XCTAssertEqual(l.rms, -20)
    }

    func testMeterProcessesSamples() {
        var meter = AudioLevelMeter()
        let l = meter.process(Signal.sine(freq: 1000, rate: 48000, seconds: 0.05), sampleRate: 48000)
        XCTAssertEqual(l.rms, -3.01, accuracy: 0.02)
        meter.reset()
        XCTAssertEqual(meter.level, .silence)
    }
}

final class AudioConvertTests: XCTestCase {
    func testDownmixInterleavedAndPlanar() {
        XCTAssertEqual(AudioDownmix.mono(interleaved: [1, 0, 0.5, 0.5, -1, -0.5], channels: 2), [0.5, 0.5, -0.75])
        XCTAssertEqual(AudioDownmix.mono(interleaved: [0.1, 0.2], channels: 1), [0.1, 0.2])
        XCTAssertEqual(AudioDownmix.mono(planar: [[1, 0.5, -1], [0, 0.5, -0.5]]), [0.5, 0.5, -0.75])
        // Identical channels (the real hardware) give the same signal back.
        let s = Signal.sine(freq: 300, rate: 48000, seconds: 0.01)
        XCTAssertEqual(AudioDownmix.mono(planar: [s, s]), s)
    }

    func testDownmixPlanarPointers() {
        var l: [Float] = [1, 2, 3]
        var r: [Float] = [3, 2, 1]
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                let chans = [lp.baseAddress!, rp.baseAddress!]
                chans.withUnsafeBufferPointer { cp in
                    XCTAssertEqual(AudioDownmix.mono(planar: cp.baseAddress!, channels: 2, frames: 3), [2, 2, 2])
                }
            }
        }
    }

    func testInt16ClampingAndRounding() {
        XCTAssertEqual(AudioPCM.int16([0, 1, -1, 2, -2, 0.5, .nan, .infinity, -.infinity]),
                       [0, 32767, -32767, 32767, -32767, 16384, 0, 32767, -32767])
        let data = AudioPCM.pcm16LE([1, -1, 0])
        XCTAssertEqual([UInt8](data), [0xFF, 0x7F, 0x01, 0x80, 0, 0])
        XCTAssertEqual(AudioPCM.int16(pcm16LE: data), [32767, -32767, 0])
        XCTAssertEqual(AudioPCM.float(Int16(-32768)), -1)
    }
}

final class AudioResamplerTests: XCTestCase {
    func testPassthroughAtSameRate() {
        let r = AudioResampler(inputRate: 16000, outputRate: 16000)
        XCTAssertTrue(r.isPassthrough)
        XCTAssertEqual(r.process([0.1, 0.2]), [0.1, 0.2])
        XCTAssertEqual(r.flush(), [])
    }

    private func convert(_ x: [Float], from: Double, to: Double, block: Int) -> [Float] {
        let r = AudioResampler(inputRate: from, outputRate: to)
        var out: [Float] = []
        var i = 0
        while i < x.count {
            out += r.process(Array(x[i ..< min(x.count, i + block)]))
            i += block
        }
        return out + r.flush()
    }

    func testSine48kTo16kIsAccurate() {
        let x = Signal.sine(freq: 1000, rate: 48000, seconds: 1, amplitude: 0.5)
        let y = convert(x, from: 48000, to: 16000, block: 4800)
        XCTAssertEqual(y.count, 16000)
        // Compare with the ideal 16 kHz sine, away from the edges.
        let ideal = Signal.sine(freq: 1000, rate: 16000, seconds: 1, amplitude: 0.5)
        var maxErr: Float = 0
        for i in 200 ..< 15800 { maxErr = max(maxErr, abs(y[i] - ideal[i])) }
        XCTAssertLessThan(maxErr, 0.005)
        XCTAssertEqual(Signal.amplitude(of: 1000, in: Array(y[200 ..< 15800]), rate: 16000), 0.5, accuracy: 0.005)
    }

    func testNonIntegerRatio44100() {
        let x = Signal.sine(freq: 1000, rate: 44100, seconds: 1, amplitude: 0.5)
        let y = convert(x, from: 44100, to: 16000, block: 441)
        XCTAssertEqual(y.count, 16000)
        let ideal = Signal.sine(freq: 1000, rate: 16000, seconds: 1, amplitude: 0.5)
        var maxErr: Float = 0
        for i in 200 ..< 15800 { maxErr = max(maxErr, abs(y[i] - ideal[i])) }
        XCTAssertLessThan(maxErr, 0.005)
    }

    func testUpsampling8kTo16k() {
        let x = Signal.sine(freq: 1000, rate: 8000, seconds: 0.5, amplitude: 0.5)
        let y = convert(x, from: 8000, to: 16000, block: 100)
        XCTAssertEqual(y.count, 8000)
        let ideal = Signal.sine(freq: 1000, rate: 16000, seconds: 0.5, amplitude: 0.5)
        var maxErr: Float = 0
        for i in 200 ..< 7800 { maxErr = max(maxErr, abs(y[i] - ideal[i])) }
        XCTAssertLessThan(maxErr, 0.01)
    }

    func testAntiAliasSuppresses12kTone() {
        // 12 kHz at 48 kHz would alias to 4 kHz at 16 kHz without the low-pass.
        let x = Signal.sine(freq: 12000, rate: 48000, seconds: 1, amplitude: 1)
        let y = Array(convert(x, from: 48000, to: 16000, block: 1000)[200 ..< 15800])
        let alias = Signal.amplitude(of: 4000, in: y, rate: 16000)
        XCTAssertLessThan(AudioLevel.dBFS(Float(alias)), -60)
        XCTAssertLessThan(AudioLevel.measure(y).rms, -55)
    }

    func testBlockSizeDoesNotChangeOutput() {
        let x = Signal.sine(freq: 700, rate: 48000, seconds: 0.2, amplitude: 0.3)
        let a = convert(x, from: 48000, to: 16000, block: x.count)
        let b = convert(x, from: 48000, to: 16000, block: 37)
        XCTAssertEqual(a.count, b.count)
        for i in 0 ..< a.count { XCTAssertEqual(a[i], b[i], accuracy: 1e-6) }
    }
}

final class WAVWriterTests: XCTestCase {
    func testInMemoryRoundTripThroughWAVInfo() throws {
        let w = WAVWriter(sampleRate: 16000)
        try w.write([0, 0.5, -0.5, 1])
        try w.write(int16: [1, -1])
        try w.finish()
        let data = try XCTUnwrap(w.data)
        XCTAssertEqual(data.count, 44 + 12)
        let info = try XCTUnwrap(WAVInfo.parse(data))
        XCTAssertEqual(info, WAVInfo(formatTag: 1, channels: 1, sampleRate: 16000, bitsPerSample: 16, dataBytes: 12))
        XCTAssertEqual(AudioPCM.int16(pcm16LE: data.subdata(in: 44 ..< 56)), [0, 16384, -16384, 32767, 1, -1])
        XCTAssertThrowsError(try w.write([0]))
    }

    func testFileRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a/b/test.wav")
        let w = try WAVWriter(url: url, sampleRate: 16000)
        for _ in 0 ..< 10 { try w.write([Float](repeating: 0.25, count: 1600)) }
        XCTAssertEqual(w.duration, 1, accuracy: 1e-9)
        try w.finish()
        try w.finish() // idempotent
        let info = try XCTUnwrap(WAVInfo.read(url))
        XCTAssertEqual(info.sampleRate, 16000)
        XCTAssertEqual(info.channels, 1)
        XCTAssertEqual(info.bitsPerSample, 16)
        XCTAssertEqual(info.duration, 1, accuracy: 1e-9)
        XCTAssertTrue(info.isBrowserPlayablePCM)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
        XCTAssertEqual(size, 44 + 32000)
        let riff = try Data(contentsOf: url).subdata(in: 4 ..< 8)
        XCTAssertEqual([UInt8](riff), [0x24, 0x7D, 0, 0]) // 36 + 32000
    }

    func testFileHandleAtOffset() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bin")
        defer { try? FileManager.default.removeItem(at: url) }
        FileManager.default.createFile(atPath: url.path, contents: Data([9, 9, 9]))
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        let w = try WAVWriter(fileHandle: h, sampleRate: 8000)
        try w.write([0.1, 0.2])
        try w.finish()
        try h.close()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(WAVInfo.parse(data.subdata(in: 3 ..< data.count))?.dataBytes, 4)
    }
}
