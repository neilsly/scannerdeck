import ScannerKit
import SwiftUI

/// Site activity discovery: which talkgroups are really active on a site, from what the
/// scanner hears in ID Search mode (backlog #1).
struct ActivityView: View {
    @EnvironmentObject private var activity: ActivityStore
    @EnvironmentObject private var scanner: ScannerController
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var rr: RadioReferenceStore
    @EnvironmentObject private var area: AreaSetupStore
    @Environment(\.openWindow) private var openWindow

    @State private var system: String?
    @State private var site: String?
    @State private var selection = Set<TalkgroupActivity.ID>()
    @State private var sortOrder = [KeyPathComparator(\Row.calls, order: .reverse)]
    @State private var notInFavoritesOnly = false
    @State private var hideVisiting = false
    /// Which encrypted talkgroups to leave out of the list; remembered between launches.
    @AppStorage("activity.encryptionFilter") private var encryptionFilter: EncryptionFilter = .showAll
    @State private var showStart = false
    @State private var showImport = false
    @StateObject private var player = ClipPlayer()
    @State private var rrSystemIDText = ""
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            if !activity.pendingRuns.isEmpty { importBanner; Divider() }
            topBar
            Divider()
            if let busy = activity.busy { busyBanner(busy); Divider() }
            if let system, let site {
                content(system: system, site: site)
            } else {
                emptyState
            }
        }
        .navigationTitle("Site Activity")
        .navigationSubtitle(activity.busy ?? subtitle)
        .toolbar {
            Toggle(isOn: $activity.recording) { Label("Record", systemImage: "record.circle") }
                .help("Save every trunked call heard while connected")
            Button { showImport = true } label: { Label("Import from SD Card", systemImage: "sdcard") }
                .help("Import Discovery runs the scanner logged on its own")
            Button { showStart = true } label: { Label("Start Discovery", systemImage: "play.circle") }
        }
        .sheet(isPresented: $showStart) { StartDiscoverySheet { showImport = true } }
        .sheet(isPresented: $showImport) { DiscoveryImportSheet(onImported: show) }
        .onAppear { pickDefaults(); activity.scanCard() }
        .onChange(of: scanner.cardMountedAt) { _, _ in activity.scanCard() }
        .onDisappear { player.stop() }
        .onChange(of: activity.systems) { _, _ in pickDefaults() }
        .onChange(of: system) { _, s in
            site = s.flatMap { activity.sites(in: $0).first }
            rrSystemIDText = s.flatMap(activity.rrSystemID).map(String.init) ?? ""
            selection.removeAll()
        }
        .onChange(of: activity.rrSystemIDs) { _, ids in
            if let system { rrSystemIDText = ids[system].map(String.init) ?? "" }
        }
        .alert("Site Activity", isPresented: Binding(get: { message != nil || activity.errorMessage != nil },
                                                    set: { if !$0 { message = nil; activity.errorMessage = nil } })) {
            Button("OK") {}
        } message: { Text(message ?? activity.errorMessage ?? "") }
    }

    private var subtitle: String {
        guard let system, let site, let since = activity.loggedSince(system: system, site: site) else { return "" }
        return "\(activity.callCount(system: system, site: site)) calls since \(since.formatted(date: .abbreviated, time: .shortened))"
    }

    private func show(system: String, site: String) {
        self.system = system
        DispatchQueue.main.async { self.site = site }
    }

    private func pickDefaults() {
        if system == nil || !activity.systems.contains(system ?? "") { system = activity.systems.first }
        if let system, site == nil { site = activity.sites(in: system).first }
        if let system { rrSystemIDText = activity.rrSystemID(for: system).map(String.init) ?? "" }
    }

    /// Shown while RadioReference data is being looked up or downloaded.
    private func busyBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).fontWeight(.medium)
            Text("Talkgroup names, categories and encryption appear when it finishes (usually 15–30 seconds).")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
        .transition(.opacity)
    }

    private var importBanner: some View {
        let n = activity.pendingRuns.count
        return HStack {
            Image(systemName: "sdcard.fill").foregroundStyle(.blue)
            Text("\(n) new Discovery run\(n == 1 ? "" : "s") on the SD card")
            Spacer()
            Button("Review & Import…") { showImport = true }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.blue.opacity(0.08))
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Picker("System", selection: $system) {
                if activity.systems.isEmpty { Text("Nothing logged yet").tag(String?.none) }
                ForEach(activity.systems, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .frame(maxWidth: 260)
            Picker("Site", selection: $site) {
                ForEach(system.map(activity.sites(in:)) ?? [], id: \.self) { Text($0.isEmpty ? "(unknown site)" : $0).tag(String?.some($0)) }
            }
            .frame(maxWidth: 260)
            .disabled(system == nil)
            Spacer()
            if let system { rrMatch(system) }
        }
        .padding(10)
    }

    /// Choose which RadioReference system to take names, categories and encryption from.
    @ViewBuilder
    private func rrMatch(_ system: String) -> some View {
        let known = knownRRSystems()
        HStack(spacing: 6) {
            Text("RadioReference:").foregroundStyle(.secondary)
            if known.isEmpty, let catalog = activity.catalog(for: system) {
                Text(catalog.name).lineLimit(1).frame(maxWidth: 220)
            } else if !known.isEmpty {
                Menu(activity.catalog(for: system)?.name ?? "Choose system…") {
                    ForEach(known, id: \.id) { s in
                        Button(s.name) { match(system, s.id) }
                    }
                    if activity.rrSystemID(for: system) != nil {
                        Divider()
                        Button("Don't match") { match(system, nil) }
                    }
                }
                .frame(maxWidth: 220)
            }
            if let catalog = activity.catalog(for: system) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .help("Names and encryption from RadioReference system \(catalog.systemId)")
            } else if activity.busy != nil {
                ProgressView().controlSize(.small).help(activity.busy ?? "")
            } else {
                if let problem = activity.matchProblems[system] {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem)
                    Button("Retry") {
                        activity.autoMatchAll(candidates: knownRRSystems(), zip: area.zip, using: rr.hasCredentials ? rr.client : nil)
                    }
                }
                // Only needed when the automatic match couldn't find the system.
                TextField("RR system ID", text: $rrSystemIDText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .help("Couldn't match this system automatically. Enter its RadioReference system id (the number in the system's RR web address).")
                    .onSubmit { match(system, Int(rrSystemIDText)) }
            }
        }
        .disabled(!rr.hasCredentials)
    }

    private func knownRRSystems() -> [RRSystemRef] {
        var out: [RRSystemRef] = []
        for s in (area.county?.systems ?? []) + (rr.county?.systems ?? []) where !out.contains(where: { $0.id == s.id }) {
            out.append(s)
        }
        return out
    }

    private func match(_ system: String, _ id: Int?) {
        rrSystemIDText = id.map(String.init) ?? ""
        Task { await activity.match(system: system, toRRSystem: id, using: rr.client) }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Find out what's really active on your site").font(.title3)
            Text("RadioReference lists talkgroups for a whole system, not for each site. Run Discovery on the scanner overnight, then import what it heard from the SD card.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 480)
            HStack {
                Button("How to Start…") { showStart = true }
                Button("Import from SD Card…") { showImport = true }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Table

    struct Row: Identifiable, Hashable {
        var activity: TalkgroupActivity
        var rr: RRTalkgroupItem?
        var categoryName: String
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

    private func rows(system: String, site: String) -> [Row] {
        let rrByTGID = activity.rrTalkgroups(for: system)
        let catNames = Dictionary((activity.catalog(for: system)?.categories ?? []).map { ($0.id, $0.name) }) { a, _ in a }
        let favTGIDs = favoritesTGIDs(system: system)
        return activity.summaries(system: system, site: site).map { a in
            let match = rrByTGID[a.tgid]
            return Row(activity: a, rr: match, categoryName: match.flatMap { catNames[$0.categoryId] } ?? "",
                       inFavorites: favTGIDs.map { $0.contains(a.tgid) })
        }
        .filter {
            (!notInFavoritesOnly || $0.inFavorites == false) && (!hideVisiting || $0.activity.pattern != .visiting)
                && encryptionFilter.shows($0.encryption)
        }
        .sorted(using: sortOrder)
    }

    private func content(system: String, site: String) -> some View {
        let rows = rows(system: system, site: site)
        return VStack(spacing: 0) {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("TGID", value: \.tgid) { r in Text(r.activity.tgid).monospacedDigit() }
                    .width(min: 55, ideal: 65)
                TableColumn("Name", value: \.name) { r in
                    HStack(spacing: 4) {
                        Text(r.name).fontWeight(r.rr == nil && r.activity.heardName.isEmpty ? .regular : .medium)
                        switch r.encryption {
                        case .full: Image(systemName: "lock.fill").foregroundStyle(.red).help("Fully encrypted: activity only, no audio")
                        case .partial: Image(systemName: "lock.open.fill").foregroundStyle(.orange).help("Partly encrypted")
                        case .none: EmptyView()
                        }
                    }
                }
                TableColumn("Category", value: \.categoryName)
                TableColumn("Pattern", value: \.patternRank) { r in PatternBadge(pattern: r.activity.pattern) }
                    .width(min: 70, ideal: 80)
                TableColumn("Calls", value: \.calls) { r in Text("\(r.calls)").monospacedDigit() }
                    .width(min: 45, ideal: 55)
                TableColumn("Airtime", value: \.airtime) { r in Text(Self.duration(r.airtime)).monospacedDigit() }
                    .width(min: 60, ideal: 70)
                TableColumn("Time of day") { r in
                    HourSparkline(counts: r.activity.hourCounts)
                        .help(r.activity.busiestHours.map { "Busiest \($0)" } ?? "")
                }
                .width(min: 90, ideal: 110)
                TableColumn("Clips") { r in
                    ClipButton(key: r.id, clips: activity.clips(system: system, site: site, tgid: r.activity.tgid), player: player,
                               list: ClipListID(system: system, site: site, tgid: r.activity.tgid, name: r.name))
                }
                .width(min: 45, ideal: 55)
                TableColumn("Last heard", value: \.lastHeard) { r in
                    Text(r.lastHeard.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                }
                TableColumn("Favorites") { r in
                    switch r.inFavorites {
                    case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Already in favorites")
                    case false?: Text("New").font(.caption.bold()).foregroundStyle(.blue)
                    case nil: Text("—").foregroundStyle(.tertiary).help("Load the SD card to compare with favorites")
                    }
                }
                .width(min: 60, ideal: 70)
            }
            .contextMenu(forSelectionType: Row.ID.self) { ids in
                if let r = rows.first(where: { ids.contains($0.id) }),
                   !activity.clips(system: system, site: site, tgid: r.activity.tgid).isEmpty {
                    Button("Show All Clips…") { openClips(r, system: system, site: site) }
                }
            } primaryAction: { ids in
                // Double-clicking a row lists its clips.
                if let r = rows.first(where: { ids.contains($0.id) }),
                   !activity.clips(system: system, site: site, tgid: r.activity.tgid).isEmpty {
                    openClips(r, system: system, site: site)
                }
            }
            Divider()
            actionBar(system: system, site: site, rows: rows)
        }
    }

    private func openClips(_ r: Row, system: String, site: String) {
        player.stop()
        openWindow(id: "clips", value: ClipListID(system: system, site: site, tgid: r.activity.tgid, name: r.name))
    }

    private func actionBar(system: String, site: String, rows: [Row]) -> some View {
        let picked = rows.filter { selection.contains($0.id) }
        // Never add fully encrypted talkgroups; partly encrypted only when asked.
        let addable = picked.filter {
            $0.inFavorites != true && $0.encryption != .full && (area.includePartial || $0.encryption != .partial)
        }
        let skipped = picked.filter { $0.inFavorites != true }.count - addable.count
        let target = favoritesSystem(named: system)
        // Two rows (filters, then actions) so labels don't wrap a word per line in a
        // narrow window.
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle("Not in favorites only", isOn: $notInFavoritesOnly).toggleStyle(.checkbox)
                    .fixedSize()
                    .disabled(favoritesTGIDs(system: system) == nil)
                Toggle("Hide visiting", isOn: $hideVisiting).toggleStyle(.checkbox).fixedSize()
                Picker("Encrypted", selection: $encryptionFilter) {
                    ForEach(EncryptionFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                .help("Hide fully encrypted talkgroups (can't be heard), or also those that are only sometimes encrypted")
                Toggle("Include partly encrypted", isOn: $area.includePartial).toggleStyle(.checkbox)
                    .fixedSize()
                    .help("Talkgroups that are sometimes in the clear. Fully encrypted ones are never added.")
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                Group {
                    if skipped > 0 {
                        Text("\(skipped) encrypted not added").foregroundStyle(.orange)
                    } else if favorites.directory == nil {
                        Text("Load the SD card (Favorites) to add talkgroups").foregroundStyle(.secondary)
                    } else if target == nil {
                        Text("\"\(system)\" isn't in the loaded favorites").foregroundStyle(.secondary)
                    }
                }
                .font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Menu("Add \(addable.count) to Favorites") {
                    if let target {
                        ForEach(target.system.departments) { dept in
                            Button(dept.record.name) { add(addable, to: target, department: dept.record.name) }
                        }
                        Divider()
                        Button("New department \"Discovered\"") { add(addable, to: target, department: "Discovered") }
                        Button("By RadioReference category") { add(addable, to: target, department: nil) }
                            .disabled(activity.catalog(for: system) == nil)
                    }
                }
                .fixedSize()
                .disabled(target == nil || addable.isEmpty)
                Menu("Clear History") {
                    Button("Clear \(site.isEmpty ? "this site" : site)", role: .destructive) { activity.clear(system: system, site: site) }
                    Button("Clear all of \(system)", role: .destructive) { activity.clear(system: system, site: nil) }
                }
                .fixedSize()
            }
        }
        .padding(10)
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        return s >= 3600 ? String(format: "%dh %02dm", s / 3600, (s % 3600) / 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Favorites

    private struct FavoritesTarget {
        var listID: UUID
        var system: FavSystem
    }

    private func favoritesSystem(named name: String) -> FavoritesTarget? {
        for list in favorites.lists {
            if let sys = list.document.systems.first(where: { $0.isTrunk && $0.record.name.caseInsensitiveCompare(name) == .orderedSame }) {
                return FavoritesTarget(listID: list.id, system: sys)
            }
        }
        return nil
    }

    /// TGIDs already programmed for this system in any loaded list, or nil when no card is loaded.
    private func favoritesTGIDs(system: String) -> Set<String>? {
        guard favorites.directory != nil else { return nil }
        var out = Set<String>()
        for list in favorites.lists {
            for sys in list.document.systems where sys.isTrunk && sys.record.name.caseInsensitiveCompare(system) == .orderedSame {
                for dept in sys.departments { out.formUnion(dept.channels.map { CallRecord.normalize(tgid: $0.tgid) }) }
            }
        }
        return out
    }

    /// Adds talkgroups to the favorites system through the normal import/merge path.
    /// `department` nil groups them by RadioReference category.
    private func add(_ rows: [Row], to target: FavoritesTarget, department: String?) {
        let catNames = Dictionary((activity.catalog(for: target.system.record.name)?.categories ?? []).map { ($0.id, $0.name) }) { a, _ in a }
        var groups: [String: [ImportTalkgroup]] = [:]
        var order: [String] = []
        for r in rows {
            let tg = ImportTalkgroup(
                name: String(r.name.prefix(64)),
                tgid: r.activity.tgid,
                audioType: r.rr?.talkgroup.audioType ?? "ALL",
                serviceType: r.rr?.talkgroup.serviceType ?? ServiceType.other,
                avoided: r.encryption == .full
            )
            let dept = department ?? (r.rr.flatMap { catNames[$0.categoryId] } ?? "Discovered")
            if groups[dept] == nil { order.append(dept) }
            groups[dept, default: []].append(tg)
        }
        let trunk = ImportTrunk(name: target.system.record.name, type: target.system.record.systemType, sites: [],
                                groups: order.map { ImportGroup(name: String($0.prefix(64)), items: groups[$0] ?? []) })
        favorites.importSystems(into: target.listID) { builder in [builder.build(trunk)] }
        selection.removeAll()
        message = "Added \(rows.count) talkgroup\(rows.count == 1 ? "" : "s") to \(target.system.record.name). Review them under Favorites, then choose Save to Card."
    }
}

private struct PatternBadge: View {
    let pattern: ActivityPattern
    var body: some View {
        switch pattern {
        case .regular: Badge(text: "REGULAR", color: .green).help(pattern.explanation)
        case .visiting: Badge(text: "VISITING", color: .purple).help(pattern.explanation)
        case .learning: Badge(text: "LEARNING", color: .gray).help(pattern.explanation)
        }
    }
}

/// 24 tiny bars, one per hour of the day.
private struct HourSparkline: View {
    let counts: [Int]
    var body: some View {
        let peak = max(1, counts.max() ?? 1)
        HStack(alignment: .bottom, spacing: 1) {
            ForEach(0 ..< 24, id: \.self) { h in
                Rectangle()
                    .fill(counts[h] > 0 ? Color.accentColor : Color.secondary.opacity(0.2))
                    .frame(width: 3, height: max(1, 14 * CGFloat(counts[h]) / CGFloat(peak)))
            }
        }
        .frame(height: 14)
    }
}
