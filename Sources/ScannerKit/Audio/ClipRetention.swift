import Foundation

/// Retention for live call recordings: deletes `LIVE_….wav` clips older than a maximum age,
/// then the oldest ones until the live clips fit under a maximum total size.
///
/// Only files whose names match `ClipPaths.liveClipFileName` (`LIVE_SS-MM-HH_DD-MM-YYYY[_n].wav`)
/// are ever considered. Discovery clips imported from the SD card share the same tree but are
/// never counted or deleted. A deleted clip's transcript sidecar (`ClipTranscript.sidecarURL`)
/// is deleted with it.
///
/// **Age** is the file's modification date: when the recorder last wrote to it, i.e. when the
/// call ended. The time in the name is local wall-clock time with no zone, so it is ambiguous
/// around DST changes and wrong after a time-zone change; the modification date is absolute
/// and comes with the size from the same `lstat`.
///
/// **Safety**: the tree is walked with `lstat` (`attributesOfItem`), never descending into or
/// deleting symbolic links, so nothing outside `root` can be reached; only regular files are
/// deleted. Files modified within `protectRecent` (a clip still being written, or one that
/// just finished) are counted but never deleted. Folders are removed only when a deletion
/// here emptied them (with `rmdir`, which refuses non-empty folders), walking up to, but never
/// including, `root`.
public enum ClipRetention {
    public struct Policy: Equatable, Sendable {
        /// Delete clips older than this many days; nil keeps them forever.
        public var maxAgeDays: Int?
        /// Keep the live clips' total size at or under this many bytes; nil = no limit.
        public var maxBytes: Int64?

        public init(maxAgeDays: Int? = nil, maxBytes: Int64? = nil) {
            self.maxAgeDays = maxAgeDays
            self.maxBytes = maxBytes
        }

        /// Keep everything.
        public static let unlimited = Policy()
        public var isUnlimited: Bool { maxAgeDays == nil && maxBytes == nil }
    }

    /// One live clip on disk.
    public struct Clip: Equatable, Sendable {
        public var url: URL
        public var bytes: Int64
        public var modified: Date

        public init(url: URL, bytes: Int64, modified: Date) {
            self.url = url
            self.bytes = bytes
            self.modified = modified
        }
    }

    /// Live clips: how many and their total size.
    public struct Usage: Equatable, Sendable {
        public var count: Int
        public var bytes: Int64

        public init(count: Int = 0, bytes: Int64 = 0) {
            self.count = count
            self.bytes = bytes
        }
    }

    public struct Result: Equatable, Sendable {
        /// Clips deleted, oldest first.
        public var deleted: [URL] = []
        public var deletedBytes: Int64 = 0
        /// Live clips left afterwards.
        public var usage = Usage()
        /// Folders removed because they were left empty.
        public var removedDirectories: [URL] = []
        /// Clips that should have been deleted but couldn't be.
        public var failed: [URL] = []

        public init() {}
    }

    /// Default protection for clips being written: newer than the longest clip (5 min).
    public static let defaultProtectRecent: TimeInterval = 600
    /// How deep the tree is walked (`system/site/tgid/file` is 4).
    static let maxDepth = 6

    /// Whether `name` is a live recording's file name (see `ClipPaths.liveClipFileName`).
    public static func isLiveClipName(_ name: String) -> Bool {
        // LIVE_SS-MM-HH_DD-MM-YYYY[_n].wav
        guard name.hasPrefix("LIVE_"), name.hasSuffix(".wav") else { return false }
        let stem = Array(name.dropFirst(5).dropLast(4))
        let shape = Array("00-00-00_00-00-0000")
        guard stem.count >= shape.count else { return false }
        for (c, s) in zip(stem, shape) {
            if s == "0" ? !c.isASCII || !c.isNumber : c != s { return false }
        }
        let rest = stem.dropFirst(shape.count)
        if rest.isEmpty { return true }
        guard rest.first == "_", rest.count > 1 else { return false }
        return rest.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Every live clip under `root` (regular files only, symlinks never followed).
    public static func scan(root: URL, fileManager fm: FileManager = .default) -> [Clip] {
        var clips: [Clip] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth, let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names {
                let url = dir.appendingPathComponent(name)
                guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let type = attrs[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory {
                    walk(url, depth: depth + 1)
                } else if type == .typeRegular, isLiveClipName(name) {
                    let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    let modified = attrs[.modificationDate] as? Date ?? .distantPast
                    clips.append(Clip(url: url, bytes: bytes, modified: modified))
                }
                // Symbolic links and anything else are ignored.
            }
        }
        walk(root, depth: 1)
        return clips
    }

    /// Live clips' count and size under `root`.
    public static func usage(root: URL, fileManager: FileManager = .default) -> Usage {
        usage(of: scan(root: root, fileManager: fileManager))
    }

    public static func usage(of clips: [Clip]) -> Usage {
        Usage(count: clips.count, bytes: clips.reduce(0) { $0 + $1.bytes })
    }

    /// The clips `policy` deletes (oldest first): those older than `maxAgeDays`, then the
    /// oldest of the rest until the total is at or under `maxBytes`. Clips modified after
    /// `now - protectRecent` are never chosen. Pure: no file access.
    public static func selectForDeletion(_ clips: [Clip], policy: Policy, now: Date,
                                         protectRecent: TimeInterval = defaultProtectRecent) -> [Clip] {
        let sorted = clips.sorted { ($0.modified, $0.url.path) < ($1.modified, $1.url.path) }
        let protectedAfter = now.addingTimeInterval(-max(0, protectRecent))
        var doomed: [Clip] = []
        var keep: [Clip] = []
        let cutoff = policy.maxAgeDays.map { now.addingTimeInterval(-Double(max(0, $0)) * 86400) }
        for c in sorted {
            if let cutoff, c.modified < cutoff, c.modified <= protectedAfter { doomed.append(c) } else { keep.append(c) }
        }
        if let cap = policy.maxBytes {
            var total = keep.reduce(Int64(0)) { $0 + $1.bytes }
            var rest: [Clip] = []
            for c in keep {
                if total > cap, c.modified <= protectedAfter {
                    doomed.append(c)
                    total -= c.bytes
                } else {
                    rest.append(c)
                }
            }
            keep = rest
        }
        return doomed
    }

    /// Applies `policy` to the live clips under `root`: deletes what `selectForDeletion`
    /// chooses and removes folders that become empty. Run it off the main thread.
    public static func apply(root: URL, policy: Policy, now: Date = Date(),
                             protectRecent: TimeInterval = defaultProtectRecent,
                             fileManager fm: FileManager = .default) -> Result {
        let clips = scan(root: root, fileManager: fm)
        var result = Result()
        let doomed = policy.isUnlimited ? [] : selectForDeletion(clips, policy: policy, now: now, protectRecent: protectRecent)
        var deletedPaths = Set<String>()
        var emptied = Set<String>()
        for c in doomed {
            // Check again right before deleting: still a regular file (not swapped for a link).
            guard let attrs = try? fm.attributesOfItem(atPath: c.url.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular
            else { result.failed.append(c.url); continue }
            do {
                try fm.removeItem(at: c.url)
                // Its transcript sidecar (LIVE_x.json) goes with it; only a regular file, never a link.
                let sidecar = ClipTranscript.sidecarURL(for: c.url)
                if let a = try? fm.attributesOfItem(atPath: sidecar.path), (a[.type] as? FileAttributeType) == .typeRegular {
                    try? fm.removeItem(at: sidecar)
                }
                result.deleted.append(c.url)
                result.deletedBytes += c.bytes
                deletedPaths.insert(c.url.path)
                emptied.insert(c.url.deletingLastPathComponent().path)
            } catch {
                result.failed.append(c.url)
            }
        }
        result.usage = usage(of: clips.filter { !deletedPaths.contains($0.url.path) })
        result.removedDirectories = pruneEmptyDirectories(emptied, root: root)
        return result
    }

    /// Removes each folder in `dirs` (and then its parents) while empty, stopping at `root`.
    static func pruneEmptyDirectories(_ dirs: Set<String>, root: URL) -> [URL] {
        let rootPath = root.standardizedFileURL.path
        var removed: [URL] = []
        // Deepest first, so a site folder is tried after its talkgroup folders.
        var pending = dirs.sorted { $0.count > $1.count }
        var tried = Set<String>()
        while !pending.isEmpty {
            let path = pending.removeFirst()
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard std.hasPrefix(rootPath + "/"), std != rootPath, tried.insert(std).inserted else { continue }
            // rmdir only removes an empty folder (and never follows a link).
            guard rmdir(path) == 0 else { continue }
            removed.append(URL(fileURLWithPath: path, isDirectory: true))
            let parent = (path as NSString).deletingLastPathComponent
            pending.append(parent)
            pending.sort { $0.count > $1.count }
        }
        return removed
    }
}
