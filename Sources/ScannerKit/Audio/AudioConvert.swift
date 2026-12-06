import Foundation

/// Multi-channel Float32 → mono Float32 (the average of the channels).
public enum AudioDownmix {
    /// Interleaved frames `L R L R …`.
    public static func mono(interleaved samples: UnsafeBufferPointer<Float>, channels: Int) -> [Float] {
        guard channels > 1 else { return Array(samples) }
        let frames = samples.count / channels
        let scale = 1 / Float(channels)
        return [Float](unsafeUninitializedCapacity: frames) { out, count in
            for f in 0 ..< frames {
                var sum: Float = 0
                let base = f * channels
                for c in 0 ..< channels { sum += samples[base + c] }
                out[f] = sum * scale
            }
            count = frames
        }
    }

    public static func mono(interleaved samples: [Float], channels: Int) -> [Float] {
        samples.withUnsafeBufferPointer { mono(interleaved: $0, channels: channels) }
    }

    /// Planar (one buffer per channel), e.g. `AVAudioPCMBuffer.floatChannelData`.
    public static func mono(planar channelData: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int) -> [Float] {
        guard channels > 0, frames > 0 else { return [] }
        if channels == 1 { return Array(UnsafeBufferPointer(start: channelData[0], count: frames)) }
        let scale = 1 / Float(channels)
        return [Float](unsafeUninitializedCapacity: frames) { out, count in
            for f in 0 ..< frames {
                var sum: Float = 0
                for c in 0 ..< channels { sum += channelData[c][f] }
                out[f] = sum * scale
            }
            count = frames
        }
    }

    public static func mono(planar channels: [[Float]]) -> [Float] {
        guard let first = channels.first else { return [] }
        if channels.count == 1 { return first }
        let frames = channels.map(\.count).min() ?? 0
        let scale = 1 / Float(channels.count)
        var out = [Float](repeating: 0, count: frames)
        for ch in channels {
            for f in 0 ..< frames { out[f] += ch[f] }
        }
        for f in 0 ..< frames { out[f] *= scale }
        return out
    }
}

/// Float ↔ 16-bit PCM.
public enum AudioPCM {
    /// Float in [−1, 1] → Int16, clamped (NaN → 0), rounded to nearest; ±1.0 → ±32767.
    @inline(__always)
    public static func int16(_ s: Float) -> Int16 {
        guard s == s else { return 0 } // NaN
        let c = min(1, max(-1, s))
        return Int16((c * 32767).rounded())
    }

    public static func int16(_ samples: [Float]) -> [Int16] {
        samples.map { int16($0) }
    }

    public static func float(_ s: Int16) -> Float { Float(s) / 32768 }

    public static func float(_ samples: [Int16]) -> [Float] { samples.map { float($0) } }

    /// Little-endian PCM16 bytes.
    public static func pcm16LE(_ samples: [Float]) -> Data {
        pcm16LE(samples[...])
    }

    public static func pcm16LE(_ samples: ArraySlice<Float>) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            var i = 0
            for s in samples {
                let v = UInt16(bitPattern: int16(s))
                p[i] = UInt8(v & 0xFF)
                p[i + 1] = UInt8(v >> 8)
                i += 2
            }
        }
        return data
    }

    /// Little-endian PCM16 bytes → Int16 samples (a trailing odd byte is ignored).
    public static func int16(pcm16LE data: Data) -> [Int16] {
        let bytes = [UInt8](data)
        return (0 ..< bytes.count / 2).map { Int16(bitPattern: UInt16(bytes[2 * $0]) | UInt16(bytes[2 * $0 + 1]) << 8) }
    }
}

/// Streaming mono sample-rate converter (any integer rate → any integer rate, e.g. 48 kHz →
/// `liveRate` 16 kHz).
///
/// Uses band-limited (windowed-sinc, Blackman window) interpolation: each output sample is a
/// weighted sum of the neighbouring input samples, with the sinc cutoff at 90 % of the lower
/// Nyquist frequency. When downsampling this is the anti-alias low-pass (≈ −70 dB stop band),
/// so e.g. a 12 kHz tone at 48 kHz does not fold down to 4 kHz at 16 kHz. Kernels for each
/// output phase are precomputed (rational ratio, ≤ 1024 phases, otherwise quantised to 1024).
///
/// Keeps history between calls, so blocks of any size give the same output as one long block;
/// output lags input by `latency` seconds (about 1 ms at 48 → 16 kHz). Call `flush()` at the
/// end of a stream to get the tail. Not thread-safe; use from one thread.
public final class AudioResampler {
    /// The rate of live audio and recorded clips.
    public static let liveRate: Double = 16000

    public let inputRate: Int
    public let outputRate: Int
    private let step: Int // M: input samples per L output phases
    private let phases: Int // L
    private let halfWidth: Int
    private let tableSize: Int
    private let kernels: [[Float]] // [tableSize + 1][2 * halfWidth]
    private var buffer: [Float]
    private var bufferStart: Int // absolute input index of buffer[0]
    private var inputIndex = 0 // integer part of the next output position (absolute input index)
    private var phase = 0 // fractional part, in 1/phases

    public init(inputRate: Double, outputRate: Double = AudioResampler.liveRate, zeroCrossings: Int = 16) {
        let inRate = max(1, Int(inputRate.rounded()))
        let outRate = max(1, Int(outputRate.rounded()))
        self.inputRate = inRate
        self.outputRate = outRate
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let g = gcd(inRate, outRate)
        step = inRate / g
        phases = outRate / g
        // Cutoff as a fraction of the input rate.
        let cutoff = 0.45 * Double(min(inRate, outRate)) / Double(inRate)
        let hw = max(1, Int((Double(zeroCrossings) / (2 * cutoff)).rounded(.up)))
        halfWidth = hw
        let table = min(phases, 1024)
        tableSize = table
        var ks: [[Float]] = []
        ks.reserveCapacity(table + 1)
        for p in 0 ... table {
            let frac = Double(p) / Double(table)
            var k = [Float](repeating: 0, count: 2 * hw)
            var sum = 0.0
            var taps = [Double](repeating: 0, count: 2 * hw)
            for j in 0 ..< 2 * hw {
                // Tap j is input sample (i - hw + 1 + j); distance from the output position i + frac.
                let d = frac + Double(hw - 1 - j)
                let x = 2 * cutoff * d
                let sinc = abs(x) < 1e-12 ? 1.0 : sin(Double.pi * x) / (Double.pi * x)
                let w = abs(d) >= Double(hw) ? 0 : 0.42 + 0.5 * cos(Double.pi * d / Double(hw)) + 0.08 * cos(2 * Double.pi * d / Double(hw))
                taps[j] = sinc * w
                sum += taps[j]
            }
            for j in 0 ..< 2 * hw { k[j] = Float(taps[j] / sum) } // unity gain at DC
            ks.append(k)
        }
        kernels = ks
        buffer = [Float](repeating: 0, count: hw) // silence before the first sample
        bufferStart = -hw
    }

    public var isPassthrough: Bool { inputRate == outputRate }

    /// Output delay in seconds.
    public var latency: TimeInterval { isPassthrough ? 0 : Double(halfWidth) / Double(inputRate) }

    /// Converts the next block of input; returns as many output samples as are ready.
    public func process(_ input: [Float]) -> [Float] {
        if isPassthrough { return input }
        buffer.append(contentsOf: input)
        return drain()
    }

    /// Pads with silence to push out the samples still held back by the filter.
    public func flush() -> [Float] {
        if isPassthrough { return [] }
        buffer.append(contentsOf: [Float](repeating: 0, count: halfWidth))
        let out = drain()
        reset()
        return out
    }

    public func reset() {
        buffer = [Float](repeating: 0, count: halfWidth)
        bufferStart = -halfWidth
        inputIndex = 0
        phase = 0
    }

    private func drain() -> [Float] {
        let available = bufferStart + buffer.count // absolute index one past the last input sample
        var out: [Float] = []
        out.reserveCapacity(Int(Double(buffer.count) * Double(phases) / Double(step)) + 1)
        buffer.withUnsafeBufferPointer { buf in
            while inputIndex + halfWidth < available {
                let first = inputIndex - halfWidth + 1 - bufferStart
                let t = phases == tableSize ? phase : Int((Double(phase) * Double(tableSize) / Double(phases)).rounded())
                var acc: Float = 0
                kernels[t].withUnsafeBufferPointer { k in
                    for j in 0 ..< k.count { acc += k[j] * buf[first + j] }
                }
                out.append(acc)
                phase += step
                inputIndex += phase / phases
                phase %= phases
            }
        }
        // Keep only what the next output still needs.
        let keepFrom = inputIndex - halfWidth + 1
        let drop = min(buffer.count, max(0, keepFrom - bufferStart))
        if drop > 0 {
            buffer.removeFirst(drop)
            bufferStart += drop
        }
        return out
    }
}
