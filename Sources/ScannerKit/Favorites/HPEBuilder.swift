import Foundation

// MARK: Source-neutral import models

public struct ImportChannel: Sendable, Hashable {
    public var name: String
    public var frequencyHz: Int
    public var modulation: String
    public var audioOption: String
    public var serviceType: Int
    public init(name: String, frequencyHz: Int, modulation: String = "AUTO", audioOption: String = "", serviceType: Int = ServiceType.other) {
        self.name = name; self.frequencyHz = frequencyHz; self.modulation = modulation
        self.audioOption = audioOption; self.serviceType = serviceType
    }
}

public struct ImportLocation: Sendable, Hashable {
    public var latitude: Double
    public var longitude: Double
    public var rangeMiles: Double
    public init(latitude: Double, longitude: Double, rangeMiles: Double) {
        self.latitude = latitude; self.longitude = longitude; self.rangeMiles = rangeMiles
    }
}

public struct ImportGroup<Item: Sendable & Hashable>: Sendable, Hashable {
    public var name: String
    public var location: ImportLocation?
    public var items: [Item]
    public init(name: String, location: ImportLocation? = nil, items: [Item]) {
        self.name = name; self.location = location; self.items = items
    }
}

public struct ImportConventional: Sendable, Hashable {
    public var name: String
    public var groups: [ImportGroup<ImportChannel>]
    public init(name: String, groups: [ImportGroup<ImportChannel>]) { self.name = name; self.groups = groups }
}

public struct ImportTalkgroup: Sendable, Hashable {
    public var name: String
    public var tgid: String
    public var audioType: String
    public var serviceType: Int
    public var avoided: Bool
    public init(name: String, tgid: String, audioType: String = "ALL", serviceType: Int = ServiceType.other, avoided: Bool = false) {
        self.name = name; self.tgid = tgid; self.audioType = audioType
        self.serviceType = serviceType; self.avoided = avoided
    }
}

public struct ImportSite: Sendable, Hashable {
    public var name: String
    public var location: ImportLocation?
    public var frequencies: [(hz: Int, lcn: Int)]
    public init(name: String, location: ImportLocation?, frequencies: [(hz: Int, lcn: Int)]) {
        self.name = name; self.location = location; self.frequencies = frequencies
    }
    public static func == (a: ImportSite, b: ImportSite) -> Bool {
        a.name == b.name && a.location == b.location && a.frequencies.map(\.hz) == b.frequencies.map(\.hz)
    }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(frequencies.map(\.hz)) }
}

public struct ImportTrunk: Sendable, Hashable {
    public var name: String
    public var type: String
    public var sites: [ImportSite]
    public var groups: [ImportGroup<ImportTalkgroup>]
    public init(name: String, type: String, sites: [ImportSite], groups: [ImportGroup<ImportTalkgroup>]) {
        self.name = name; self.type = type; self.sites = sites; self.groups = groups
    }
}

// MARK: Builder

/// Creates new favorites records. When `templates` contains an existing record of
/// the same type (e.g. one written by Sentinel), its settings columns are cloned so
/// new records match whatever layout the scanner's firmware uses; otherwise the
/// built-in defaults below are used.
public struct HPEBuilder {
    public var nextId: Int
    public var templates: [String: HPERecord]

    public init(nextId: Int, templates: [String: HPERecord] = [:]) {
        self.nextId = max(1, nextId)
        self.templates = templates
    }

    /// Own id key, then parent id key.
    static let idKeys: [String: [String]] = [
        RecordType.conventional: ["AgencyId"],
        RecordType.cGroup: ["CGroupId", "AgencyId"],
        RecordType.cFreq: ["CFreqId", "CGroupId"],
        RecordType.trunk: ["TrunkId"],
        RecordType.site: ["SiteId", "TrunkId"],
        RecordType.tFreq: ["TFreqId", "SiteId"],
        RecordType.tGroup: ["TGroupId", "TrunkId"],
        RecordType.tgid: ["Tid", "TGroupId"],
    ]

    /// Default non-id columns. Index 0 is the name column, index 1 is Avoid.
    static let defaults: [String: [String]] = [
        RecordType.conventional: ["", "Off", "", "Conventional", "Off", "Off", "0", "Off", "Off", "Normal", "Off"],
        RecordType.cGroup: ["", "Off", "0.000000", "0.000000", "0.0", "Circle", "Off", "Global"],
        RecordType.cFreq: ["", "Off", "0", "AUTO", "", "21", "Off", "2", "0", "Off", "Auto", "Off", "On", "Off", "Off"],
        RecordType.trunk: ["", "Off", "", "P25Standard", "Off", "Off", "Auto", "Ignore", "Srch", "Off", "Off", "0", "Off", "Off", "Analog", "Off", "Off", "On", ""],
        RecordType.site: ["", "Off", "0.000000", "0.000000", "0.0", "AUTO", "Standard", "Eot", "Circle", "Off", "400", "8", "Off", "Srch", "Global"],
        RecordType.tFreq: ["", "Off", "0", "0", "Srch"],
        RecordType.tGroup: ["", "Off", "0.000000", "0.000000", "0.0", "Circle", "Off"],
        RecordType.tgid: ["", "Off", "0", "ALL", "21", "2", "0", "Off", "Auto", "Off", "On", "Off", "Off", "Any"],
    ]

    public static func ownId(of record: HPERecord) -> Int? {
        guard let key = idKeys[record.type]?.first else { return nil }
        return record.idValue(key)
    }

    mutating func allocateId() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    /// `values` are keyed by column offset relative to the name column.
    public mutating func make(_ type: String, parent: HPERecord? = nil, values: [Int: String]) -> HPERecord {
        let keys = HPEBuilder.idKeys[type] ?? []
        var idFields: [String]
        var body: [String]
        if let template = templates[type] {
            let n = template.idFieldCount
            idFields = Array(template.fields[0 ..< n])
            body = Array(template.fields[n...])
        } else {
            idFields = keys.map { "\($0)=0" }
            body = HPEBuilder.defaults[type] ?? ["", "Off"]
        }
        for (offset, value) in values {
            while body.count <= offset { body.append("") }
            body[offset] = value
        }
        var record = HPERecord(type: type, fields: idFields + body)
        // Scanner-written files leave id columns blank; keep new records the same.
        if !idFields.isEmpty, idFields.allSatisfy(\.isEmpty) { return record }
        if let own = keys.first { record.setIdValue(own, allocateId()) }
        if keys.count > 1, let parent, let parentId = HPEBuilder.ownId(of: parent) {
            record.setIdValue(keys[1], parentId)
        }
        return record
    }

    // MARK: Single records

    public mutating func conventionalSystem(name: String) -> HPERecord {
        make(RecordType.conventional, values: [0: name, 1: "Off", 3: "Conventional"])
    }

    public mutating func trunkSystem(name: String, type: String) -> HPERecord {
        make(RecordType.trunk, values: [0: name, 1: "Off", 3: type])
    }

    public mutating func department(name: String, in system: HPERecord, location: ImportLocation? = nil) -> HPERecord {
        let type = system.type == RecordType.trunk ? RecordType.tGroup : RecordType.cGroup
        var values: [Int: String] = [0: name, 1: "Off"]
        if let location { values.merge(Self.locationValues(location)) { $1 } }
        return make(type, parent: system, values: values)
    }

    public mutating func site(name: String, in system: HPERecord, location: ImportLocation? = nil) -> HPERecord {
        var values: [Int: String] = [0: name, 1: "Off"]
        if let location { values.merge(Self.locationValues(location)) { $1 } }
        return make(RecordType.site, parent: system, values: values)
    }

    public mutating func channel(_ c: ImportChannel, in group: HPERecord) -> HPERecord {
        make(RecordType.cFreq, parent: group, values: [
            0: c.name, 1: "Off", 2: String(c.frequencyHz), 3: c.modulation, 4: c.audioOption, 5: String(c.serviceType),
        ])
    }

    public mutating func talkgroup(_ t: ImportTalkgroup, in group: HPERecord) -> HPERecord {
        make(RecordType.tgid, parent: group, values: [
            0: t.name, 1: t.avoided ? "On" : "Off", 2: t.tgid, 3: t.audioType, 4: String(t.serviceType),
        ])
    }

    public mutating func siteFrequency(hz: Int, lcn: Int, in site: HPERecord) -> HPERecord {
        make(RecordType.tFreq, parent: site, values: [0: "", 1: "Off", 2: String(hz), 3: String(lcn)])
    }

    static func locationValues(_ l: ImportLocation) -> [Int: String] {
        [
            2: String(format: "%.6f", l.latitude),
            3: String(format: "%.6f", l.longitude),
            4: String(format: "%.1f", l.rangeMiles),
        ]
    }

    // MARK: Whole systems

    public mutating func build(_ conventional: ImportConventional) -> FavSystem {
        let sys = conventionalSystem(name: conventional.name)
        var system = FavSystem(record: sys)
        for group in conventional.groups {
            let dept = department(name: group.name, in: sys, location: group.location)
            system.departments.append(FavDepartment(record: dept, channels: group.items.map { channel($0, in: dept) }))
        }
        return system
    }

    public mutating func build(_ trunk: ImportTrunk) -> FavSystem {
        let sys = trunkSystem(name: trunk.name, type: trunk.type)
        var system = FavSystem(record: sys)
        for s in trunk.sites {
            let siteRecord = site(name: s.name, in: sys, location: s.location)
            let freqs = s.frequencies.map { siteFrequency(hz: $0.hz, lcn: $0.lcn, in: siteRecord) }
            system.sites.append(FavSite(record: siteRecord, frequencies: freqs))
        }
        for group in trunk.groups {
            let dept = department(name: group.name, in: sys, location: group.location)
            system.departments.append(FavDepartment(record: dept, channels: group.items.map { talkgroup($0, in: dept) }))
        }
        return system
    }
}
