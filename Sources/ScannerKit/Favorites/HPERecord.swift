import Foundation

/// One tab-separated line of a Uniden `.hpe` / `.cfg` file, e.g.
/// `C-Freq<TAB>CFreqId=12<TAB>CGroupId=4<TAB>Dispatch<TAB>Off<TAB>154280000<TAB>NFM...`
///
/// Every column is preserved verbatim so files round-trip unchanged. Typed
/// accessors locate columns relative to the leading `XxxId=` reference
/// columns, so they stay correct even if a firmware adds extra id columns.
public struct HPERecord: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var type: String
    public var fields: [String]

    public init(type: String, fields: [String]) {
        self.type = type
        self.fields = fields
    }

    public init?(line: String) {
        var parts = line.components(separatedBy: "\t")
        guard let first = parts.first?.trimmingCharacters(in: .whitespaces), !first.isEmpty else { return nil }
        parts.removeFirst()
        if let last = parts.last, last.hasSuffix("\r") { parts[parts.count - 1] = String(last.dropLast()) }
        type = first
        fields = parts
    }

    public var line: String { ([type] + fields).joined(separator: "\t") }

    public subscript(safe index: Int) -> String {
        get { index >= 0 && index < fields.count ? fields[index] : "" }
        set {
            guard index >= 0 else { return }
            while fields.count <= index { fields.append("") }
            fields[index] = newValue
        }
    }

    // MARK: Id columns

    static func idKey(of field: String) -> String? {
        guard let eq = field.firstIndex(of: "=") else { return nil }
        let key = field[..<eq]
        guard key.count >= 3, key.lowercased().hasSuffix("id"),
              key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        return String(key)
    }

    /// Number of id columns each structural record type carries. Files written by
    /// the scanner / Sentinel leave them blank (`Trunk<TAB><TAB><TAB>Name...`).
    static let positionalIdColumns: [String: Int] = [
        RecordType.conventional: 2, RecordType.trunk: 2, RecordType.site: 2, RecordType.tFreq: 2,
        RecordType.cGroup: 2, RecordType.tGroup: 2, RecordType.cFreq: 2, RecordType.tgid: 2,
    ]

    /// Number of leading id columns: either `XxxId=N` columns, or the type's
    /// blank positional id columns (followed by any extra `XxxId=N` columns).
    public var idFieldCount: Int {
        var count = 0
        if let blanks = HPERecord.positionalIdColumns[type], fields.count > blanks,
           fields.prefix(blanks).allSatisfy(\.isEmpty) {
            count = blanks
        }
        for field in fields.dropFirst(count) {
            guard HPERecord.idKey(of: field) != nil else { break }
            count += 1
        }
        return count
    }

    public func idValue(_ key: String) -> Int? {
        for field in fields.prefix(idFieldCount) where HPERecord.idKey(of: field) == key {
            return Int(field.dropFirst(key.count + 1))
        }
        return nil
    }

    public mutating func setIdValue(_ key: String, _ value: Int) {
        let n = idFieldCount
        for i in 0 ..< n where HPERecord.idKey(of: fields[i]) == key {
            fields[i] = "\(key)=\(value)"
            return
        }
        fields.insert("\(key)=\(value)", at: n)
    }

    /// All numeric ids referenced by this record (used to allocate fresh ids).
    public var allIdValues: [Int] {
        fields.prefix(idFieldCount).compactMap { field in
            guard let key = HPERecord.idKey(of: field) else { return nil }
            return Int(field.dropFirst(key.count + 1))
        }
    }

    // MARK: Common columns (relative to first non-id column)

    public var nameIndex: Int { idFieldCount }

    public var name: String {
        get { self[safe: nameIndex] }
        set { self[safe: nameIndex] = newValue }
    }

    public var avoided: Bool {
        get { self[safe: nameIndex + 1].caseInsensitiveCompare("On") == .orderedSame }
        set { self[safe: nameIndex + 1] = newValue ? "On" : "Off" }
    }

    /// Frequency column for `C-Freq` and `T-Freq` records (stored in Hz).
    public var frequencyHz: Int {
        get { Int(self[safe: nameIndex + 2]) ?? 0 }
        set { self[safe: nameIndex + 2] = String(newValue) }
    }

    public var frequencyMHz: Double {
        get { Double(frequencyHz) / 1_000_000 }
        set { frequencyHz = Int((newValue * 1_000_000).rounded()) }
    }

    /// `C-Freq` modulation (AUTO, AM, FM, NFM, ...).
    public var modulation: String {
        get { self[safe: nameIndex + 3] }
        set { self[safe: nameIndex + 3] = newValue }
    }

    /// `C-Freq` audio option, e.g. `TONE=C156.7`, `TONE=D023`, `NAC=293`.
    public var audioOption: String {
        get { self[safe: nameIndex + 4] }
        set { self[safe: nameIndex + 4] = newValue }
    }

    /// `T-Freq` logical channel number.
    public var lcn: String {
        get { self[safe: nameIndex + 3] }
        set { self[safe: nameIndex + 3] = newValue }
    }

    /// `TGID` talkgroup value.
    public var tgid: String {
        get { self[safe: nameIndex + 2] }
        set { self[safe: nameIndex + 2] = newValue }
    }

    /// `TGID` audio type (ALL, ANALOG, DIGITAL).
    public var tgidAudioType: String {
        get { self[safe: nameIndex + 3] }
        set { self[safe: nameIndex + 3] = newValue }
    }

    /// Service type ("Func Tag") for `C-Freq` and `TGID` records.
    public var serviceType: Int {
        get { Int(self[safe: funcTagIndex]) ?? 0 }
        set { self[safe: funcTagIndex] = String(newValue) }
    }

    private var funcTagIndex: Int { type == "TGID" ? nameIndex + 4 : nameIndex + 5 }

    /// `Trunk` system type (P25Standard, Motorola, Edacs, ...); `Conventional` for conventional.
    public var systemType: String {
        get { self[safe: nameIndex + 3] }
        set { self[safe: nameIndex + 3] = newValue }
    }

    /// Location columns for `C-Group`, `T-Group` and `Site`.
    public var latitude: String {
        get { self[safe: nameIndex + 2] }
        set { self[safe: nameIndex + 2] = newValue }
    }

    public var longitude: String {
        get { self[safe: nameIndex + 3] }
        set { self[safe: nameIndex + 3] = newValue }
    }

    public var range: String {
        get { self[safe: nameIndex + 4] }
        set { self[safe: nameIndex + 4] = newValue }
    }
}

public enum RecordType {
    public static let conventional = "Conventional"
    public static let trunk = "Trunk"
    public static let site = "Site"
    public static let tFreq = "T-Freq"
    public static let cGroup = "C-Group"
    public static let tGroup = "T-Group"
    public static let cFreq = "C-Freq"
    public static let tgid = "TGID"
    public static let fList = "F-List"
}

/// Uniden service types (aka function tags) used by the HomePatrol database.
public enum ServiceType {
    public static let all: [(id: Int, name: String)] = [
        (1, "Multi-Dispatch"), (2, "Law Dispatch"), (3, "Fire Dispatch"), (4, "EMS Dispatch"),
        (6, "Multi-Tac"), (7, "Law Tac"), (8, "Fire-Tac"), (9, "EMS-Tac"), (11, "Interop"),
        (12, "Hospital"), (13, "Ham"), (14, "Public Works"), (15, "Aircraft"), (16, "Federal"),
        (17, "Business"), (20, "Railroad"), (21, "Other"), (22, "Multi-Talk"), (23, "Law Talk"),
        (24, "Fire-Talk"), (25, "EMS-Talk"), (26, "Transportation"), (29, "Emergency Ops"),
        (30, "Military"), (31, "Media"), (32, "Schools"), (33, "Security"), (34, "Utilities"),
        (37, "Corrections"),
    ]

    public static let other = 21

    public static func name(for id: Int) -> String {
        all.first { $0.id == id }?.name ?? (id == 0 ? "—" : "Custom \(id)")
    }
}
