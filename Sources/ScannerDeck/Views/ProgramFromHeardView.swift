import ScannerKit
import SwiftUI

/// Which system/site the sheet plans for.
struct HeardSheetTarget: Identifiable, Hashable {
    var system: String
    var site: String
    var id: String { "\(system)|\(site)" }
}

/// "Program From What I Heard": after a few days of ID Search, turn the talkgroups the scanner
/// actually heard on a site into favorites. Choose → Preview → Add (then Save to Card).
struct ProgramFromHeardSheet: View {
    let system: String
    let site: String

    @EnvironmentObject private var activity: ActivityStore
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var rr: RadioReferenceStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("heard.windowDays") private var windowDays = HeardWindow.week.rawValue
    @State private var rules = HeardPlanRules.standard
    @State private var candidates: [HeardCandidate] = []
    @State private var picked = Set<String>()
    /// Channel names the user typed, by TGID.
    @State private var renames: [String: String] = [:]
    /// Department names the user typed, by suggested department name.
    @State private var departmentRenames: [String: String] = [:]
    @State private var oneDepartment = false
    @State private var oneDepartmentName = "Heard on site"
    /// Target list; nil = a new list.
    @State private var targetListID: UUID?
    @State private var newListName = ""
    @State private var show: ShowFilter = .all
    @State private var sortOrder = [KeyPathComparator(\HeardCandidate.activity.calls, order: .reverse)]
    @State private var step: Step = .choose
    @State private var loadingCatalog = false

    private enum Step: Equatable { case choose, preview, done(String) }

    private enum ShowFilter: String, CaseIterable, Identifiable {
        case all = "All heard", picked = "Picked", notPicked = "Not picked"
        var id: String { rawValue }
    }

    private var window: HeardWindow { HeardWindow(rawValue: windowDays) ?? .week }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch step {
            case .choose: chooseStep
            case .preview: previewStep
            case let .done(message): doneStep(message)
            }
        }
        .frame(minWidth: 980, idealWidth: 1120, minHeight: 620, idealHeight: 760)
        .onAppear {
            newListName = String("Heard \(site)".prefix(32))
            oneDepartmentName = String("Heard on \(site)".prefix(64))
            targetListID = defaultTargetList()
            recompute()
            loadCatalogIfNeeded()
        }
        .onChange(of: windowDays) { _, _ in recompute() }
        .onChange(of: rules) { _, _ in recompute() }
        .onChange(of: favorites.directory) { _, _ in
            if targetListID == nil { targetListID = defaultTargetList() }
            if step == .choose { recompute() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Program From What I Heard").font(.title2.bold())
                Text("\(system) ▸ \(site.isEmpty ? "(unknown site)" : site)").foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if loadingCatalog {
                ProgressView().controlSize(.small)
                Text("Getting service types from RadioReference…").font(.caption).foregroundStyle(.secondary)
            }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(12)
    }

    // MARK: Step 1: choose

    private var chooseStep: some View {
        VStack(spacing: 0) {
            rulesBar
            Divider()
            table
            Divider()
            chooseFooter
        }
    }

    private var rulesBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Picker("Heard in", selection: $windowDays) {
                    ForEach(HeardWindow.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .fixedSize()
                Text(coverage).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Use Suggestions") { picked = suggestedIDs }
                    .help("Pick exactly the suggested talkgroups again")
                Button("Defaults") { rules = .standard }
                    .disabled(rules == .standard)
            }
            HStack(spacing: 14) {
                Text("Suggest talkgroups heard on").foregroundStyle(.secondary)
                Stepper("\(rules.minDays)+ days", value: $rules.minDays, in: 1 ... 30).fixedSize()
                Text("or with").foregroundStyle(.secondary)
                Stepper("\(rules.minCalls)+ calls", value: $rules.minCalls, in: 1 ... 500, step: rules.minCalls >= 20 ? 5 : 1).fixedSize()
                Toggle("Partly encrypted", isOn: $rules.includePartlyEncrypted).toggleStyle(.checkbox).fixedSize()
                    .help("RadioReference says sometimes encrypted. Ones the scanner only ever heard encrypted are never suggested.")
                Toggle("Not on RadioReference", isOn: $rules.includeUnlisted).toggleStyle(.checkbox).fixedSize()
                    .help("No name or encryption info; they are added as \"TGID n\".")
                Toggle("One-burst visitors", isOn: $rules.includeVisiting).toggleStyle(.checkbox).fixedSize()
                    .help("Busy talkgroups heard only in one short burst, usually units from another area at an incident.")
            }
            .font(.callout)
            Text("Fully encrypted talkgroups (RadioReference) and ones the scanner only heard encrypted are never added: the SDS100 can't decode them. Talkgroups already in your favorites are skipped.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
    }

    private var coverage: String {
        let all = HeardPlanner.calls(activity.calls, system: system, site: site, since: window.since())
        guard let first = all.map(\.start).min() else { return "Nothing heard in this window" }
        return "\(all.count) calls since \(first.formatted(date: .abbreviated, time: .shortened))"
    }

    private var visibleRows: [HeardCandidate] {
        candidates.filter { c in
            switch show {
            case .all: return true
            case .picked: return picked.contains(c.tgid)
            case .notPicked: return !picked.contains(c.tgid)
            }
        }
        .sorted(using: sortOrder)
    }

    private var table: some View {
        Table(visibleRows, sortOrder: $sortOrder) {
            TableColumn("") { c in
                Toggle("", isOn: pickBinding(c)).labelsHidden().toggleStyle(.checkbox)
                    .disabled(c.verdict.isBlocked)
                    .help(c.verdict.isBlocked ? c.verdict.explanation(rules) : "Program this talkgroup")
            }
            .width(22)
            TableColumn("TGID", value: \.tgidNumber) { c in Text(c.tgid).monospacedDigit() }
                .width(min: 50, ideal: 60)
            TableColumn("Name (editable)") { c in
                TextField(c.channelName, text: renameBinding(c))
                    .textFieldStyle(.plain)
                    .disabled(c.verdict.isBlocked)
            }
            .width(min: 90, ideal: 120)
            TableColumn("Description / Category") { c in
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.info?.description ?? "Not on RadioReference").lineLimit(1)
                    Text(c.info?.category ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .help("\(c.info?.description ?? "")\n\(c.info?.category ?? "")")
            }
            .width(min: 160, ideal: 260)
            TableColumn("Calls", value: \.activity.calls) { c in Text("\(c.activity.calls)").monospacedDigit() }
                .width(min: 40, ideal: 50)
            TableColumn("Airtime", value: \.activity.airtime) { c in Text(ActivityView.duration(c.activity.airtime)).monospacedDigit() }
                .width(min: 50, ideal: 60)
            TableColumn("Days", value: \.activity.distinctDays) { c in Text("\(c.activity.distinctDays)").monospacedDigit() }
                .width(min: 35, ideal: 40)
            TableColumn("Last heard", value: \.activity.lastHeard) { c in
                Text(c.activity.lastHeard.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Favorites") { c in
                switch c.inFavorites {
                case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Already in favorites")
                case false?: Text("New").font(.caption.bold()).foregroundStyle(.blue)
                case nil: Text("—").foregroundStyle(.tertiary).help("Load the SD card to compare with favorites")
                }
            }
            .width(min: 50, ideal: 60)
            TableColumn("Encryption · Why") { c in
                HStack(spacing: 6) {
                    encryptionIcon(c).frame(width: 16)
                    Badge(text: c.verdict.label.uppercased(), color: verdictColor(c.verdict))
                        .help(c.verdict.explanation(rules))
                }
            }
            .width(min: 100, ideal: 130)
        }
    }

    @ViewBuilder
    private func encryptionIcon(_ c: HeardCandidate) -> some View {
        switch c.encryption {
        case .full?: Image(systemName: "lock.fill").foregroundStyle(.red)
            .help(c.info?.encryption == .full ? "Fully encrypted (RadioReference)" : "Every call heard was encrypted")
        case .partial?: Image(systemName: "lock.open.fill").foregroundStyle(.orange).help("Partly encrypted")
        case .none?: Image(systemName: "lock.open").foregroundStyle(.tertiary).help("In the clear")
        case nil: Text("?").foregroundStyle(.tertiary).help("Encryption unknown")
        }
    }

    private func verdictColor(_ v: HeardVerdict) -> Color {
        switch v {
        case .regular, .busy: return .green
        case .alreadyInFavorites: return .blue
        case .fullyEncrypted, .heardEncrypted: return .red
        case .partlyEncrypted: return .orange
        case .visiting: return .purple
        case .notOnRadioReference, .tooQuiet: return .gray
        }
    }

    private var chooseFooter: some View {
        let counts = Dictionary(grouping: candidates, by: \.verdict).mapValues(\.count)
        let pickable = candidates.filter { picked.contains($0.tgid) && !$0.verdict.isBlocked }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Show", selection: $show) { ForEach(ShowFilter.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).fixedSize()
                Text("\(candidates.count) heard · \((counts[.regular] ?? 0) + (counts[.busy] ?? 0)) suggested · \((counts[.fullyEncrypted] ?? 0) + (counts[.heardEncrypted] ?? 0)) encrypted · \(counts[.alreadyInFavorites] ?? 0) already in favorites")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            HStack(spacing: 12) {
                Picker("Departments", selection: $oneDepartment) {
                    Text("By RadioReference category").tag(false)
                    Text("All in one:").tag(true)
                }
                .fixedSize()
                if oneDepartment {
                    TextField("Department name", text: $oneDepartmentName).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                Spacer()
                targetPicker
                Button("Preview \(pickable.count)…") { departmentRenames = [:]; step = .preview }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pickable.isEmpty)
            }
        }
        .padding(10)
    }

    @ViewBuilder
    private var targetPicker: some View {
        if favorites.directory == nil {
            Label("Load the SD card in Favorites to program (planning works without it)", systemImage: "sdcard")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Picker("Into", selection: $targetListID) {
                Text("New list").tag(UUID?.none)
                ForEach(favorites.lists) { list in
                    let has = favorites.heardTargetSystem(list: list.id, system: system) != nil
                    Text(has ? "\(list.name) (has this system)" : list.name).tag(UUID?.some(list.id))
                }
            }
            .frame(maxWidth: 300)
            if targetListID == nil {
                TextField("List name", text: $newListName).textFieldStyle(.roundedBorder).frame(width: 150)
            }
        }
    }

    // MARK: Step 2: preview

    /// The plan as it will be written (`trunk`, `preview`) plus a copy with the suggested
    /// department names (`display`), so renaming a department doesn't change its row identity.
    private struct Plan {
        var trunk: ImportTrunk
        var preview: HeardPreview
        var display: HeardPreview
        var sites: SiteSource
        var target: FavSystem?
    }

    private var plan: Plan {
        let target = targetListID.flatMap { favorites.heardTargetSystem(list: $0, system: system) }
        let excluding = target.map { HeardPlanner.programmedTGIDs(in: [$0], systemName: system) } ?? []
        let chosen = candidates.filter { picked.contains($0.tgid) }
        var base: [String: String] = [:], renamed: [String: String] = [:]
        for c in chosen {
            let name = String((oneDepartment ? oneDepartmentName : c.departmentName).prefix(64))
            base[c.tgid] = name
            renamed[c.tgid] = departmentRenames[name] ?? name
        }
        let sites = target == nil ? siteSource() : .existing
        var importSites: [ImportSite] = []
        if case let .radioReference(s) = sites { importSites = [s] }
        let type = target?.record.systemType ?? activity.catalog(for: system)?.type ?? "P25Standard"
        func build(_ departments: [String: String]) -> ImportTrunk {
            HeardPlanner.makeImport(chosen, systemName: target?.record.name ?? system, systemType: type,
                                    renames: renames, departments: departments, excluding: excluding, sites: importSites)
        }
        let trunk = build(renamed)
        return Plan(trunk: trunk, preview: HeardPlanner.preview(trunk, into: target),
                    display: HeardPlanner.preview(build(base), into: target), sites: sites, target: target)
    }

    /// Whether a suggested department ends up as a new department after renaming.
    private func isNewDepartment(_ original: String, in plan: Plan) -> Bool {
        let final = departmentRenames[original] ?? original
        return !(plan.target?.departments.contains { $0.record.name == final } ?? false)
    }

    private enum SiteSource {
        /// The target list already has the system and its sites.
        case existing
        case copied(from: String, sites: [FavSite])
        case radioReference(ImportSite)
        case none
    }

    /// Where a new copy of the system gets its sites: another favorites list, else RadioReference.
    private func siteSource() -> SiteSource {
        for list in favorites.lists {
            let sites = HeardPlanner.sitesToCopy(from: list.document.systems, systemName: system, heardSite: site)
            if !sites.isEmpty { return .copied(from: list.name, sites: sites) }
        }
        if let rrSite = activity.catalog(for: system)?.sites.first(where: { $0.site.name.caseInsensitiveCompare(site) == .orderedSame }) {
            return .radioReference(rrSite.importSite(controlOnly: true))
        }
        return .none
    }

    private var previewStep: some View {
        let plan = plan
        let listName = targetListID.flatMap { favorites.list($0)?.name } ?? "new list \"\(newListName)\""
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Adds \(plan.preview.talkgroupCount) talkgroup\(plan.preview.talkgroupCount == 1 ? "" : "s") in \(plan.preview.departments.count) department\(plan.preview.departments.count == 1 ? "" : "s") to \(listName) ▸ \(plan.trunk.name)")
                    .font(.headline)
                siteNote(plan.sites, systemIsNew: plan.preview.systemIsNew)
                if !plan.preview.skippedDuplicates.isEmpty {
                    Text("Skipped (already in this system): \(plan.preview.skippedDuplicates.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Department names can be edited here. Nothing is written to the card until you Save to Card.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            List {
                ForEach(plan.display.departments) { dept in
                    SwiftUI.Section {
                        ForEach(dept.talkgroups, id: \.tgid) { tg in
                            HStack {
                                Text(tg.tgid).monospacedDigit().foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                                Text(tg.name).fontWeight(.medium).frame(width: 160, alignment: .leading)
                                Text(candidates.first { $0.tgid == tg.tgid }?.info?.description ?? "").foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(ServiceType.name(for: tg.serviceType)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        HStack {
                            TextField("Department", text: departmentRenameBinding(dept.name)).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                            let isNew = isNewDepartment(dept.name, in: plan)
                            Badge(text: isNew ? "NEW DEPARTMENT" : "EXISTING DEPARTMENT", color: isNew ? .blue : .green)
                            Text("\(dept.talkgroups.count)").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button("Back") { step = .choose }
                Spacer()
                if favorites.directory == nil {
                    Text("Load the SD card in Favorites first").foregroundStyle(.secondary)
                }
                Button("Add to Favorites") { apply(plan) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(favorites.directory == nil || plan.preview.talkgroupCount == 0 || isBlockedBySites(plan))
            }
            .padding(10)
        }
    }

    private func isBlockedBySites(_ plan: Plan) -> Bool {
        if case .none = plan.sites, plan.preview.systemIsNew { return true }
        return false
    }

    @ViewBuilder
    private func siteNote(_ sites: SiteSource, systemIsNew: Bool) -> some View {
        switch sites {
        case .existing:
            Label("Adds to the system already in this list; its sites and settings are not changed.", systemImage: "checkmark.circle")
                .foregroundStyle(.green)
        case let .copied(from, s):
            Label("This list doesn't have the system yet: it is created with \(s.count) site\(s.count == 1 ? "" : "s") (\(s.map(\.record.name).joined(separator: ", "))) copied from \"\(from)\".",
                  systemImage: "plus.circle")
                .foregroundStyle(.blue)
        case let .radioReference(s):
            Label("This list doesn't have the system yet: it is created with site \"\(s.name)\" (\(s.frequencies.count) control channel\(s.frequencies.count == 1 ? "" : "s") from RadioReference).",
                  systemImage: "plus.circle")
                .foregroundStyle(.blue)
        case .none:
            if systemIsNew {
                Label("This list doesn't have the system and no site could be found to give it (not in your other lists, not on RadioReference). Choose a list that already has \(system).",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    private func apply(_ plan: Plan) {
        var copy: [FavSite] = []
        if case let .copied(_, s) = plan.sites { copy = s }
        let listID = favorites.programHeard(plan.trunk, into: targetListID, newListName: newListName, copySites: copy)
        targetListID = listID
        let name = favorites.list(listID)?.name ?? "the list"
        step = .done("Added \(plan.preview.talkgroupCount) talkgroups to \(name) ▸ \(plan.trunk.name). They are in ScannerDeck's copy of your favorites, not on the card yet.")
    }

    // MARK: Step 3: done

    private func doneStep(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text(message).multilineTextAlignment(.center).frame(maxWidth: 560)
            Text("Save to Card writes every unsaved favorites edit to the SD card, after copying the current files to Backups. Then, on the scanner, turn ID Search off so it only scans favorites.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
            if let status = favorites.statusMessage { Text(status).font(.caption).foregroundStyle(.secondary) }
            if let error = favorites.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Review in Favorites Later") { dismiss() }
                Button("Save to Card Now") { favorites.save(); if !favorites.isDirty { dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!favorites.isDirty || favorites.directory == nil)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: State

    private var suggestedIDs: Set<String> { Set(candidates.filter(\.isSuggested).map(\.tgid)) }

    /// Rebuilds the plan and resets the picks to the suggestions.
    private func recompute() {
        candidates = activity.heardCandidates(system: system, site: site, window: window, rules: rules,
                                              favoritesTGIDs: favorites.heardProgrammedTGIDs(system: system))
        picked = suggestedIDs
    }

    private func defaultTargetList() -> UUID? {
        favorites.lists.first { favorites.heardTargetSystem(list: $0.id, system: system) != nil }?.id
    }

    private func loadCatalogIfNeeded() {
        guard activity.catalog(for: system) == nil, let id = activity.rrSystemID(for: system), rr.hasCredentials else { return }
        loadingCatalog = true
        Task {
            await activity.loadCatalog(id, using: rr.client, quiet: true)
            loadingCatalog = false
            // Keep the user's picks; only refresh names/service types.
            let keep = picked
            recompute()
            picked = keep.intersection(candidates.filter { !$0.verdict.isBlocked }.map(\.tgid))
        }
    }

    private func pickBinding(_ c: HeardCandidate) -> Binding<Bool> {
        Binding(get: { picked.contains(c.tgid) && !c.verdict.isBlocked },
                set: { on in if on { picked.insert(c.tgid) } else { picked.remove(c.tgid) } })
    }

    private func renameBinding(_ c: HeardCandidate) -> Binding<String> {
        Binding(get: { renames[c.tgid] ?? c.channelName },
                set: { v in renames[c.tgid] = v == c.channelName ? nil : String(v.prefix(64)) })
    }

    /// `original` is the suggested department name, so the row keeps its identity while typing.
    private func departmentRenameBinding(_ original: String) -> Binding<String> {
        Binding(get: { departmentRenames[original] ?? original },
                set: { v in departmentRenames[original] = v.isEmpty || v == original ? nil : String(v.prefix(64)) })
    }
}
