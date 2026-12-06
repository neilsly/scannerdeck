import Foundation

/// One listener of a `LiveAudioHub`: an `AsyncStream` of PCM16LE mono chunks at
/// `LiveAudioHub.sampleRate`. The stream finishes when `cancel()` is called (or the hub
/// finishes); cancelling the task iterating `chunks` unsubscribes too.
public final class LiveAudioSubscription: @unchecked Sendable {
    public let id: UUID
    public let chunks: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var _dropped = 0

    init(id: UUID, chunks: AsyncStream<Data>, continuation: AsyncStream<Data>.Continuation) {
        self.id = id
        self.chunks = chunks
        self.continuation = continuation
    }

    /// Chunks discarded because this listener fell behind.
    public var droppedChunks: Int { lock.withLock { _dropped } }

    func deliver(_ chunk: Data) {
        if case .dropped = continuation.yield(chunk) {
            lock.withLock { _dropped += 1 }
        }
    }

    func finish() { continuation.finish() }

    /// Ends the stream and removes the listener from the hub.
    public func cancel() { continuation.finish() }
}

/// Thread-safe fan-out of live audio to any number of listeners (web streams).
///
/// `publish` takes mono Float samples at 16 kHz (`sampleRate`), cuts them into chunks of
/// `chunkSamples` (default 1600 = 100 ms), converts each to PCM16LE once and hands it to every
/// subscriber. Each subscriber has a bounded buffer (`bufferedChunks`, default 20 = 2 s):
/// when a slow listener's buffer is full its oldest chunk is dropped, so `publish` never
/// blocks or grows memory. The lock is held only for in-memory work, so `publish` may be
/// called from the audio thread.
public final class LiveAudioHub: @unchecked Sendable {
    public static let sampleRate = 16000

    public let chunkSamples: Int
    public let bufferedChunks: Int
    private let lock = NSLock()
    private var subscribers: [UUID: LiveAudioSubscription] = [:]
    private var pending: [Float] = []

    public init(chunkDuration: TimeInterval = 0.1, bufferedChunks: Int = 20) {
        chunkSamples = max(1, Int((chunkDuration * Double(Self.sampleRate)).rounded()))
        self.bufferedChunks = max(1, bufferedChunks)
        pending.reserveCapacity(chunkSamples * 2)
    }

    public var listenerCount: Int { lock.withLock { subscribers.count } }

    public func subscribe() -> LiveAudioSubscription {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(bufferedChunks))
        let sub = LiveAudioSubscription(id: id, chunks: stream, continuation: continuation)
        continuation.onTermination = { [weak self] _ in self?.remove(id) }
        lock.withLock { subscribers[id] = sub }
        return sub
    }

    /// Mono samples at 16 kHz. Partial chunks are kept until the next call.
    public func publish(_ samples: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        if subscribers.isEmpty {
            pending.removeAll(keepingCapacity: true)
            return
        }
        pending.append(contentsOf: samples)
        var start = 0
        while pending.count - start >= chunkSamples {
            // Delivered under the lock so chunks stay in order even with several publishers;
            // `yield` never waits.
            let chunk = AudioPCM.pcm16LE(pending[start ..< start + chunkSamples])
            for sub in subscribers.values { sub.deliver(chunk) }
            start += chunkSamples
        }
        if start > 0 { pending.removeFirst(start) }
    }

    /// Ends every listener's stream (e.g. when the audio input stops for good).
    public func finishAll() {
        let all = lock.withLock { () -> [LiveAudioSubscription] in
            let all = Array(subscribers.values)
            subscribers.removeAll()
            pending.removeAll()
            return all
        }
        all.forEach { $0.finish() }
    }

    private func remove(_ id: UUID) {
        lock.withLock { _ = subscribers.removeValue(forKey: id) }
    }
}
