import Foundation

/// Fixed-capacity sample history (oldest overwritten).
struct SampleRing {
    private var storage: [Float]
    private var head = 0 // next write index
    private(set) var count = 0
    var capacity: Int { storage.count }

    init(capacity: Int) { storage = [Float](repeating: 0, count: max(1, capacity)) }

    mutating func append<C: Collection>(contentsOf samples: C) where C.Element == Float {
        for s in samples.suffix(capacity) {
            storage[head] = s
            head = (head + 1) % capacity
        }
        count = min(capacity, count + samples.count)
    }

    /// The newest `n` samples (n clamped to `count`), oldest first.
    func last(_ n: Int) -> [Float] {
        let n = max(0, min(n, count))
        var out = [Float]()
        out.reserveCapacity(n)
        var i = (head - n + capacity) % capacity
        for _ in 0 ..< n {
            out.append(storage[i])
            i = (i + 1) % capacity
        }
        return out
    }

    mutating func removeAll() {
        head = 0
        count = 0
    }
}

/// Records each scanner call to its own WAV clip.
///
/// Feed it the live mono audio with `append(samples:at:)` (any rate; it resamples to
/// `recordRate`) and the scanner's call events with `callStarted(_:at:)` / `callEnded(at:)`.
///
/// - A pre-roll ring buffer (`preRoll`, default 1 s) is prepended to each clip, because the
///   scanner's status lags its audio a little.
/// - After `callEnded` the clip keeps recording for `postRoll` (default 0.7 s). A new call
///   on the same system + tgid within the post-roll continues the same clip; a different
///   tgid closes the clip at once and starts a new one (with its own pre-roll).
/// - A clip whose file reaches `maxDuration` (default 5 min, pre-roll included) is closed and recording continues in a
///   new file ("continuation" clips, never discarded).
/// - A clip whose call time (callStarted → callEnded, without pre/post-roll) is shorter than
///   `minDuration` (default 0.8 s) is deleted and not reported.
/// - Files: `<clipsRoot>/<safe system>/<safe site>/<tgid>/LIVE_SS-MM-HH_DD-MM-YYYY.wav`,
///   16-bit mono at `recordRate`, local time (`timeZone`), `_2`, `_3` on name collisions.
///
/// **Timing** is derived from sample counts, not the wall clock: every position is an index
/// in the stream of recorded (`recordRate`) samples. Each `append` anchors its first sample
/// to its `at` date; an event's date is converted to a sample index through the latest
/// anchor and clamped to the audio already received (an event can't be in the future, and
/// can reach back at most `preRoll + 2 s`). Pre/post-roll, max and min lengths are therefore
/// exact sample counts, independent of when blocks are delivered, and a clip's `start`
/// date is the anchored date of its first sample. This keeps tests deterministic.
///
/// **Threading**: every public method only enqueues work on a private serial queue and
/// returns at once, so `append` is safe to call from the real-time audio thread (no file
/// I/O, no waiting on locks held during I/O). Callbacks run on that queue.
public final class CallClipRecorder: @unchecked Sendable {
    public struct CallInfo: Equatable, Sendable {
        public var system: String
        public var site: String
        /// Digits only, e.g. "2101".
        public var tgid: String
        public var channel: String
        public var department: String
        public var unitID: String
        public var frequency: String

        public init(system: String, site: String, tgid: String, channel: String = "", department: String = "",
                    unitID: String = "", frequency: String = "") {
            self.system = system
            self.site = site
            self.tgid = tgid
            self.channel = channel
            self.department = department
            self.unitID = unitID
            self.frequency = frequency
        }
    }

    public struct FinishedClip: Equatable, Sendable {
        public var url: URL
        public var info: CallInfo
        /// Date of the clip's first sample (including pre-roll); the time in the file name.
        public var start: Date
        /// Length of the audio in the file.
        public var duration: TimeInterval
        /// Date the call itself started (the `callStarted` time, or the roll-over point for a
        /// continuation clip), for matching the clip to a hit.
        public var callStart: Date
        /// True for the second and later files of a call longer than `maxDuration`.
        public var isContinuation: Bool

        public init(url: URL, info: CallInfo, start: Date, duration: TimeInterval, callStart: Date, isContinuation: Bool) {
            self.url = url
            self.info = info
            self.start = start
            self.duration = duration
            self.callStart = callStart
            self.isContinuation = isContinuation
        }
    }

    public struct Configuration: Equatable, Sendable {
        public var preRoll: TimeInterval = 1.0
        public var postRoll: TimeInterval = 0.7
        public var maxDuration: TimeInterval = 300
        public var minDuration: TimeInterval = 0.8
        public var recordRate: Int = 16000

        public init(preRoll: TimeInterval = 1.0, postRoll: TimeInterval = 0.7, maxDuration: TimeInterval = 300,
                    minDuration: TimeInterval = 0.8, recordRate: Int = 16000) {
            self.preRoll = preRoll
            self.postRoll = postRoll
            self.maxDuration = maxDuration
            self.minDuration = minDuration
            self.recordRate = recordRate
        }
    }

    private struct ActiveClip {
        var info: CallInfo
        var writer: WAVWriter
        var url: URL
        var startPos: Int
        var startDate: Date
        var callStartPos: Int
        var callStartDate: Date
        var callEndPos: Int?
        var endPos: Int? // callEndPos + postRoll
        var isContinuation: Bool
    }

    public let clipsRoot: URL
    /// Rate of the samples passed to `append`.
    public let sampleRate: Double
    public let configuration: Configuration
    public let timeZone: TimeZone

    private let queue = DispatchQueue(label: "ScannerKit.CallClipRecorder", qos: .userInitiated)
    private let lock = NSLock()
    private var _onClipFinished: (@Sendable (FinishedClip) -> Void)?
    private var _onError: (@Sendable (Error) -> Void)?
    private var _onRecordingChanged: (@Sendable (Bool) -> Void)?
    private var _isRecording = false

    // Queue-confined state.
    private let resampler: AudioResampler
    private var ring: SampleRing
    private var position = 0 // recorded samples received so far
    private var anchor: (pos: Int, date: Date)?
    private var clip: ActiveClip?

    private var rate: Double { Double(configuration.recordRate) }
    private var preRollSamples: Int { Int((configuration.preRoll * rate).rounded()) }
    private var postRollSamples: Int { Int((configuration.postRoll * rate).rounded()) }
    private var maxSamples: Int { max(1, Int((configuration.maxDuration * rate).rounded())) }
    private var minSamples: Int { Int((configuration.minDuration * rate).rounded()) }

    /// How far back (beyond the pre-roll) an event's timestamp may reach into the ring.
    public static let maxEventLag: TimeInterval = 2

    public init(clipsRoot: URL, sampleRate: Double, configuration: Configuration = Configuration(),
                timeZone: TimeZone = .current) {
        self.clipsRoot = clipsRoot
        self.sampleRate = sampleRate
        self.configuration = configuration
        self.timeZone = timeZone
        resampler = AudioResampler(inputRate: sampleRate, outputRate: Double(configuration.recordRate))
        let ringSeconds = configuration.preRoll + Self.maxEventLag
        ring = SampleRing(capacity: Int((ringSeconds * Double(configuration.recordRate)).rounded()) + 1)
    }

    // MARK: Callbacks and state (any thread)

    /// Called on the recorder's queue for each clip that was kept.
    public var onClipFinished: (@Sendable (FinishedClip) -> Void)? {
        get { lock.withLock { _onClipFinished } }
        set { lock.withLock { _onClipFinished = newValue } }
    }

    /// Called on the recorder's queue when a clip file can't be created or written.
    public var onError: (@Sendable (Error) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }

    /// Called on the recorder's queue when a clip opens (true) or closes (false).
    public var onRecordingChanged: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { _onRecordingChanged } }
        set { lock.withLock { _onRecordingChanged = newValue } }
    }

    /// Whether a clip file is open (a call or its post-roll is being recorded).
    public var isRecording: Bool { lock.withLock { _isRecording } }

    // MARK: Input

    /// Mono samples at `sampleRate`; `time` is when the block's first sample was captured.
    public func append(samples: [Float], at time: Date) {
        queue.async { self.handleAppend(samples, at: time) }
    }

    public func callStarted(_ info: CallInfo, at time: Date) {
        queue.async { self.handleCallStarted(info, at: time) }
    }

    public func callEnded(at time: Date) {
        queue.async { self.handleCallEnded(at: time) }
    }

    /// Closes any open clip now (applying the minimum-length rule) and clears the pre-roll,
    /// e.g. when recording is switched off or the input device changes.
    public func stop() {
        queue.async {
            self.closeClip()
            self.ring.removeAll()
            self.resampler.reset()
            self.anchor = nil
        }
    }

    /// Blocks until all work queued so far has been done (tests, shutdown). Not for the audio thread.
    public func waitUntilIdle() {
        queue.sync {}
    }

    // MARK: Queue

    private func position(for date: Date) -> Int {
        let p: Int
        if let anchor {
            p = anchor.pos + Int((date.timeIntervalSince(anchor.date) * rate).rounded())
        } else {
            p = position
        }
        return min(position, max(position - ring.count, p))
    }

    private func date(for pos: Int, fallback: Date) -> Date {
        guard let anchor else { return fallback.addingTimeInterval(Double(pos - position) / rate) }
        return anchor.date.addingTimeInterval(Double(pos - anchor.pos) / rate)
    }

    private func handleAppend(_ input: [Float], at time: Date) {
        let samples = resampler.process(input)
        // The block's first input sample is at `time`; the resampler's ~1 ms delay is ignored.
        anchor = (position, time)
        var offset = 0
        while offset < samples.count {
            guard let c = clip else {
                ring.append(contentsOf: samples[offset...])
                position += samples.count - offset
                return
            }
            let maxEnd = c.startPos + maxSamples
            var limit = min(samples.count - offset, maxEnd - position)
            if let end = c.endPos { limit = min(limit, end - position) }
            limit = max(0, limit)
            if limit > 0 {
                let slice = samples[offset ..< offset + limit]
                var failed = false
                do { try c.writer.write(slice) } catch {
                    report(error)
                    failed = true
                }
                ring.append(contentsOf: slice)
                position += limit
                offset += limit
                if failed {
                    // E.g. the disk is full: keep what was written and stop, rather than
                    // failing (and reporting) again for every block of the rest of the call.
                    closeClip()
                    continue
                }
            }
            if let end = c.endPos, position >= end {
                closeClip()
            } else if position >= maxEnd {
                rollOver()
            }
        }
    }

    private func handleCallStarted(_ info: CallInfo, at time: Date) {
        let p = position(for: time)
        if var c = clip {
            if c.info.tgid == info.tgid, c.info.system == info.system {
                // Same talkgroup (still talking, or back within the post-roll): keep going.
                c.callEndPos = nil
                c.endPos = nil
                clip = c
                return
            }
            closeClip(endingAt: p)
        }
        openClip(info, startPos: max(p - preRollSamples, position - ring.count), callStartPos: p,
                 eventDate: time, continuation: false)
    }

    private func handleCallEnded(at time: Date) {
        guard var c = clip, c.endPos == nil else { return }
        let p = max(c.callStartPos, position(for: time))
        c.callEndPos = p
        c.endPos = p + postRollSamples
        clip = c
        if position >= p + postRollSamples { closeClip() }
    }

    private func openClip(_ info: CallInfo, startPos: Int, callStartPos: Int, eventDate: Date, continuation: Bool) {
        let startDate = date(for: startPos, fallback: eventDate)
        let callStartDate = date(for: callStartPos, fallback: eventDate)
        let url = ClipPaths.liveClipURL(clipsRoot: clipsRoot, system: info.system, site: info.site, tgid: info.tgid,
                                        start: startDate, timeZone: timeZone)
        do {
            let writer = try WAVWriter(url: url, sampleRate: configuration.recordRate)
            try writer.write(ring.last(position - startPos))
            clip = ActiveClip(info: info, writer: writer, url: url, startPos: startPos, startDate: startDate,
                              callStartPos: callStartPos, callStartDate: callStartDate, callEndPos: nil, endPos: nil,
                              isContinuation: continuation)
            setRecording(true)
        } catch {
            try? FileManager.default.removeItem(at: url)
            report(error)
        }
    }

    private func rollOver() {
        guard let c = clip else { return }
        if c.endPos != nil {
            closeClip() // already in post-roll: just stop here
            return
        }
        closeClip()
        openClip(c.info, startPos: position, callStartPos: position, eventDate: date(for: position, fallback: Date()),
                 continuation: true)
    }

    /// Finishes the open clip; `endingAt` is the end of the call when it wasn't ended yet.
    private func closeClip(endingAt: Int? = nil) {
        guard let c = clip else { return }
        clip = nil
        setRecording(false)
        let callEnd = c.callEndPos ?? endingAt ?? position
        do { try c.writer.finish() } catch { report(error) }
        if !c.isContinuation, callEnd - c.callStartPos < minSamples {
            try? FileManager.default.removeItem(at: c.url)
            return
        }
        let finished = FinishedClip(url: c.url, info: c.info, start: c.startDate, duration: c.writer.duration,
                                    callStart: c.callStartDate, isContinuation: c.isContinuation)
        lock.withLock { _onClipFinished }?(finished)
    }

    private func setRecording(_ value: Bool) {
        let callback: (@Sendable (Bool) -> Void)? = lock.withLock {
            guard _isRecording != value else { return nil }
            _isRecording = value
            return _onRecordingChanged
        }
        callback?(value)
    }

    private func report(_ error: Error) {
        lock.withLock { _onError }?(error)
    }
}
