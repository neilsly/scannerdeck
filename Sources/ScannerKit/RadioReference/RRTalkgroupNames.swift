import Foundation

/// A compact, cacheable table of a RadioReference trunked system's talkgroup names, used to
/// name talkgroups the scanner only knows by number (ID Search hits outside favorites).
///
/// Saved as `<directory>/<systemId>.json`; refreshed when older than `maxAge`.
public struct RRTalkgroupNames: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        /// RR alpha tag, e.g. "41FDN".
        public var alpha: String
        /// RR description, e.g. "Kent County Fire - North".
        public var description: String
        /// RR category, e.g. "Kent County (41)".
        public var category: String
        /// `RREncryption` raw value (0 clear, 1 partly, 2 fully encrypted).
        public var encryption: Int

        public init(alpha: String, description: String, category: String, encryption: Int = 0) {
            self.alpha = alpha
            self.description = description
            self.category = category
            self.encryption = encryption
        }

        /// The short name for a hit's Channel: the alpha tag, else the description.
        public var name: String {
            let a = alpha.trimmingCharacters(in: .whitespaces)
            return a.isEmpty ? description.trimmingCharacters(in: .whitespaces) : a
        }
    }

    public static let maxAge: TimeInterval = 7 * 24 * 3600

    public var systemId: Int
    public var systemName: String
    public var fetchedAt: Date
    /// By decimal TGID (digits only, no leading zeros).
    public var entries: [String: Entry]

    public init(systemId: Int, systemName: String, fetchedAt: Date = Date(), entries: [String: Entry]) {
        self.systemId = systemId
        self.systemName = systemName
        self.fetchedAt = fetchedAt
        self.entries = entries
    }

    public init(catalog: RRTrunkCatalog, fetchedAt: Date = Date()) {
        let categories = Dictionary(catalog.categories.map { ($0.id, $0.name) }) { a, _ in a }
        var entries: [String: Entry] = [:]
        for tg in catalog.talkgroups {
            let key = Self.key(tg.talkgroup.tgid)
            guard !key.isEmpty, entries[key] == nil else { continue }
            entries[key] = Entry(alpha: tg.alpha, description: tg.description,
                                 category: categories[tg.categoryId] ?? "", encryption: tg.encryption.rawValue)
        }
        self.init(systemId: catalog.systemId, systemName: catalog.name, fetchedAt: fetchedAt, entries: entries)
    }

    /// `"TGID:03152"` / `"3152"` → `"3152"`; empty for placeholders like `"---"`.
    public static func key(_ tgid: String) -> String {
        let digits = CallRecord.normalize(tgid: tgid).filter(\.isNumber)
        let trimmed = digits.drop { $0 == "0" }
        return trimmed.isEmpty ? (digits.isEmpty ? "" : "0") : String(trimmed)
    }

    public func entry(tgid: String) -> Entry? {
        let k = Self.key(tgid)
        return k.isEmpty ? nil : entries[k]
    }

    public func isStale(now: Date = Date(), maxAge: TimeInterval = Self.maxAge) -> Bool {
        now.timeIntervalSince(fetchedAt) > maxAge
    }

    // MARK: Disk cache

    public static func fileURL(systemId: Int, in directory: URL) -> URL {
        directory.appendingPathComponent("\(systemId).json")
    }

    public func save(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: Self.fileURL(systemId: systemId, in: directory), options: .atomic)
    }

    /// Every table in `directory`, by system id; unreadable files are skipped.
    public static func loadAll(from directory: URL) -> [Int: RRTalkgroupNames] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var out: [Int: RRTalkgroupNames] = [:]
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url), let table = try? decoder.decode(Self.self, from: data) {
                out[table.systemId] = table
            }
        }
        return out
    }
}
