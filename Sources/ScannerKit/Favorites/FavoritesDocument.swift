import Foundation

public struct FavDepartment: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var record: HPERecord
    /// Records that belong to the department but aren't channels (e.g. `Rectangle`).
    public var extras: [HPERecord] = []
    /// `C-Freq` or `TGID` records.
    public var channels: [HPERecord] = []

    public init(record: HPERecord, extras: [HPERecord] = [], channels: [HPERecord] = []) {
        self.record = record
        self.extras = extras
        self.channels = channels
    }
}

public struct FavSite: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var record: HPERecord
    public var extras: [HPERecord] = []
    /// `T-Freq` records.
    public var frequencies: [HPERecord] = []

    public init(record: HPERecord, extras: [HPERecord] = [], frequencies: [HPERecord] = []) {
        self.record = record
        self.extras = extras
        self.frequencies = frequencies
    }
}

public struct FavSystem: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var record: HPERecord
    /// Non-structural records attached to the system (e.g. `DQKs_Status`, `AreaCounty`).
    public var extras: [HPERecord] = []
    public var sites: [FavSite] = []
    public var departments: [FavDepartment] = []

    public init(record: HPERecord, extras: [HPERecord] = [], sites: [FavSite] = [], departments: [FavDepartment] = []) {
        self.record = record
        self.extras = extras
        self.sites = sites
        self.departments = departments
    }

    public var isTrunk: Bool { record.type == RecordType.trunk }
    public var channelCount: Int { departments.reduce(0) { $0 + $1.channels.count } }

    /// True when `other` describes the same system (same type and name).
    public func isSameSystem(as other: FavSystem) -> Bool {
        record.type == other.record.type && record.name.caseInsensitiveCompare(other.record.name) == .orderedSame
    }

    /// Adds `other`'s sites, departments and channels that aren't already here:
    /// sites by name, departments by name, channels by TGID or frequency + tone.
    public mutating func merge(_ other: FavSystem) {
        for site in other.sites where !sites.contains(where: { $0.record.name == site.record.name }) {
            var site = site
            site.record.reparent(to: record)
            sites.append(site)
        }
        for dept in other.departments {
            if let d = departments.firstIndex(where: { $0.record.name == dept.record.name }) {
                for var ch in dept.channels where !departments[d].channels.contains(where: { Self.sameChannel($0, ch) }) {
                    ch.reparent(to: departments[d].record)
                    departments[d].channels.append(ch)
                }
            } else {
                var dept = dept
                dept.record.reparent(to: record)
                departments.append(dept)
            }
        }
    }

    private static func sameChannel(_ a: HPERecord, _ b: HPERecord) -> Bool {
        guard a.type == b.type else { return false }
        if a.type == RecordType.tgid { return a.tgid == b.tgid }
        return a.frequencyHz == b.frequencyHz && a.audioOption == b.audioOption
    }
}

extension HPERecord {
    /// Points this record's parent-id column at `parent` (no-op for blank-id files).
    mutating func reparent(to parent: HPERecord) {
        guard let keys = HPEBuilder.idKeys[type], keys.count > 1, idValue(keys[1]) != nil,
              let parentId = HPEBuilder.ownId(of: parent) else { return }
        setIdValue(keys[1], parentId)
    }
}

/// A favorites list file (`f_000001.hpe`), parsed into a system → department → channel tree.
public struct FavoritesListDocument: Hashable, Sendable {
    public var header: [HPERecord] = []
    public var systems: [FavSystem] = []
    public var format = TextFormat()

    public init(header: [HPERecord] = FavoritesListDocument.defaultHeader, systems: [FavSystem] = [], format: TextFormat = TextFormat()) {
        self.header = header
        self.systems = systems
        self.format = format
    }

    public static let defaultHeader = [
        HPERecord(type: "TargetModel", fields: ["BCDx36HP"]),
        HPERecord(type: "FormatVersion", fields: ["1.00"]),
    ]

    fileprivate enum Cursor { case none, system(Int), site(Int, Int), department(Int, Int) }

    public static func parse(_ text: String, format: TextFormat = TextFormat()) -> FavoritesListDocument {
        var doc = FavoritesListDocument(header: [], format: format)
        var cursor = Cursor.none

        for line in TextFile.lines(of: text) {
            guard let record = HPERecord(line: line) else { continue }
            switch record.type {
            case RecordType.conventional, RecordType.trunk:
                doc.systems.append(FavSystem(record: record))
                cursor = .system(doc.systems.count - 1)

            case RecordType.site:
                guard let s = cursor.systemIndex else { doc.header.append(record); continue }
                doc.systems[s].sites.append(FavSite(record: record))
                cursor = .site(s, doc.systems[s].sites.count - 1)

            case RecordType.cGroup, RecordType.tGroup:
                guard let s = cursor.systemIndex else { doc.header.append(record); continue }
                doc.systems[s].departments.append(FavDepartment(record: record))
                cursor = .department(s, doc.systems[s].departments.count - 1)

            case RecordType.cFreq, RecordType.tgid:
                if case let .department(s, d) = cursor {
                    doc.systems[s].departments[d].channels.append(record)
                } else {
                    doc.attachExtra(record, at: cursor)
                }

            case RecordType.tFreq:
                if case let .site(s, i) = cursor {
                    doc.systems[s].sites[i].frequencies.append(record)
                } else {
                    doc.attachExtra(record, at: cursor)
                }

            default:
                doc.attachExtra(record, at: cursor)
            }
        }
        return doc
    }

    private mutating func attachExtra(_ record: HPERecord, at cursor: Cursor) {
        switch cursor {
        case .none: header.append(record)
        case let .system(s): systems[s].extras.append(record)
        case let .site(s, i): systems[s].sites[i].extras.append(record)
        case let .department(s, d): systems[s].departments[d].extras.append(record)
        }
    }

    /// Flattened records in file order.
    public var records: [HPERecord] {
        var out = header
        for system in systems {
            out.append(system.record)
            out += system.extras
            for site in system.sites {
                out.append(site.record)
                out += site.extras
                out += site.frequencies
            }
            for dept in system.departments {
                out.append(dept.record)
                out += dept.extras
                out += dept.channels
            }
        }
        return out
    }

    public func serialized() -> Data {
        TextFile.encode(lines: records.map(\.line), format: format)
    }

    /// Highest numeric id used anywhere in the file.
    public var maxId: Int {
        records.flatMap(\.allIdValues).max() ?? 0
    }
}

private extension FavoritesListDocument.Cursor {
    var systemIndex: Int? {
        switch self {
        case .none: return nil
        case let .system(s), let .site(s, _), let .department(s, _): return s
        }
    }
}
