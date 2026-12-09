import Foundation

/// Splits one clip's transcript among the hits recorded in it.
///
/// Back-to-back transmissions on the same talkgroup are recorded into one clip (the
/// recorder continues a clip when the same talkgroup comes back during post-roll), so
/// several hits share a clip. Each segment goes to exactly one hit, the one its time
/// overlaps most (or, with no overlap, the nearest), so text is neither repeated nor lost.
/// Scanner status lags the audio a little, which this tolerates.
public enum TranscriptSplit {
    /// A hit's span in seconds from the clip's first sample.
    public struct Span: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) {
            self.start = start
            self.end = max(start, end)
        }
    }

    /// The text for each of `hits` (same order); nil for a hit no speech falls in.
    /// Without segments (or without hits) the whole text goes to the earliest hit.
    public static func assign(_ transcript: ClipTranscript, to hits: [Span]) -> [String?] {
        guard !hits.isEmpty else { return [] }
        var out = [String?](repeating: nil, count: hits.count)
        let segments = transcript.segments.filter { !$0.text.isEmpty }
        if segments.isEmpty {
            if transcript.hasSpeech, let first = hits.indices.min(by: { hits[$0].start < hits[$1].start }) {
                out[first] = transcript.text
            }
            return out
        }
        var parts = [[String]](repeating: [], count: hits.count)
        for s in segments {
            parts[best(for: s, in: hits)].append(s.text)
        }
        for i in parts.indices where !parts[i].isEmpty {
            out[i] = parts[i].joined(separator: " ")
        }
        return out
    }

    static func best(for s: ClipTranscript.Segment, in hits: [Span]) -> Int {
        var bestIndex = 0
        var bestOverlap = -Double.infinity
        var bestGap = Double.infinity
        for (i, h) in hits.enumerated() {
            let overlap = min(s.end, h.end) - max(s.start, h.start)
            if overlap > 0 {
                if overlap > bestOverlap { bestOverlap = overlap; bestIndex = i }
            } else if bestOverlap <= 0 {
                let gap = -overlap
                if gap < bestGap { bestGap = gap; bestIndex = i; bestOverlap = 0 }
            }
        }
        return bestIndex
    }
}
