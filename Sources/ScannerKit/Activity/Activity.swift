import Foundation

/// One transmission heard on a trunked system, as recorded for site activity discovery.
public struct CallRecord: Codable, Hashable, Sendable {
    public var start: Date
    public var end: Date
    public var system: String
    public var site: String
    /// Normalised talkgroup (`TGID:2101` → `2101`).
    public var tgid: String
    /// Name the scanner showed (empty in ID Search for talkgroups not in favorites).
    public var name: String
    public var department: String
    public var unitID: String
    public var frequency: String
    /// Where the record came from: nil for live serial logging, `discovery:<run key>` for an
    /// imported Discovery run (used to avoid importing a run twice).
    public var source: String?
    /// Whether the scanner reported this call as encrypted (nil when unknown).
    public var encrypted: Bool?

    public init(start: Date, end: Date, system: String, site: String, tgid: String, name: String = "",
                department: String = "", unitID: String = "", frequency: String = "")
    {
        self.start = start; self.end = end; self.system = system; self.site = site
        self.tgid = CallRecord.normalize(tgid: tgid); self.name = name; self.department = department
        self.unitID = unitID; self.frequency = frequency
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// Whether `raw` names a real talkgroup (`TGID:3152`), not a placeholder like `TGID:---`.
    public static func isTalkgroupID(_ raw: String) -> Bool {
        normalize(tgid: raw).contains { $0.isNumber }
    }

    /// Whether this record is a real call (has a talkgroup ID).
    public var hasTalkgroup: Bool { Self.isTalkgroupID(tgid) }

    /// Strips the scanner's `TGID:` / `UID:` style prefixes and whitespace.
    public static func normalize(tgid raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if let colon = s.firstIndex(of: ":") { s = String(s[s.index(after: colon)...]) }
        return s.trimmingCharacters(in: .whitespaces)
    }
}

/// How a talkgroup behaves on a site over the logged period.
public enum ActivityPattern: String, Codable, Sendable {
    /// Heard on two or more different days.
    case regular
    /// Heard only in one short burst while the log covers at least two days: likely an
    /// out-of-area unit passing through.
    case visiting
    /// Not enough history to tell yet.
    case learning

    public var explanation: String {
        switch self {
        case .regular: return "Heard on more than one day: regular local traffic."
        case .visiting: return "Heard only in one short burst: probably visiting from another area."
        case .learning: return "Not enough history yet to tell."
        }
    }
}

/// Per-site summary for one talkgroup.
public struct TalkgroupActivity: Identifiable, Hashable, Sendable {
    public var system: String
    public var site: String
    public var tgid: String
    /// Most recent non-empty name the scanner showed.
    public var heardName: String
    public var firstHeard: Date
    public var lastHeard: Date
    public var calls: Int
    public var airtime: TimeInterval
    /// Calls per hour of day (local time), 24 entries.
    public var hourCounts: [Int]
    public var distinctDays: Int
    public var unitIDs: Set<String>
    public var pattern: ActivityPattern
    /// Calls whose encryption the scanner reported, and how many of those were encrypted.
    public var encryptionKnownCalls: Int = 0
    public var encryptedCalls: Int = 0

    /// Encryption as heard by the scanner, or nil if it never said.
    public var heardEncryption: RREncryption? {
        guard encryptionKnownCalls > 0 else { return nil }
        if encryptedCalls == 0 { return RREncryption.none }
        return encryptedCalls == encryptionKnownCalls ? .full : .partial
    }

    public var id: String { "\(system)|\(site)|\(tgid)" }
    public var tgidNumber: Int { Int(tgid) ?? Int.max }

    /// The busiest stretch of the day, e.g. "7–9 AM", from the hour histogram.
    public var busiestHours: String? {
        guard let peak = hourCounts.indices.max(by: { hourCounts[$0] < hourCounts[$1] }), hourCounts[peak] > 0 else { return nil }
        // Grow a window around the peak while neighbours are at least half as busy.
        let threshold = max(1, hourCounts[peak] / 2)
        var lo = peak, hi = peak
        while lo > 0, hourCounts[lo - 1] >= threshold { lo -= 1 }
        while hi < 23, hourCounts[hi + 1] >= threshold { hi += 1 }
        return ActivityAnalyzer.hourRange(lo, hi + 1)
    }
}

public enum ActivityAnalyzer {
    /// A burst counts as "short" if all calls fall within this window.
    public static let visitingBurst: TimeInterval = 3 * 3600
    /// Visiting is only judged once the site's log covers this long.
    public static let minimumHistory: TimeInterval = 48 * 3600

    /// Summaries for every talkgroup heard, per system and site, busiest first.
    public static func summarize(_ calls: [CallRecord], calendar: Calendar = .current) -> [TalkgroupActivity] {
        // Log span per system+site, for judging "visiting".
        var spans: [String: (Date, Date)] = [:]
        for c in calls {
            let key = "\(c.system)|\(c.site)"
            let s = spans[key]
            spans[key] = (min(s?.0 ?? c.start, c.start), max(s?.1 ?? c.end, c.end))
        }

        var byKey: [String: [CallRecord]] = [:]
        for c in calls where c.hasTalkgroup {
            byKey["\(c.system)|\(c.site)|\(c.tgid)", default: []].append(c)
        }

        return byKey.values.map { group in
            let sorted = group.sorted { $0.start < $1.start }
            let first = sorted.first!, last = sorted.last!
            var hours = Array(repeating: 0, count: 24)
            var days = Set<DateComponents>()
            for c in sorted {
                hours[calendar.component(.hour, from: c.start)] += 1
                days.insert(calendar.dateComponents([.year, .month, .day], from: c.start))
            }
            let span = spans["\(first.system)|\(first.site)"].map { $0.1.timeIntervalSince($0.0) } ?? 0
            let ownSpan = sorted.map(\.end).max()!.timeIntervalSince(first.start)
            let pattern: ActivityPattern
            if days.count >= 2 {
                pattern = .regular
            } else if span >= minimumHistory, ownSpan <= visitingBurst {
                pattern = .visiting
            } else {
                pattern = .learning
            }
            return TalkgroupActivity(
                system: first.system, site: first.site, tgid: first.tgid,
                heardName: sorted.last(where: { !$0.name.isEmpty && !$0.name.hasPrefix("TGID") })?.name ?? "",
                firstHeard: first.start, lastHeard: last.end,
                calls: sorted.count, airtime: sorted.reduce(0) { $0 + $1.duration },
                hourCounts: hours, distinctDays: days.count,
                unitIDs: Set(sorted.map(\.unitID).filter { !$0.isEmpty }),
                pattern: pattern,
                encryptionKnownCalls: sorted.filter { $0.encrypted != nil }.count,
                encryptedCalls: sorted.filter { $0.encrypted == true }.count
            )
        }
        .sorted { ($0.calls, $0.airtime, -$0.tgidNumber) > ($1.calls, $1.airtime, -$1.tgidNumber) }
    }

    static func hourRange(_ start: Int, _ end: Int) -> String {
        func label(_ h: Int) -> String {
            let h = h % 24
            switch h {
            case 0: return "12 AM"
            case 12: return "12 PM"
            default: return h < 12 ? "\(h) AM" : "\(h - 12) PM"
            }
        }
        return end - start <= 1 ? label(start) : "\(label(start))–\(label(end))"
    }
}

/// Append-only JSON-lines file of `CallRecord`s, so history survives app launches and
/// switching the scanner between serial and SD-card mode.
public struct ActivityLogFile: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let dir = support.appendingPathComponent("ScannerDeck", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("activity.jsonl")
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Reads every record, skipping lines that don't decode (e.g. a torn final write).
    public func load() -> [CallRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? Self.decoder.decode(CallRecord.self, from: Data($0)) }
    }

    public func append(_ records: [CallRecord]) throws {
        guard !records.isEmpty else { return }
        var data = Data()
        for r in records {
            data.append(try Self.encoder.encode(r))
            data.append(UInt8(ascii: "\n"))
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// Replaces the file (used to clear history or drop one system/site).
    public func rewrite(_ records: [CallRecord]) throws {
        var data = Data()
        for r in records {
            data.append(try Self.encoder.encode(r))
            data.append(UInt8(ascii: "\n"))
        }
        try data.write(to: url, options: .atomic)
    }
}
