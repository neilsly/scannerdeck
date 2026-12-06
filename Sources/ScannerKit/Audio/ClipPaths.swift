import Foundation

/// Where recorded clips live: `<clipsRoot>/<safe system>/<safe site>/<tgid>/<file>.wav`.
/// Shared by `ActivityStore` (Discovery clips copied off the card) and `CallClipRecorder`
/// (live clips), so both trees line up and the clip index understands both.
public enum ClipPaths {
    /// A system/site name made safe as one path component: `/` and `:` become `-`, and an
    /// empty name becomes `_`.
    public static func safeName(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty ? "_" : cleaned
    }

    /// `<clipsRoot>/<safe system>[/<safe site>]`
    public static func directory(clipsRoot: URL, system: String, site: String?) -> URL {
        var dir = clipsRoot.appendingPathComponent(safeName(system), isDirectory: true)
        if let site { dir.appendPathComponent(safeName(site), isDirectory: true) }
        return dir
    }

    /// `<clipsRoot>/<safe system>/<safe site>/<safe tgid>`
    public static func talkgroupDirectory(clipsRoot: URL, system: String, site: String, tgid: String) -> URL {
        directory(clipsRoot: clipsRoot, system: system, site: site)
            .appendingPathComponent(safeName(tgid), isDirectory: true)
    }

    /// `LIVE_SS-MM-HH_DD-MM-YYYY.wav` (or `..._2.wav`, `..._3.wav` for `collision` 2, 3, …),
    /// the same time shape as SDS100 clip names, so `DiscoveryLog.clipTime` reads it.
    public static func liveClipFileName(start: Date, timeZone: TimeZone = .current, collision: Int = 1) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.second, .minute, .hour, .day, .month, .year], from: start)
        func two(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        let stamp = "\(two(c.second))-\(two(c.minute))-\(two(c.hour))_\(two(c.day))-\(two(c.month))-\(String(format: "%04d", c.year ?? 0))"
        return "LIVE_\(stamp)" + (collision > 1 ? "_\(collision)" : "") + ".wav"
    }

    /// The URL for a new live clip, adding `_2`, `_3`, … while `fileExists` says the name is taken.
    public static func liveClipURL(clipsRoot: URL, system: String, site: String, tgid: String, start: Date,
                                   timeZone: TimeZone = .current,
                                   fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let dir = talkgroupDirectory(clipsRoot: clipsRoot, system: system, site: site, tgid: tgid)
        var n = 1
        while true {
            let url = dir.appendingPathComponent(liveClipFileName(start: start, timeZone: timeZone, collision: n))
            if !fileExists(url) { return url }
            n += 1
        }
    }
}
