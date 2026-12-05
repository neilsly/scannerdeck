import Foundation

/// `favorites_lists/f_list.cfg` — the index of favorites lists on the SD card.
public struct FListConfig: Sendable {
    public var header: [HPERecord] = []
    public var entries: [HPERecord] = []
    public var trailer: [HPERecord] = []
    public var format = TextFormat()

    public init(header: [HPERecord] = FavoritesListDocument.defaultHeader, entries: [HPERecord] = [], trailer: [HPERecord] = [], format: TextFormat = TextFormat()) {
        self.header = header
        self.entries = entries
        self.trailer = trailer
        self.format = format
    }

    public static func parse(_ text: String, format: TextFormat = TextFormat()) -> FListConfig {
        var config = FListConfig(header: [], format: format)
        for line in TextFile.lines(of: text) {
            guard let record = HPERecord(line: line) else { continue }
            if record.type == RecordType.fList {
                config.entries.append(record)
            } else if config.entries.isEmpty {
                config.header.append(record)
            } else {
                config.trailer.append(record)
            }
        }
        return config
    }

    public func serialized() -> Data {
        TextFile.encode(lines: (header + entries + trailer).map(\.line), format: format)
    }

    public static func isListFilename(_ s: String) -> Bool {
        s.range(of: #"^f_\d+\.hp[de]$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Creates a new `F-List` entry, cloning settings columns from `template` when available.
    public static func makeEntry(name: String, filename: String, template: HPERecord?) -> HPERecord {
        var fields = template?.fields ?? ["", "", "Off", "On", "Off", "Off"] + Array(repeating: "Off", count: 10)
        let fileIndex = fields.firstIndex(where: isListFilename) ?? 1
        fields[0] = name
        while fields.count <= fileIndex { fields.append("") }
        fields[fileIndex] = filename
        return HPERecord(type: RecordType.fList, fields: fields)
    }
}

public extension HPERecord {
    /// Display name of an `F-List` entry.
    var listName: String {
        get { self[safe: 0] }
        set { self[safe: 0] = newValue }
    }

    /// File name (`f_000001.hpe`) of an `F-List` entry.
    var listFilename: String {
        fields.first(where: FListConfig.isListFilename) ?? self[safe: 1]
    }
}
