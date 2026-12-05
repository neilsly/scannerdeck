import Foundation

/// 64-bit FNV-1a, used for clip ids and asset ETags.
public enum FNV1a {
    public static func hash64(_ data: some Sequence<UInt8>) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in data {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        return h
    }

    public static func hex64(_ data: some Sequence<UInt8>) -> String {
        let s = String(hash64(data), radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }
}

/// Opaque clip identifiers, so no path from a web client ever reaches the filesystem.
public enum ClipID {
    /// FNV-1a-64 of the path relative to the clips root, as 16 lowercase hex characters.
    public static func make(relativePath: String) -> String {
        FNV1a.hex64(Array(relativePath.utf8))
    }

    /// `^[0-9a-f]{16}$`
    public static func isValid(_ id: String) -> Bool {
        id.utf8.count == 16 && id.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }
}

/// Maps clip ids to the clip files known to the app. Only files in the index can be served.
public struct ClipCatalog: Sendable {
    public let root: URL
    private let byID: [String: URL]

    public init(index: [String: [URL]], root: URL) {
        self.root = root
        var map: [String: URL] = [:]
        for urls in index.values {
            for url in urls { map[Self.id(for: url, root: root)] = url }
        }
        byID = map
    }

    public var count: Int { byID.count }

    public func url(for id: String) -> URL? {
        guard ClipID.isValid(id) else { return nil }
        return byID[id]
    }

    public func id(for url: URL) -> String { Self.id(for: url, root: root) }

    public static func relativePath(of url: URL, root: URL) -> String {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    public static func id(for url: URL, root: URL) -> String {
        ClipID.make(relativePath: relativePath(of: url, root: root))
    }
}
