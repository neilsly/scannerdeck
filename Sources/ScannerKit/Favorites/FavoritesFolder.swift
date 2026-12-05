import Foundation

/// Locating, loading, backing up and saving the `favorites_lists` folder on the SD card.
public enum FavoritesFolder {
    public static let configName = "f_list.cfg"

    /// Accepts the card root, the `BCDx36HP` folder or `favorites_lists` itself.
    public static func favoritesDirectory(for url: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            url,
            url.appendingPathComponent("favorites_lists"),
            url.appendingPathComponent("BCDx36HP/favorites_lists"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent(configName).path) }
            ?? (url.lastPathComponent == "favorites_lists" ? url : nil)
            ?? candidates.dropFirst().first { var dir: ObjCBool = false; return fm.fileExists(atPath: $0.path, isDirectory: &dir) && dir.boolValue }
    }

    /// Mounted volumes that look like an SDS100 / BCDx36HP card (scanner in Mass Storage mode, or a card reader).
    public static func mountedCards() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { volume in
            let dir = volume.appendingPathComponent("BCDx36HP/favorites_lists")
            return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
        }
    }

    public struct Loaded: Sendable {
        public var config: FListConfig
        public var lists: [(entry: HPERecord, document: FavoritesListDocument)]
    }

    public static func load(_ directory: URL) throws -> Loaded {
        let cfgURL = directory.appendingPathComponent(configName)
        var config = FListConfig()
        if FileManager.default.fileExists(atPath: cfgURL.path) {
            let (text, format) = try TextFile.read(cfgURL)
            config = FListConfig.parse(text, format: format)
        }
        var lists: [(HPERecord, FavoritesListDocument)] = []
        for entry in config.entries {
            let url = directory.appendingPathComponent(entry.listFilename)
            if FileManager.default.fileExists(atPath: url.path) {
                let (text, format) = try TextFile.read(url)
                lists.append((entry, FavoritesListDocument.parse(text, format: format)))
            } else {
                lists.append((entry, FavoritesListDocument()))
            }
        }
        return Loaded(config: config, lists: lists)
    }

    /// Copies the whole folder to `~/Library/Application Support/ScannerDeck/Backups/<timestamp>`.
    @discardableResult
    public static func backup(_ directory: URL) throws -> URL {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dest = support.appendingPathComponent("ScannerDeck/Backups/\(stamp)/favorites_lists")
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: directory.path) {
            try fm.copyItem(at: directory, to: dest)
        }
        return dest
    }

    public static func save(directory: URL, config: FListConfig, documents: [String: FavoritesListDocument], removedFiles: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for (filename, doc) in documents {
            try doc.serialized().write(to: directory.appendingPathComponent(filename), options: .atomic)
        }
        try config.serialized().write(to: directory.appendingPathComponent(configName), options: .atomic)
        for filename in removedFiles where documents[filename] == nil {
            try? fm.removeItem(at: directory.appendingPathComponent(filename))
        }
    }

    public static func nextFilename(existing: [String]) -> String {
        // BCDx36HP cards use `.hpd`; follow whatever the existing lists use.
        let used = Set(existing.map { ($0.lowercased() as NSString).deletingPathExtension })
        let ext = existing.contains { $0.lowercased().hasSuffix(".hpe") } ? "hpe" : "hpd"
        var n = 1
        while used.contains(String(format: "f_%06d", n)) { n += 1 }
        return String(format: "f_%06d.%@", n, ext)
    }
}
