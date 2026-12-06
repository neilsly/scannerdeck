import Foundation

/// How a stereo input becomes the mono signal the app uses.
public enum ChannelMix: String, CaseIterable, Sendable {
    /// Detect `sum` or `difference` from the audio itself (see `ChannelMixer`).
    case automatic
    /// (L + R) / 2, the usual downmix.
    case sum
    /// (L − R) / 2: for inputs that carry the signal with opposite polarity on the two sides.
    case difference
    case left
    case right
}

/// Mixes stereo capture to mono, detecting inputs whose channels have opposite polarity.
///
/// The user's "CUBILUX HLMS-C4 Line IN" delivers the scanner's voice on L and R with
/// opposite polarity (correlation −0.96 during calls), while the hum is identical on both
/// (+1.00 between calls). Averaging cancelled the voice by ~17 dB and kept the hum; the
/// difference keeps the voice at full level and cancels the hum (−60 → −97 dBFS).
///
/// `automatic` decides from loud passages only (voice, not the in-phase noise floor):
/// it accumulates L·L, R·R and L·R over blocks louder than `loudThreshold` with a slow
/// decay, and once `minLoudSeconds` of loud audio is in, picks `difference` when the
/// correlation is below −`decisionCorrelation` and `sum` when above it. Until then it uses
/// `initialGuess` (e.g. the last decision for this device). Single-threaded: use it from
/// the capture thread only. More than two channels: the first two are used.
public final class ChannelMixer {
    public var mode: ChannelMix
    /// What `automatic` currently uses; nil until decided (and no initial guess).
    public private(set) var detected: ChannelMix?
    /// Called (on the capture thread) when `automatic` decides or changes its mind.
    public var onDetect: ((ChannelMix, Double) -> Void)?

    public var loudThreshold: Float = -45
    public var minLoudSeconds: Double = 1.0
    public var decisionCorrelation: Double = 0.5
    /// Time constant (seconds of loud audio) of the correlation average.
    public var memorySeconds: Double = 20

    private var ll = 0.0, rr = 0.0, lr = 0.0
    private var loudSeconds = 0.0

    public init(mode: ChannelMix = .automatic, initialGuess: ChannelMix? = nil) {
        self.mode = mode
        detected = initialGuess.flatMap { $0 == .sum || $0 == .difference ? $0 : nil }
    }

    /// The mix in effect right now.
    public var effective: ChannelMix {
        mode == .automatic ? (detected ?? .sum) : mode
    }

    /// Correlation of the loud audio seen so far (nil before any).
    public var correlation: Double? {
        let d = (ll * rr).squareRoot()
        return d > 0 ? lr / d : nil
    }

    public func reset() {
        ll = 0; rr = 0; lr = 0; loudSeconds = 0
    }

    /// Planar buffers, e.g. `AVAudioPCMBuffer.floatChannelData`.
    public func mix(planar data: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames: Int,
                    sampleRate: Double) -> [Float]
    {
        guard channels > 0, frames > 0 else { return [] }
        if channels == 1 { return Array(UnsafeBufferPointer(start: data[0], count: frames)) }
        return mix(left: UnsafeBufferPointer(start: data[0], count: frames),
                   right: UnsafeBufferPointer(start: data[1], count: frames), stride: 1, sampleRate: sampleRate)
    }

    /// Interleaved samples (L R L R …).
    public func mix(interleaved samples: UnsafeBufferPointer<Float>, channels: Int, sampleRate: Double) -> [Float] {
        guard channels > 1, let base = samples.baseAddress else { return Array(samples) }
        let frames = samples.count / channels
        return mix(left: UnsafeBufferPointer(start: base, count: frames * channels),
                   right: UnsafeBufferPointer(start: base + 1, count: frames * channels - 1),
                   stride: channels, sampleRate: sampleRate)
    }

    public func mix(left: [Float], right: [Float], sampleRate: Double) -> [Float] {
        let n = min(left.count, right.count)
        return left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                mix(left: UnsafeBufferPointer(rebasing: l[0 ..< n]), right: UnsafeBufferPointer(rebasing: r[0 ..< n]),
                    stride: 1, sampleRate: sampleRate)
            }
        }
    }

    private func mix(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>, stride: Int,
                     sampleRate: Double) -> [Float]
    {
        let frames = stride == 1 ? min(left.count, right.count) : (left.count + stride - 1) / stride
        guard frames > 0 else { return [] }
        if mode == .automatic { observe(left: left, right: right, stride: stride, frames: frames, sampleRate: sampleRate) }
        let mix = effective
        return [Float](unsafeUninitializedCapacity: frames) { out, count in
            for f in 0 ..< frames {
                let l = left[f * stride], r = right[f * stride]
                switch mix {
                case .difference: out[f] = (l - r) * 0.5
                case .left: out[f] = l
                case .right: out[f] = r
                case .sum, .automatic: out[f] = (l + r) * 0.5
                }
            }
            count = frames
        }
    }

    private func observe(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>, stride: Int,
                         frames: Int, sampleRate: Double)
    {
        var bll = 0.0, brr = 0.0, blr = 0.0
        for f in 0 ..< frames {
            let l = Double(left[f * stride]), r = Double(right[f * stride])
            bll += l * l; brr += r * r; blr += l * r
        }
        let meanSquare = max(bll, brr) / Double(frames)
        let threshold = pow(10, Double(loudThreshold) / 10)
        guard meanSquare >= threshold, sampleRate > 0 else { return }
        let seconds = Double(frames) / sampleRate
        let keep = exp(-seconds / memorySeconds)
        ll = ll * keep + bll; rr = rr * keep + brr; lr = lr * keep + blr
        loudSeconds += seconds
        guard loudSeconds >= minLoudSeconds, let c = correlation else { return }
        let decision: ChannelMix? = c <= -decisionCorrelation ? .difference : c >= decisionCorrelation ? .sum : nil
        if let decision, decision != detected {
            detected = decision
            onDetect?(decision, c)
        }
    }
}
