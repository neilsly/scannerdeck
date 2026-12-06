import Foundation

/// RMS and peak level of a block of samples, in dBFS (0 dBFS = full scale ±1.0; a full-scale
/// sine measures −3.01 dBFS RMS, 0 dBFS peak). Silence is clamped to `AudioLevel.floor`.
public struct AudioLevel: Equatable, Sendable {
    /// The lowest level reported (digital silence).
    public static let floor: Float = -120
    public static let silence = AudioLevel(rms: floor, peak: floor)

    public var rms: Float
    public var peak: Float

    public init(rms: Float, peak: Float) {
        self.rms = rms
        self.peak = peak
    }

    /// Linear amplitude → dBFS, clamped to `floor`.
    public static func dBFS(_ linear: Float) -> Float {
        guard linear.isFinite, linear > 0 else { return floor }
        return Swift.max(floor, 20 * log10(linear))
    }

    public static func measure(_ samples: [Float]) -> AudioLevel {
        samples.withUnsafeBufferPointer { measure($0) }
    }

    public static func measure(_ samples: UnsafeBufferPointer<Float>) -> AudioLevel {
        guard !samples.isEmpty else { return .silence }
        var sum: Double = 0
        var peak: Float = 0
        for s in samples where s.isFinite {
            sum += Double(s) * Double(s)
            peak = Swift.max(peak, abs(s))
        }
        let rms = Float((sum / Double(samples.count)).squareRoot())
        return AudioLevel(rms: dBFS(rms), peak: dBFS(peak))
    }
}

/// Smooths block levels for a meter: rises immediately (fast attack), falls with an
/// exponential release (default ~300 ms time constant), and holds the highest peak for
/// `peakHold` (default 1 s) before letting it fall at the same release rate.
///
/// Timing comes from the duration of the blocks fed in (sample count / sample rate), not the
/// wall clock, so it is deterministic. Not thread-safe; use from one thread.
public struct AudioLevelMeter: Sendable {
    public var release: TimeInterval
    public var peakHold: TimeInterval
    public private(set) var level: AudioLevel = .silence
    private var peakAge: TimeInterval = 0

    public init(release: TimeInterval = 0.3, peakHold: TimeInterval = 1.0) {
        self.release = release
        self.peakHold = peakHold
    }

    /// Feeds one block of mono samples and returns the smoothed level.
    @discardableResult
    public mutating func process(_ samples: [Float], sampleRate: Double) -> AudioLevel {
        update(AudioLevel.measure(samples), duration: sampleRate > 0 ? Double(samples.count) / sampleRate : 0)
    }

    /// Feeds the level of a block lasting `duration` seconds and returns the smoothed level.
    @discardableResult
    public mutating func update(_ block: AudioLevel, duration: TimeInterval) -> AudioLevel {
        let decay = release > 0 ? Float(1 - exp(-max(0, duration) / release)) : 1
        if block.rms >= level.rms {
            level.rms = block.rms
        } else {
            level.rms += (block.rms - level.rms) * decay
        }
        if block.peak >= level.peak {
            level.peak = block.peak
            peakAge = 0
        } else {
            peakAge += max(0, duration)
            if peakAge > peakHold { level.peak += (block.peak - level.peak) * decay }
        }
        level.rms = max(AudioLevel.floor, level.rms)
        level.peak = max(AudioLevel.floor, max(level.peak, level.rms))
        return level
    }

    public mutating func reset() {
        level = .silence
        peakAge = 0
    }
}
