import Foundation
import ScannerKit

/// Finds a clip's file on disk from its web id. Ids are FNV-1a hashes of the path relative to
/// the clips folder (`ClipCatalog`), so the folder is walked once and re-walked when an id is
/// missing (new recordings). Read-only: never creates or changes anything.
public actor ClipLocator {
    public let root: URL
    private var byID: [String: URL] = [:]
    private var lastScan: Date?

    public init(root: URL) { self.root = root }

    /// `SCANNERDECK_CLIPS_DIR`, else `~/Library/Application Support/ScannerDeck/clips` (as the app's `ActivityStore`).
    public static func defaultRoot(environment env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = env["SCANNERDECK_CLIPS_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("ScannerDeck/clips", isDirectory: true)
    }

    public func url(for id: String) -> URL? {
        let id = id.lowercased()
        guard ClipID.isValid(id) else { return nil }
        if let url = byID[id], FileManager.default.fileExists(atPath: url.path) { return url }
        // Re-walk at most every 2 s, so a batch of lookups for missing ids doesn't walk repeatedly.
        if let lastScan, Date().timeIntervalSince(lastScan) < 2 { return byID[id] }
        scan()
        return byID[id]
    }

    private func scan() {
        lastScan = Date()
        var map: [String: URL] = [:]
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { byID = [:]; return }
        for case let url as URL in e where url.pathExtension.lowercased() == "wav" {
            map[ClipCatalog.id(for: url, root: root)] = url
        }
        byID = map
    }
}
