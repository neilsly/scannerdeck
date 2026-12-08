import Foundation

/// The speech-to-text result for one recorded clip, stored as a JSON sidecar next to the
/// clip (`LIVE_….wav` → `LIVE_….json`) so it survives restarts and needs no database.
///
/// A transcript with empty `text` is still written: it means "transcribed, no speech found"
/// (tones, encrypted or data bursts, a silent hang), so the clip isn't transcribed again.
public struct ClipTranscript: Codable, Equatable, Sendable {
    /// Bumped when the format changes incompatibly; older sidecars still decode.
    public static let currentVersion = 1

    public struct Segment: Codable, Equatable, Sendable {
        /// Seconds from the start of the clip.
        public var start: Double
        public var end: Double
        public var text: String
        /// 0…1 when the engine reports it.
        public var confidence: Double?

        public init(start: Double, end: Double, text: String, confidence: Double? = nil) {
            self.start = start
            self.end = end
            self.text = text
            self.confidence = confidence
        }
    }

    public var version: Int
    /// The whole transcript, segments joined by spaces.
    public var text: String
    public var segments: [Segment]
    /// Mean confidence over the segments that report one (0…1).
    public var confidence: Double?
    /// e.g. `apple-speechtranscriber`.
    public var engine: String
    /// BCP-47 locale the engine used, e.g. `en-US`.
    public var locale: String
    public var createdAt: Date
    /// Length of the clip in seconds.
    public var audioDuration: Double?
    /// Wall-clock seconds the engine took.
    public var processingSeconds: Double?
    /// Set when the clip couldn't be read (damaged file); such clips aren't retried.
    public var error: String?

    public init(text: String, segments: [Segment] = [], confidence: Double? = nil, engine: String, locale: String,
                createdAt: Date = Date(), audioDuration: Double? = nil, processingSeconds: Double? = nil,
                error: String? = nil, version: Int = ClipTranscript.currentVersion) {
        self.version = version
        self.text = text
        self.segments = segments
        self.confidence = confidence
        self.engine = engine
        self.locale = locale
        self.createdAt = createdAt
        self.audioDuration = audioDuration
        self.processingSeconds = processingSeconds
        self.error = error
    }

    /// Builds a transcript from segments: text is the trimmed segment texts joined by a space,
    /// confidence the mean of the segments that have one (3 decimals).
    public init(segments: [Segment], engine: String, locale: String, createdAt: Date = Date(),
                audioDuration: Double? = nil, processingSeconds: Double? = nil) {
        let parts = segments.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let confs = segments.compactMap(\.confidence)
        self.init(text: parts.joined(separator: " "), segments: segments,
                  confidence: confs.isEmpty ? nil : (confs.reduce(0, +) / Double(confs.count) * 1000).rounded() / 1000,
                  engine: engine, locale: locale, createdAt: createdAt, audioDuration: audioDuration,
                  processingSeconds: processingSeconds)
    }

    /// True when no speech was recognised.
    public var hasSpeech: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: Sidecar files

    public static let sidecarExtension = "json"

    /// `<folder>/<clip name without extension>.json`
    public static func sidecarURL(for clip: URL) -> URL {
        clip.deletingPathExtension().appendingPathExtension(sidecarExtension)
    }

    public static func encode(_ t: ClipTranscript) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(t)
    }

    public static func decode(_ data: Data) throws -> ClipTranscript {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(ClipTranscript.self, from: data)
    }

    /// The clip's transcript, or nil when there is none (or it can't be read).
    public static func load(for clip: URL) -> ClipTranscript? {
        guard let data = try? Data(contentsOf: sidecarURL(for: clip)) else { return nil }
        return try? decode(data)
    }

    /// Writes the sidecar atomically.
    public func write(for clip: URL) throws {
        try Self.encode(self).write(to: Self.sidecarURL(for: clip), options: .atomic)
    }

    public static func exists(for clip: URL, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        fileExists(sidecarURL(for: clip).path)
    }
}

/// Finds clips under the clips folder and splits them into transcribed and not yet.
public enum TranscriptScan {
    public struct Result: Equatable, Sendable {
        /// Clips with no sidecar, newest first.
        public var pending: [URL]
        /// Clips that already have a sidecar.
        public var transcribed: Int

        public init(pending: [URL], transcribed: Int) {
            self.pending = pending
            self.transcribed = transcribed
        }
    }

    /// Newest first by the time in the clip's name (`DiscoveryLog.clipTime`), then by
    /// `fallbackTime` (e.g. the file date) for names without one; ties by path, so the order
    /// is stable.
    public static func newestFirst(_ clips: [URL], timeZone: TimeZone = .current,
                                   fallbackTime: (URL) -> Date? = { _ in nil }) -> [URL] {
        let keyed = clips.map { ($0, DiscoveryLog.clipTime($0, timeZone: timeZone) ?? fallbackTime($0) ?? .distantPast) }
        return keyed.sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.path < b.0.path }.map(\.0)
    }

    /// Walks `root` for `.wav` clips. Clips modified less than `minAge` seconds ago are left
    /// out of `pending` (they may still be being written; live clips arrive by themselves).
    public static func scan(root: URL, minAge: TimeInterval = 60, now: Date = Date()) -> Result {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                         options: [.skipsHiddenFiles]) else { return Result(pending: [], transcribed: 0) }
        var wavs: [URL] = []
        var sidecars = Set<String>()
        var modified: [URL: Date] = [:]
        for case let url as URL in walker {
            switch url.pathExtension.lowercased() {
            case "wav":
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile != false else { continue }
                wavs.append(url)
                if let d = values?.contentModificationDate { modified[url] = d }
            case ClipTranscript.sidecarExtension:
                sidecars.insert(url.deletingPathExtension().standardizedFileURL.path)
            default:
                continue
            }
        }
        var pending: [URL] = []
        var transcribed = 0
        for wav in wavs {
            if sidecars.contains(wav.deletingPathExtension().standardizedFileURL.path) {
                transcribed += 1
            } else if let m = modified[wav], now.timeIntervalSince(m) < minAge {
                continue
            } else {
                pending.append(wav)
            }
        }
        return Result(pending: newestFirst(pending, fallbackTime: { modified[$0] }), transcribed: transcribed)
    }
}
