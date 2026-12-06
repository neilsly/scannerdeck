import Foundation

/// One call logged by the scanner's built-in Discovery mode (a `Detail_T_Log` line).
public struct DiscoveryCall: Hashable, Sendable {
    public var time: Date
    public var tgid: String
    public var encrypted: Bool
    /// Seconds counted toward the per-talkgroup record limit. 0 once that limit is used
    /// up, so this is *not* the call length.
    public var recordedSeconds: Int
    /// Empty when the scanner logged `0` (unknown).
    public var unitID: String
}

/// Per-talkgroup totals from `summary.log` (`Summary_T_Log`). A partly encrypted talkgroup
/// has two entries: one clear, one encrypted.
public struct DiscoveryTalkgroupSummary: Hashable, Sendable {
    public var tgid: String
    public var encrypted: Bool
    public var calls: Int
    /// Name from the scanner's favorites, when the TGID is already programmed.
    public var name: String
}

/// One run of the SDS100/SDS200 Discovery mode, read from
/// `BCDx36HP/discovery/Trunk/<run>/` on the SD card.
public struct DiscoveryRun: Identifiable, Hashable, Sendable {
    public var folder: URL
    /// Folder name, e.g. `A_RUN0001`.
    public var runName: String
    public var system: String
    public var site: String
    public var systemType: String
    /// Seconds of audio the scanner records per talkgroup.
    public var recordLimit: Int
    public var calls: [DiscoveryCall]
    public var summary: [DiscoveryTalkgroupSummary]
    /// Recorded audio clips by TGID, oldest first.
    public var clips: [String: [URL]]

    /// Stable identity used to avoid importing the same run twice. Run folders get reused
    /// on the card, so the first call's time is part of it.
    public var key: String {
        let first = calls.first.map { String(Int($0.time.timeIntervalSince1970)) } ?? "empty"
        return "\(runName)|\(system)|\(site)|\(first)"
    }

    public var id: String { key }
    public var start: Date? { calls.first?.time }
    public var end: Date? { calls.last?.time }

    public var talkgroups: Set<String> { Set(calls.map(\.tgid)) }

    /// TGIDs heard only encrypted, only clear, or both (partly encrypted).
    public var encryptedOnly: Set<String> { talkgroups.subtracting(clearTalkgroups) }
    public var clearTalkgroups: Set<String> { Set(calls.filter { !$0.encrypted }.map(\.tgid)) }
    public var partlyEncrypted: Set<String> {
        clearTalkgroups.intersection(Set(calls.filter(\.encrypted).map(\.tgid)))
    }

    /// Calls per clock hour, in time order.
    public func callsPerHour(calendar: Calendar = .current) -> [(hour: Date, count: Int)] {
        var counts: [Date: Int] = [:]
        for c in calls {
            if let h = calendar.dateInterval(of: .hour, for: c.time)?.start { counts[h, default: 0] += 1 }
        }
        return counts.keys.sorted().map { ($0, counts[$0]!) }
    }

    /// Converts the run into activity history records.
    ///
    /// Discovery doesn't log call length. A call's `recordedSeconds` is used when the
    /// scanner was still counting; otherwise the talkgroup's typical counted length in this
    /// run (median), else `fallbackSeconds`. Airtime from imported runs is an estimate.
    public func callRecords(fallbackSeconds: Int = 3) -> [CallRecord] {
        var typical: [String: Int] = [:]
        for tgid in talkgroups {
            let counted = calls.filter { $0.tgid == tgid && $0.recordedSeconds > 0 }.map(\.recordedSeconds).sorted()
            if !counted.isEmpty { typical[tgid] = counted[counted.count / 2] }
        }
        var names: [String: String] = [:]
        for s in summary where !s.name.isEmpty { names[s.tgid] = s.name }
        let source = "discovery:\(key)"
        return calls.map { c in
            let secs = c.recordedSeconds > 0 ? c.recordedSeconds : (typical[c.tgid] ?? fallbackSeconds)
            var r = CallRecord(start: c.time, end: c.time.addingTimeInterval(TimeInterval(secs)), system: system, site: site,
                               tgid: c.tgid, name: names[c.tgid] ?? "", unitID: c.unitID)
            r.source = source
            r.encrypted = c.encrypted
            return r
        }
    }
}

public enum DiscoveryLogError: LocalizedError {
    case missingFiles(URL)
    case noRunInfo(URL)

    public var errorDescription: String? {
        switch self {
        case let .missingFiles(url): return "\(url.lastPathComponent) has no summary.log/detail.log."
        case let .noRunInfo(url): return "\(url.lastPathComponent)/summary.log has no RunInfo_T line."
        }
    }
}

public enum DiscoveryLog {
    /// `BCDx36HP` folders on mounted scanner SD cards.
    public static func mountedCardRoots() -> [URL] {
        FavoritesFolder.mountedCards().map { $0.deletingLastPathComponent() }
    }

    /// Trunk Discovery run folders on a card (`<root>/discovery/Trunk/*` with a summary or detail log).
    public static func trunkRunFolders(in root: URL) -> [URL] {
        runFolders(root.appendingPathComponent("discovery/Trunk"))
    }

    /// Conventional Discovery runs aren't supported yet; this only counts them.
    public static func conventionalRunFolders(in root: URL) -> [URL] {
        runFolders(root.appendingPathComponent("discovery/Conventional"))
    }

    private static func runFolders(_ dir: URL) -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return items.filter { url in
            fm.fileExists(atPath: url.appendingPathComponent("summary.log").path)
                || fm.fileExists(atPath: url.appendingPathComponent("detail.log").path)
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Reads a Trunk Discovery run folder.
    public static func load(_ folder: URL, timeZone: TimeZone = .current) throws -> DiscoveryRun {
        let summaryText = read(folder.appendingPathComponent("summary.log"))
        let detailText = read(folder.appendingPathComponent("detail.log"))
        guard summaryText != nil || detailText != nil else { throw DiscoveryLogError.missingFiles(folder) }
        var run = try parse(summary: summaryText ?? "", detail: detailText ?? "", folder: folder, timeZone: timeZone)
        run.clips = clips(in: folder, timeZone: timeZone)
        return run
    }

    /// Parses the two log files. `folder` is only used for naming.
    public static func parse(summary: String, detail: String, folder: URL, timeZone: TimeZone = .current) throws -> DiscoveryRun {
        var run = DiscoveryRun(folder: folder, runName: folder.lastPathComponent, system: "", site: "", systemType: "",
                               recordLimit: 0, calls: [], summary: [], clips: [:])
        var haveInfo = false
        for f in lines(summary) {
            switch f[0] {
            case "RunInfo_T":
                // lat, lon, version, ?, All, On, recordLimit, list, system, -, type, -, site, ...
                run.recordLimit = Int(field(f, 7)) ?? 0
                run.system = field(f, 9)
                run.systemType = field(f, 11)
                run.site = field(f, 13)
                haveInfo = true
            case "Summary_T_Log":
                run.summary.append(DiscoveryTalkgroupSummary(
                    tgid: CallRecord.normalize(tgid: field(f, 1)), encrypted: field(f, 2) == "ENCRYPTED",
                    calls: Int(field(f, 4)) ?? 0, name: field(f, 5)))
            default: break
            }
        }
        guard haveInfo else { throw DiscoveryLogError.noRunInfo(folder) }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM/dd/yyyy HH:mm:ss"
        for f in lines(detail) where f[0] == "Detail_T_Log" {
            guard let time = formatter.date(from: field(f, 1)) else { continue }
            let tgid = CallRecord.normalize(tgid: field(f, 2))
            guard CallRecord.isTalkgroupID(tgid) else { continue }
            let unit = field(f, 5)
            run.calls.append(DiscoveryCall(time: time, tgid: tgid, encrypted: field(f, 3) == "ENCRYPTED",
                                           recordedSeconds: Int(field(f, 4)) ?? 0,
                                           unitID: unit == "0" ? "" : unit))
        }
        run.calls.sort { $0.time < $1.time }
        return run
    }

    /// Audio clips: `<TGID>_<x>/SS-MM-HH_DD-MM-YYYY.wav`, grouped by TGID and sorted by time.
    public static func clips(in folder: URL, timeZone: TimeZone = .current) -> [String: [URL]] {
        let fm = FileManager.default
        var out: [String: [URL]] = [:]
        for dir in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let tgid = String(dir.lastPathComponent.prefix { $0.isNumber })
            guard !tgid.isEmpty, dir.lastPathComponent.dropFirst(tgid.count).hasPrefix("_") else { continue }
            let wavs = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "wav" }
            guard !wavs.isEmpty else { continue }
            out[tgid, default: []] += wavs
        }
        for key in out.keys {
            out[key]!.sort { (clipTime($0, timeZone: timeZone) ?? .distantPast) < (clipTime($1, timeZone: timeZone) ?? .distantPast) }
        }
        return out
    }

    /// Time from a clip filename such as `56-19-01_04-12-2026.wav` (seconds-minutes-hours_day-month-year).
    /// A trailing collision suffix (`LIVE_56-19-01_04-12-2026_2.wav`) is ignored.
    public static func clipTime(_ url: URL, timeZone: TimeZone = .current) -> Date? {
        var parts = url.deletingPathExtension().lastPathComponent.split(whereSeparator: { $0 == "-" || $0 == "_" }).compactMap { Int($0) }
        if parts.count == 7, parts[5] >= 1000 { parts.removeLast() } // year, then a collision number
        guard parts.count == 6 else { return nil }
        var c = DateComponents()
        c.second = parts[0]; c.minute = parts[1]; c.hour = parts[2]
        c.day = parts[3]; c.month = parts[4]; c.year = parts[5]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.date(from: c)
    }

    /// The Discovery run a copied clip came from, e.g. `A_RUN0002` for
    /// `A_RUN0002_08-18-08_05-12-2026.wav`; empty when the name has no run prefix.
    public static func clipRunName(_ url: URL) -> String {
        let file = url.deletingPathExtension().lastPathComponent
        return file.range(of: "_RUN").map { r in
            String(file[..<r.upperBound]) + String(file[r.upperBound...].prefix { $0.isNumber })
        } ?? ""
    }

    private static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func lines(_ text: String) -> [[String]] {
        text.split(whereSeparator: \.isNewline).map { $0.components(separatedBy: "\t") }.filter { !$0.isEmpty }
    }

    private static func field(_ f: [String], _ i: Int) -> String {
        i < f.count ? f[i].trimmingCharacters(in: .whitespaces) : ""
    }
}
