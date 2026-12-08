import Foundation

/// The clips waiting to be transcribed. Live clips (just recorded) always go before backfill
/// (older clips found on disk); within each, the newest clip goes first, so what the user is
/// most likely looking at is transcribed soonest. A clip is only ever queued once.
public struct TranscriptionQueue: Sendable {
    public enum Kind: Sendable, Equatable { case live, backfill }

    public struct Item: Sendable, Equatable {
        public var url: URL
        public var kind: Kind
    }

    /// Newest last (popped from the end).
    private var live: [URL] = []
    /// Newest last (popped from the end).
    private var backfill: [URL] = []
    private var queued = Set<String>()

    public init() {}

    public var liveCount: Int { live.count }
    public var backfillCount: Int { backfill.count }
    public var count: Int { live.count + backfill.count }
    public var isEmpty: Bool { count == 0 }

    public func contains(_ url: URL) -> Bool { queued.contains(Self.key(url)) }

    /// Queues a just-finished clip ahead of all backfill. Returns false if it was queued
    /// already (a queued backfill clip is promoted to live).
    @discardableResult
    public mutating func enqueueLive(_ url: URL) -> Bool {
        let k = Self.key(url)
        if queued.contains(k) {
            guard let i = backfill.firstIndex(where: { Self.key($0) == k }) else { return false }
            backfill.remove(at: i)
            live.append(url)
            return false
        }
        queued.insert(k)
        live.append(url)
        return true
    }

    /// Replaces the backfill with `newestFirst` (already sorted newest first, e.g. by
    /// `TranscriptScan`), leaving out clips that are queued as live. Returns how many are queued.
    @discardableResult
    public mutating func setBackfill(_ newestFirst: [URL]) -> Int {
        for u in backfill { queued.remove(Self.key(u)) }
        backfill = []
        var seen = Set<String>()
        for u in newestFirst.reversed() {
            let k = Self.key(u)
            guard !queued.contains(k), seen.insert(k).inserted else { continue }
            backfill.append(u)
        }
        // `backfill` is oldest first now; newest is popped first from the end.
        for u in backfill { queued.insert(Self.key(u)) }
        return backfill.count
    }

    /// Drops all backfill (live clips stay).
    public mutating func clearBackfill() { setBackfill([]) }

    /// Drops everything.
    public mutating func removeAll() {
        live = []
        backfill = []
        queued = []
    }

    /// Removes queued clips matching `predicate` (e.g. clips deleted by retention).
    public mutating func remove(where predicate: (URL) -> Bool) {
        let gone = (live + backfill).filter(predicate)
        guard !gone.isEmpty else { return }
        live.removeAll(where: predicate)
        backfill.removeAll(where: predicate)
        for u in gone { queued.remove(Self.key(u)) }
    }

    /// The next clip to transcribe: the newest live clip, else the newest backfill clip.
    public mutating func next() -> Item? {
        if let u = live.popLast() {
            queued.remove(Self.key(u))
            return Item(url: u, kind: .live)
        }
        if let u = backfill.popLast() {
            queued.remove(Self.key(u))
            return Item(url: u, kind: .backfill)
        }
        return nil
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }
}

/// Status line for Settings, e.g. "412 transcribed, 3 queued".
public enum TranscriptionStatusText {
    public static func summary(transcribed: Int, queued: Int, withoutSpeech: Int = 0, failed: Int = 0) -> String {
        var parts = ["\(transcribed.formatted()) transcribed"]
        if withoutSpeech > 0 { parts[0] += " (\(withoutSpeech.formatted()) with no speech)" }
        if queued > 0 { parts.append("\(queued.formatted()) queued") }
        if failed > 0 { parts.append("\(failed.formatted()) failed") }
        return parts.joined(separator: ", ")
    }
}
