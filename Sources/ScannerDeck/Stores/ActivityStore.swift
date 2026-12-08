import Foundation
import ScannerKit

/// Persistent call history and per-site talkgroup activity (backlog #1).
@MainActor
final class ActivityStore: ObservableObject {
    private static let recordingKey = "activity.recording"
    private static let rrMatchKey = "activity.rrSystemIDs"

    @Published private(set) var calls: [CallRecord] = []
    @Published private(set) var summaries: [TalkgroupActivity] = []
    @Published var recording: Bool = UserDefaults.standard.object(forKey: ActivityStore.recordingKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(recording, forKey: Self.recordingKey) }
    }

    /// Scanner system name → RadioReference system id used to fill in names and encryption.
    @Published private(set) var rrSystemIDs: [String: Int] =
        UserDefaults.standard.dictionary(forKey: ActivityStore.rrMatchKey) as? [String: Int] ?? [:]
    @Published private(set) var catalogs: [Int: RRTrunkCatalog] = [:]
    /// Talkgroup names per RadioReference system, cached on disk (`rr-talkgroups/<id>.json`)
    /// so ID Search hits get names at once, even offline.
    @Published private(set) var nameTables: [Int: RRTalkgroupNames] = [:]
    private let namesDirectory: URL?
    /// Systems whose names are being fetched, and when a fetch last failed (retry after 10 min).
    private var prefetching: Set<String> = []
    private var prefetchFailedAt: [String: Date] = [:]
    @Published private(set) var busy: String?
    @Published var errorMessage: String?

    /// Discovery runs found on the mounted SD card that haven't been imported yet (backlog #4).
    @Published private(set) var pendingRuns: [DiscoveryRun] = []
    /// Conventional Discovery runs on the card (not supported yet).
    @Published private(set) var conventionalRunCount = 0
    /// Recorded clips copied off the card, by `system|site|tgid`.
    @Published private(set) var clipIndex: [String: [URL]] = [:]

    private let file: ActivityLogFile?
    /// `~/Library/Application Support/ScannerDeck/clips`, where imported clips are copied.
    let clipsRoot: URL?
    private var resummarize: Task<Void, Never>?
    /// Safe folder names → real system/site names of live clips added this session.
    private var liveClipNames: [String: (String, String)] = [:]

    init() {
        let url = try? ActivityLogFile.defaultURL()
        file = url.map(ActivityLogFile.init)
        clipsRoot = url?.deletingLastPathComponent().appendingPathComponent("clips", isDirectory: true)
        namesDirectory = url?.deletingLastPathComponent().appendingPathComponent("rr-talkgroups", isDirectory: true)
        nameTables = namesDirectory.map(RRTalkgroupNames.loadAll(from:)) ?? [:]
        let loaded = file?.load() ?? []
        // Older builds logged the control channel's "TGID ---" placeholder as calls.
        calls = loaded.filter(\.hasTalkgroup)
        if calls.count != loaded.count { try? file?.rewrite(calls) }
        summaries = ActivityAnalyzer.summarize(calls)
        rebuildClipIndex()
    }

    // MARK: Recording

    func record(_ call: CallRecord) {
        guard recording, call.hasTalkgroup else { return }
        calls.append(call)
        do { try file?.append([call]) } catch { errorMessage = "Couldn't save activity history: \(error.localizedDescription)" }
        scheduleSummary()
    }

    private func scheduleSummary() {
        resummarize?.cancel()
        resummarize = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.summaries = ActivityAnalyzer.summarize(self.calls)
        }
    }

    func clear(system: String, site: String?) {
        calls.removeAll { $0.system == system && (site == nil || $0.site == site) }
        do { try file?.rewrite(calls) } catch { errorMessage = error.localizedDescription }
        summaries = ActivityAnalyzer.summarize(calls)
        if let dir = clipDirectory(system: system, site: site) { try? FileManager.default.removeItem(at: dir) }
        rebuildClipIndex()
    }

    // MARK: Discovery runs from the SD card (backlog #4)

    /// Looks for Discovery runs on mounted scanner cards that aren't in the history yet.
    func scanCard() {
        let imported = Set(calls.compactMap(\.source))
        var runs: [DiscoveryRun] = []
        var conventional = 0
        var problems: [String] = []
        for root in DiscoveryLog.mountedCardRoots() {
            conventional += DiscoveryLog.conventionalRunFolders(in: root).count
            for folder in DiscoveryLog.trunkRunFolders(in: root) {
                do {
                    let run = try DiscoveryLog.load(folder)
                    if !run.calls.isEmpty, !imported.contains("discovery:\(run.key)") { runs.append(run) }
                } catch {
                    problems.append(error.localizedDescription)
                }
            }
        }
        pendingRuns = runs
        conventionalRunCount = conventional
        if !problems.isEmpty { errorMessage = "Some Discovery runs couldn't be read:\n" + problems.joined(separator: "\n") }
    }

    /// Adds a run's calls to the history and copies its audio clips off the card.
    func importRun(_ run: DiscoveryRun) async {
        guard !calls.contains(where: { $0.source == "discovery:\(run.key)" }) else {
            pendingRuns.removeAll { $0.key == run.key }
            return
        }
        busy = "Importing \(run.runName)…"
        defer { busy = nil }
        let records = run.callRecords()
        do {
            try file?.append(records)
        } catch {
            errorMessage = "Couldn't save activity history: \(error.localizedDescription)"
            return
        }
        calls.append(contentsOf: records)
        calls.sort { $0.start < $1.start }
        summaries = ActivityAnalyzer.summarize(calls)
        pendingRuns.removeAll { $0.key == run.key }

        if let dest = clipDirectory(system: run.system, site: run.site) {
            let failures = await Task.detached { Self.copyClips(run, to: dest) }.value
            if failures > 0 { errorMessage = "\(failures) audio clip(s) couldn't be copied from the card." }
            rebuildClipIndex()
        }
    }

    func clips(system: String, site: String, tgid: String) -> [URL] {
        clipIndex["\(system)|\(site)|\(tgid)"] ?? []
    }

    /// Adds one new clip file (a live recording) to the clip index without rescanning the
    /// disk. `tgid` is the normalised talkgroup (digits). Works for a site that has no calls
    /// in the history yet: the names are remembered for later rebuilds.
    func addClip(_ url: URL, system: String, site: String, tgid: String) {
        liveClipNames["\(ClipPaths.safeName(system))/\(ClipPaths.safeName(site))"] = (system, site)
        let key = "\(system)|\(site)|\(tgid)"
        var list = clipIndex[key] ?? []
        guard !list.contains(url) else { return }
        list.append(url)
        list.sort { (DiscoveryLog.clipTime($0) ?? .distantPast) < (DiscoveryLog.clipTime($1) ?? .distantPast) }
        clipIndex[key] = list
    }

    /// Drops deleted clip files (by standardized path, from `ClipRetention`) from the clip
    /// index without rescanning the disk. The web's clip catalog follows the index, so their
    /// `/clips/<id>.wav` links stop resolving.
    func removeClips(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        var index = clipIndex
        var changed = false
        for (key, urls) in index {
            let kept = urls.filter { !paths.contains($0.standardizedFileURL.path) }
            guard kept.count != urls.count else { continue }
            changed = true
            index[key] = kept.isEmpty ? nil : kept
        }
        if changed { clipIndex = index }
    }

    /// `clips/<system>/<site>/<tgid>/<run>_<file>.wav`
    nonisolated private static func copyClips(_ run: DiscoveryRun, to dest: URL) -> Int {
        let fm = FileManager.default
        var failures = 0
        for (tgid, urls) in run.clips {
            let dir = dest.appendingPathComponent(tgid, isDirectory: true)
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch { failures += urls.count; continue }
            for url in urls {
                let target = dir.appendingPathComponent("\(run.runName)_\(url.lastPathComponent)")
                if fm.fileExists(atPath: target.path) { continue }
                do { try fm.copyItem(at: url, to: target) } catch { failures += 1 }
            }
        }
        return failures
    }

    private func clipDirectory(system: String, site: String?) -> URL? {
        guard let clipsRoot else { return nil }
        return ClipPaths.directory(clipsRoot: clipsRoot, system: system, site: site)
    }

    /// Rebuilds the clip lookup from disk, mapping folder names back to the history's system/site names.
    private func rebuildClipIndex() {
        guard let root = clipsRoot else { return }
        var names = liveClipNames
        for c in calls { names["\(ClipPaths.safeName(c.system))/\(ClipPaths.safeName(c.site))"] = (c.system, c.site) }
        let fm = FileManager.default
        func children(_ u: URL) -> [URL] { (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [] }
        var index: [String: [URL]] = [:]
        for sys in children(root) {
            for site in children(sys) {
                // Folders of sites with no logged calls (live clips recorded while activity
                // logging was off) fall back to their folder names.
                let (system, siteName) = names["\(sys.lastPathComponent)/\(site.lastPathComponent)"]
                    ?? (sys.lastPathComponent, site.lastPathComponent)
                for tg in children(site) {
                    let wavs = children(tg).filter { $0.pathExtension.lowercased() == "wav" }
                        .sorted { (DiscoveryLog.clipTime($0) ?? .distantPast) < (DiscoveryLog.clipTime($1) ?? .distantPast) }
                    if !wavs.isEmpty { index["\(system)|\(siteName)|\(tg.lastPathComponent)"] = wavs }
                }
            }
        }
        clipIndex = index
    }

    // MARK: Browsing

    var systems: [String] { Array(Set(calls.map(\.system))).filter { !$0.isEmpty }.sorted() }

    func sites(in system: String) -> [String] {
        Array(Set(calls.filter { $0.system == system }.map(\.site))).sorted()
    }

    func summaries(system: String, site: String) -> [TalkgroupActivity] {
        summaries.filter { $0.system == system && $0.site == site }
    }

    func callCount(system: String, site: String) -> Int {
        calls.filter { $0.system == system && $0.site == site }.count
    }

    func loggedSince(system: String, site: String) -> Date? {
        calls.first { $0.system == system && $0.site == site }?.start
    }

    /// One row per talkgroup heard on a site, with RadioReference names, categories and
    /// encryption filled in. Shared by the Site Activity view and the web interface.
    func talkgroupRows(system: String, site: String, favoritesTGIDs: Set<String>?) -> [TalkgroupRow] {
        let rrByTGID = rrTalkgroups(for: system)
        let catNames = Dictionary((catalog(for: system)?.categories ?? []).map { ($0.id, $0.name) }) { a, _ in a }
        return summaries(system: system, site: site).map { a in
            let match = rrByTGID[a.tgid]
            return TalkgroupRow(activity: a, rr: match, categoryName: match.flatMap { catNames[$0.categoryId] } ?? "",
                                inFavorites: favoritesTGIDs.map { $0.contains(a.tgid) })
        }
    }

    // MARK: RadioReference enrichment

    func rrSystemID(for system: String) -> Int? { rrSystemIDs[system] }

    func catalog(for system: String) -> RRTrunkCatalog? {
        rrSystemIDs[system].flatMap { catalogs[$0] }
    }

    /// RR talkgroups for a scanner system, by normalised TGID.
    func rrTalkgroups(for system: String) -> [String: RRTalkgroupItem] {
        guard let catalog = catalog(for: system) else { return [:] }
        var out: [String: RRTalkgroupItem] = [:]
        for tg in catalog.talkgroups where out[tg.talkgroup.tgid] == nil { out[tg.talkgroup.tgid] = tg }
        return out
    }

    func match(system: String, toRRSystem id: Int?, using client: RRClient) async {
        rrSystemIDs[system] = id
        if id != nil { matchProblems[system] = nil }
        UserDefaults.standard.set(rrSystemIDs, forKey: Self.rrMatchKey)
        guard let id, catalogs[id] == nil else { return }
        await loadCatalog(id, using: client)
    }

    /// Why the automatic RadioReference match failed, by scanner system name.
    @Published private(set) var matchProblems: [String: String] = [:]
    private var matching: Set<String> = []

    /// Matches every logged system that has no RadioReference match yet, and loads the
    /// catalogs of saved matches. Runs in its own task so leaving the screen or changing the
    /// selection can't cancel it halfway (a cancelled lookup used to look like "not found").
    func autoMatchAll(candidates: [RRSystemRef], zip: String, using client: RRClient?) {
        for system in systems {
            Task { await autoMatch(system: system, candidates: candidates, zip: zip, using: client) }
        }
    }

    /// Matches a scanner system to RadioReference by name, so names and encryption fill in
    /// without the user knowing RR system ids. Looks in `candidates` first, then in the
    /// systems serving `zip`. A match the user chose is kept.
    func autoMatch(system: String, candidates: [RRSystemRef], zip: String, using client: RRClient?) async {
        guard !matching.contains(system) else { return }
        matching.insert(system)
        defer { matching.remove(system) }
        guard let client, client.credentials.isComplete else {
            matchProblems[system] = "Enter your RadioReference login in Settings to get talkgroup names."
            NSLog("[ScannerDeck] RR match skipped for %@: no credentials", system)
            return
        }
        if let id = rrSystemIDs[system] {
            if catalogs[id] == nil { await loadCatalog(id, using: client) }
            return
        }
        var hit = RRSystemMatcher.bestMatch(for: system, in: candidates)
        var problem = "Couldn't find this system on RadioReference automatically."
        if hit == nil {
            let zip = zip.trimmingCharacters(in: .whitespaces)
            if zip.isEmpty {
                problem = "Couldn't match automatically. Enter your ZIP in Program My Area, or type the RR system ID."
            } else {
                busy = "Finding \(system) on RadioReference…"
                do {
                    let z = try await client.zipcode(zip)
                    let county = try await client.county(z.countyId)
                    hit = RRSystemMatcher.bestMatch(for: system, in: county.systems)
                    if hit == nil { problem = "Not among the \(county.systems.count) systems RadioReference lists for ZIP \(zip)." }
                    NSLog("[ScannerDeck] RR match for %@ via ZIP %@: %d systems, hit %@", system, zip, county.systems.count, hit.map { String($0.id) } ?? "none")
                } catch {
                    problem = "RadioReference lookup failed: \(error.localizedDescription)"
                    NSLog("[ScannerDeck] RR match lookup failed for %@: %@", system, "\(error)")
                }
                busy = nil
            }
        }
        guard let hit else {
            matchProblems[system] = problem
            return
        }
        matchProblems[system] = nil
        await match(system: system, toRRSystem: hit.id, using: client)
        NSLog("[ScannerDeck] RR matched %@ → %d, catalog loaded: %@", system, hit.id, catalogs[hit.id] == nil ? "no" : "yes")
    }

    @discardableResult
    func loadCatalog(_ id: Int, using client: RRClient, quiet: Bool = false) async -> Bool {
        if !quiet { busy = "Downloading talkgroup names from RadioReference…" }
        defer { if !quiet { busy = nil } }
        do {
            let catalog = try await RRImporter(client: client).trunkCatalog(systemId: id)
            catalogs[id] = catalog
            let table = RRTalkgroupNames(catalog: catalog)
            nameTables[id] = table
            if let namesDirectory { try? table.save(in: namesDirectory) }
            return true
        } catch {
            if !quiet { errorMessage = error.localizedDescription }
            NSLog("[ScannerDeck] RR catalog %d failed: %@", id, "\(error)")
            return false
        }
    }

    /// RadioReference's name for a talkgroup the scanner only knows by number.
    func talkgroupName(system: String, tgid: String) -> RRTalkgroupNames.Entry? {
        rrSystemIDs[system].flatMap { nameTables[$0] }?.entry(tgid: tgid)
    }

    /// Makes sure `system`'s talkgroup names are cached, matching it to RadioReference first
    /// if needed. Called when the scanner starts scanning a trunked system, so names are
    /// ready before ID Search stops on unprogrammed talkgroups. Quiet: no busy banner, no
    /// error alerts; failures are retried after 10 minutes.
    func prefetchNames(system: String, candidates: [RRSystemRef], zip: String, using client: RRClient?) async {
        guard !system.isEmpty, !prefetching.contains(system) else { return }
        if let failed = prefetchFailedAt[system], Date().timeIntervalSince(failed) < 600 { return }
        if let id = rrSystemIDs[system], let table = nameTables[id], !table.isStale() { return }
        guard let client, client.credentials.isComplete else { return }
        prefetching.insert(system)
        defer { prefetching.remove(system) }
        if rrSystemIDs[system] == nil {
            await autoMatch(system: system, candidates: candidates, zip: zip, using: client)
        }
        guard let id = rrSystemIDs[system] else {
            prefetchFailedAt[system] = Date()
            return
        }
        if nameTables[id]?.isStale() != false {
            let ok = await loadCatalog(id, using: client, quiet: true)
            if !ok { prefetchFailedAt[system] = Date() }
            NSLog("[ScannerDeck] RR talkgroup names for %@ (%d): %@", system, id,
                  ok ? "\(nameTables[id]?.entries.count ?? 0) cached" : "failed")
        }
    }
}

/// A talkgroup heard on a site, enriched with RadioReference data and favorites membership.
struct TalkgroupRow: Identifiable, Hashable {
    var activity: TalkgroupActivity
    var rr: RRTalkgroupItem?
    var categoryName: String
    /// nil when no favorites are loaded.
    var inFavorites: Bool?

    var id: String { activity.id }
    var tgid: Int { activity.tgidNumber }
    var name: String {
        if let rr { return rr.alpha.isEmpty ? rr.talkgroup.name : rr.alpha }
        return activity.heardName.isEmpty ? "TGID \(activity.tgid)" : activity.heardName
    }

    var calls: Int { activity.calls }
    var airtime: Double { activity.airtime }
    var lastHeard: Date { activity.lastHeard }
    var patternRank: Int { activity.pattern == .regular ? 0 : activity.pattern == .learning ? 1 : 2 }
    /// RadioReference's flag when matched, else what the scanner reported.
    var encryption: RREncryption { rr?.encryption ?? activity.heardEncryption ?? .none }
}
