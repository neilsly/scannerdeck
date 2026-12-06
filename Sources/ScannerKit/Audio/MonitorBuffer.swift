import Foundation
import os

/// A small FIFO of mono samples between the capture tap and a playback render callback
/// (the "Listen" monitor), built for low, bounded latency:
///
/// - Playback starts (and restarts after an underrun) only once `startLevel` samples are
///   buffered, so blocks arriving in bursts don't stutter. `startLevel` grows to 1.5× the
///   largest block written, since the capture side may deliver bigger blocks than asked.
/// - When more than `maxLevel` samples are waiting (the input clock runs faster than the
///   output's, or playback stalled), the oldest are dropped back down to `startLevel`, so
///   latency never creeps up.
/// - An underrun pads the output with silence and re-primes.
///
/// Thread-safe; the lock (an unfair lock) is held only for a copy, so `read` may be called
/// from a render callback. Storage is allocated once.
public final class MonitorBuffer: @unchecked Sendable {
    public let capacity: Int
    private let minimumStart: Int
    private let minimumMax: Int
    private let lock = OSAllocatedUnfairLock()
    private let storage: UnsafeMutablePointer<Float>
    private var head = 0 // next read index
    private var count = 0
    private var priming = true
    private var largestWrite = 0
    private var _underruns = 0
    private var _dropped = 0

    /// - Parameters:
    ///   - capacity: Hard limit on buffered samples.
    ///   - startLevel: Samples needed before playback (re)starts.
    ///   - maxLevel: Above this the oldest samples are dropped back to the start level.
    public init(capacity: Int, startLevel: Int, maxLevel: Int) {
        self.capacity = max(2, capacity)
        minimumStart = min(max(0, startLevel), self.capacity)
        minimumMax = min(max(minimumStart, maxLevel), self.capacity)
        storage = .allocate(capacity: self.capacity)
        storage.initialize(repeating: 0, count: self.capacity)
    }

    deinit { storage.deallocate() }

    /// Samples needed before playback starts, given the blocks written so far.
    public var startLevel: Int { lock.withLockUnchecked { effectiveStart } }
    /// Buffered samples above which the oldest are dropped.
    public var maxLevel: Int { lock.withLockUnchecked { effectiveMax } }
    public var bufferedCount: Int { lock.withLockUnchecked { count } }
    /// Times playback ran dry.
    public var underruns: Int { lock.withLockUnchecked { _underruns } }
    /// Samples dropped to keep latency down.
    public var droppedSamples: Int { lock.withLockUnchecked { _dropped } }

    private var effectiveStart: Int { min(capacity, max(minimumStart, largestWrite + largestWrite / 2)) }
    private var effectiveMax: Int { min(capacity, max(minimumMax, effectiveStart * 2)) }

    public func write(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { write($0) }
    }

    public func write(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, !samples.isEmpty else { return }
        lock.withLockUnchecked {
            largestWrite = max(largestWrite, samples.count)
            // Only the newest `capacity` samples of an oversized block can be kept.
            var src = base
            var n = samples.count
            if n > capacity {
                _dropped += n - capacity
                src += n - capacity
                n = capacity
            }
            if count + n > capacity { drop(count + n - capacity) }
            var tail = (head + count) % capacity
            var left = n
            while left > 0 {
                let run = min(left, capacity - tail)
                (storage + tail).update(from: src, count: run)
                src += run
                left -= run
                tail = (tail + run) % capacity
            }
            count += n
            if count > effectiveMax { drop(count - effectiveStart) }
        }
    }

    /// Fills `frames` samples at `out` and returns how many were real audio (the rest is
    /// silence: still priming, or an underrun).
    @discardableResult
    public func read(into out: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        return lock.withLockUnchecked {
            if priming {
                guard count >= max(1, effectiveStart) else {
                    out.update(repeating: 0, count: frames)
                    return 0
                }
                priming = false
            }
            let n = min(frames, count)
            var dst = out
            var left = n
            while left > 0 {
                let run = min(left, capacity - head)
                dst.update(from: storage + head, count: run)
                dst += run
                left -= run
                head = (head + run) % capacity
            }
            count -= n
            if n < frames {
                (out + n).update(repeating: 0, count: frames - n)
                _underruns += 1
                priming = true
            }
            return n
        }
    }

    /// Empties the buffer and re-primes.
    public func reset() {
        lock.withLockUnchecked {
            head = 0
            count = 0
            priming = true
        }
    }

    private func drop(_ n: Int) {
        let n = min(n, count)
        head = (head + n) % capacity
        count -= n
        _dropped += n
    }
}
