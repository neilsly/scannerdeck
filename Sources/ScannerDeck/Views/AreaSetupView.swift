import ScannerKit
import SwiftUI

/// "Program My Area": ZIP → system → site → talkgroups → program.
struct AreaSetupView: View {
    @EnvironmentObject private var rr: RadioReferenceStore
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var area: AreaSetupStore
    @Environment(\.openSettings) private var openSettings
    @State private var targetListID: UUID?
    @State private var resultMessage: String?

    var body: some View {
        Group {
            if !rr.hasCredentials {
                VStack(spacing: 12) {
                    Image(systemName: "key").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("RadioReference account needed").font(.title2)
                    Text("Add your RadioReference Premium username, password and API key in Settings.")
                        .foregroundStyle(.secondary)
                    Button("Open Settings…") { openSettings() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    locationBar
                    Divider()
                    if let planner = area.planner {
                        HSplitView {
                            SitePane(planner: planner)
                                .frame(minWidth: 280, idealWidth: 340, maxWidth: 460)
                            TalkgroupPane(planner: planner)
                                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                        }
                        Divider()
                        programBar(planner)
                    } else {
                        placeholder
                    }
                }
            }
        }
        .navigationTitle("Program My Area")
        .navigationSubtitle(area.busy ?? area.placeDescription ?? "")
        .alert("Error", isPresented: Binding(get: { area.errorMessage != nil }, set: { if !$0 { area.errorMessage = nil } })) {
            Button("OK") {}
        } message: { Text(area.errorMessage ?? "") }
        .alert("Programmed", isPresented: Binding(get: { resultMessage != nil }, set: { if !$0 { resultMessage = nil } })) {
            Button("OK") {}
        } message: { Text(resultMessage ?? "") }
    }

    // MARK: Step 1: ZIP + system

    private var locationBar: some View {
        HStack(spacing: 12) {
            StepLabel(number: 1, title: "Where do you listen?")
            TextField("ZIP code", text: $area.zip)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
                .onSubmit { Task { await area.lookup(using: rr.client) } }
            Button("Find") { Task { await area.lookup(using: rr.client) } }
                .disabled(area.zip.trimmingCharacters(in: .whitespaces).count != 5 || area.busy != nil)
            if let place = area.placeDescription {
                Label(place, systemImage: "mappin.and.ellipse").foregroundStyle(.secondary)
            }
            Spacer()
            if let county = area.county {
                if county.systems.isEmpty {
                    Text("No trunked systems listed for this county").foregroundStyle(.secondary)
                } else {
                    Picker("System", selection: Binding(
                        get: { area.systemID },
                        set: { id in if let id { Task { await area.selectSystem(id, using: rr.client) } } }
                    )) {
                        if area.systemID == nil { Text("Choose a system…").tag(Int?.none) }
                        ForEach(county.systems) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                    .frame(maxWidth: 320)
                }
            }
            if area.busy != nil { ProgressView().controlSize(.small) }
        }
        .padding(10)
    }

    @ViewBuilder
    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "location.magnifyingglass").font(.system(size: 44)).foregroundStyle(.secondary)
            if area.county == nil {
                Text("Enter the ZIP code where you use the scanner").font(.title3)
                Text("ScannerDeck finds the trunked systems that cover it, picks the nearest site, and suggests the talkgroups for your area.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            } else if area.busy != nil {
                ProgressView(area.busy ?? "")
            } else {
                Text("Choose a trunked system above").font(.title3)
                Text("Statewide systems (like MPSCS) are listed alongside local ones.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Step 4: program

    private func programBar(_ planner: AreaPlanner) -> some View {
        let tgCount = area.talkgroupIDs.intersection(planner.eligibleTalkgroups(includePartial: area.includePartial).map(\.id)).count
        let sites = planner.rankedSites().filter { area.siteIDs.contains($0.id) }
        let controlCount = sites.reduce(0) { $0 + $1.site.importSite(controlOnly: true).frequencies.count }
        return HStack(spacing: 12) {
            StepLabel(number: 4, title: "Program")
            VStack(alignment: .leading, spacing: 2) {
                Text("\(sites.count) site\(sites.count == 1 ? "" : "s") (\(controlCount) control channel\(controlCount == 1 ? "" : "s")), \(tgCount) talkgroup\(tgCount == 1 ? "" : "s")")
                    .font(.callout)
                if sites.isEmpty {
                    Label("Pick at least one site", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            if favorites.directory == nil {
                Text("Load the SD card in Favorites first").foregroundStyle(.secondary)
            } else {
                Picker("Into", selection: $targetListID) {
                    Text("New list").tag(UUID?.none)
                    ForEach(favorites.lists) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .frame(maxWidth: 240)
            }
            Button("Program") { program(planner) }
                .keyboardShortcut(.defaultAction)
                .disabled(favorites.directory == nil || sites.isEmpty || tgCount == 0)
        }
        .padding(10)
    }

    private func program(_ planner: AreaPlanner) {
        guard let trunk = area.makeImport() else { return }
        let listName = area.zipInfo?.city.isEmpty == false ? area.zipInfo!.city : (area.county?.name ?? "My Area")
        let listID = targetListID ?? favorites.addList(named: String(listName.prefix(32)))
        favorites.importSystems(into: listID) { builder in [builder.build(trunk)] }
        targetListID = listID
        let tgs = trunk.groups.reduce(0) { $0 + $1.items.count }
        resultMessage = "Added \(trunk.name) with \(trunk.sites.count) site(s) and \(tgs) talkgroups to \(favorites.list(listID)?.name ?? "the list"). Anything already there was kept, not duplicated. Review it under Favorites, then choose Save to Card."
    }
}

struct StepLabel: View {
    let number: Int
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Text("\(number)")
                .font(.caption.bold())
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor))
                .foregroundStyle(.white)
            Text(title).font(.headline)
        }
    }
}

// MARK: - Step 2: site

private struct SitePane: View {
    let planner: AreaPlanner
    @EnvironmentObject private var area: AreaSetupStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                StepLabel(number: 2, title: "Site")
                Text("The tower site nearest you is picked. Only its control channels are programmed; the scanner follows them to the voice channels.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            Divider()
            List(planner.rankedSites()) { ranked in
                Toggle(isOn: Binding(
                    get: { area.siteIDs.contains(ranked.id) },
                    set: { on in if on { area.siteIDs.insert(ranked.id) } else { area.siteIDs.remove(ranked.id) } }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(ranked.site.site.name).lineLimit(1)
                            Spacer()
                            if let m = ranked.miles {
                                Text(String(format: "%.0f mi", m)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 4) {
                            if ranked.covers { Badge(text: "COVERS YOU", color: .green) }
                            if ranked.inCounty { Badge(text: "THIS COUNTY", color: .blue) }
                            if ranked.site.hasMarkedControlChannels {
                                Text("\(ranked.site.controlFrequencies.count) control ch")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("no control ch marked: all \(ranked.site.site.frequencies.count) freqs")
                                    .font(.caption).foregroundStyle(.orange)
                                    .help("RadioReference doesn't mark this site's control channels, so every frequency is programmed.")
                            }
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }
}

// MARK: - Step 3: talkgroups

private struct TalkgroupPane: View {
    let planner: AreaPlanner
    @EnvironmentObject private var area: AreaSetupStore
    @State private var filter = ""
    @State private var suggestedOnly = false

    var body: some View {
        let eligible = planner.eligibleTalkgroups(includePartial: area.includePartial)
        let suggested = planner.suggestedCategoryIDs()
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    StepLabel(number: 3, title: "Talkgroups")
                    Spacer()
                    Button("Use Suggestions") { area.applySuggestions() }
                    Button("Clear") { area.talkgroupIDs.removeAll() }
                }
                serviceChips
                HStack {
                    TextField("Search name, description or TGID", text: $filter).textFieldStyle(.roundedBorder)
                    Toggle("Suggested categories only", isOn: $suggestedOnly).toggleStyle(.checkbox)
                }
                HStack(spacing: 16) {
                    Toggle(isOn: $area.includePartial) {
                        Label("Include partly encrypted talkgroups", systemImage: "lock.open.fill")
                    }
                    .toggleStyle(.checkbox)
                    .help("These are sometimes in the clear (\(planner.partlyEncryptedCount) in this system).")
                    if planner.fullyEncryptedCount > 0 {
                        Label("\(planner.fullyEncryptedCount) fully encrypted talkgroups left out", systemImage: "lock.fill")
                            .font(.caption).foregroundStyle(.secondary)
                            .help("They can't be heard, so they're never programmed.")
                    }
                }
            }
            .padding(10)
            Divider()
            list(eligible: eligible, suggested: suggested)
        }
    }

    private var serviceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(planner.serviceTypes(includePartial: area.includePartial), id: \.id) { type in
                    let picked = type.talkgroupIDs.filter(area.talkgroupIDs.contains).count
                    let all = picked == type.talkgroupIDs.count
                    Button { area.toggleServiceType(type.talkgroupIDs) } label: {
                        Text("\(type.name) \(picked)/\(type.talkgroupIDs.count)")
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(all ? Color.accentColor.opacity(0.85) : (picked > 0 ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.15))))
                            .foregroundStyle(all ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .help(all ? "Deselect all \(type.name) talkgroups" : "Select all \(type.name) talkgroups")
                }
            }
        }
    }

    private func list(eligible: [RRTalkgroupItem], suggested: Set<Int>) -> some View {
        let visible = eligible.filter { tg in
            (!suggestedOnly || suggested.contains(tg.categoryId)) && (filter.isEmpty
                || tg.alpha.localizedCaseInsensitiveContains(filter)
                || tg.description.localizedCaseInsensitiveContains(filter)
                || tg.talkgroup.tgid.hasPrefix(filter))
        }
        let known = Set(planner.catalog.categories.map(\.id))
        var sections: [(category: RRTalkgroupCategory, items: [RRTalkgroupItem])] = planner.catalog.categories.compactMap { cat in
            let items = visible.filter { $0.categoryId == cat.id }
            return items.isEmpty ? nil : (cat, items)
        }
        let other = visible.filter { !known.contains($0.categoryId) }
        if !other.isEmpty { sections.append((RRTalkgroupCategory(id: -1, name: "Other"), other)) }
        // Suggested categories first, otherwise RadioReference order.
        sections = sections.filter { suggested.contains($0.category.id) } + sections.filter { !suggested.contains($0.category.id) }

        return List {
            if sections.isEmpty { Text("No matching talkgroups").foregroundStyle(.secondary) }
            ForEach(sections, id: \.category.id) { section in
                SwiftUI.Section {
                    ForEach(section.items) { tg in row(tg) }
                } header: {
                    HStack {
                        Toggle(isOn: groupBinding(section.items.map(\.id))) {
                            Text("\(section.category.name)  (\(section.items.count))")
                        }
                        .toggleStyle(.checkbox)
                        if let reason = planner.suggestionReason(for: section.category) {
                            Badge(text: reason.uppercased(), color: .green)
                        }
                    }
                }
            }
        }
    }

    private func row(_ tg: RRTalkgroupItem) -> some View {
        Toggle(isOn: groupBinding([tg.id])) {
            HStack {
                Text(tg.alpha.isEmpty ? tg.talkgroup.name : tg.alpha).fontWeight(.medium).frame(width: 150, alignment: .leading)
                Text(tg.description).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(ServiceType.name(for: tg.talkgroup.serviceType)).font(.caption).foregroundStyle(.secondary)
                if tg.encryption == .partial {
                    Image(systemName: "lock.open.fill").foregroundStyle(.orange).help("Partly encrypted: sometimes in the clear")
                }
                Text(tg.talkgroup.tgid).monospacedDigit().foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func groupBinding(_ ids: [Int]) -> Binding<Bool> {
        Binding(
            get: { !ids.isEmpty && ids.allSatisfy(area.talkgroupIDs.contains) },
            set: { on in if on { area.talkgroupIDs.formUnion(ids) } else { area.talkgroupIDs.subtract(ids) } }
        )
    }
}
