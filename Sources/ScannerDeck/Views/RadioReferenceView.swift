import ScannerKit
import SwiftUI

struct RadioReferenceView: View {
    @EnvironmentObject private var rr: RadioReferenceStore
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.openSettings) private var openSettings
    @State private var zip = ""
    @State private var countyFilter = ""
    @State private var targetListID: UUID?
    @State private var newListName = ""
    @State private var importSummary: String?

    var body: some View {
        Group {
            if !rr.hasCredentials {
                VStack(spacing: 12) {
                    Image(systemName: "key").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("RadioReference account needed").font(.title2)
                    Text("Add your RadioReference Premium username, password and Web Service API key in Settings.")
                        .foregroundStyle(.secondary)
                    Button("Open Settings…") { openSettings() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    locationPane.frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
                    countyPane.frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("RadioReference")
        .navigationSubtitle(rr.busy ?? "")
        .task { if rr.hasCredentials { await rr.loadStates() } }
        .alert("Import complete", isPresented: Binding(get: { importSummary != nil }, set: { if !$0 { importSummary = nil } })) {
            Button("OK") {}
        } message: { Text(importSummary ?? "") }
    }

    // MARK: Left: state / county picker

    private var locationPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("ZIP code", text: $zip)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await rr.lookupZip(zip) } }
                Button("Go") { Task { await rr.lookupZip(zip) } }.disabled(zip.count < 5)
            }
            Picker("State", selection: $rr.selectedStateID) {
                Text("Choose a state").tag(Int?.none)
                ForEach(rr.states) { Text($0.name).tag(Int?.some($0.id)) }
            }
            TextField("Filter counties", text: $countyFilter).textFieldStyle(.roundedBorder)
            List(filteredCounties, selection: $rr.selectedCountyID) { county in
                Text(county.name).tag(county.id)
            }
            .listStyle(.bordered)
            if rr.busy != nil { ProgressView().controlSize(.small) }
        }
        .padding(10)
    }

    private var filteredCounties: [RRCounty] {
        countyFilter.isEmpty ? rr.counties : rr.counties.filter { $0.name.localizedCaseInsensitiveContains(countyFilter) }
    }

    // MARK: Right: county contents + import

    @ViewBuilder
    private var countyPane: some View {
        if let county = rr.county {
            VStack(spacing: 0) {
                HSplitView {
                    sourceList(county).frame(minWidth: 220, idealWidth: 280, maxWidth: 380)
                    Group {
                        switch rr.source {
                        case let .system(id)?: TrunkPicker(systemID: id)
                        case let .subcategory(id)?: ConventionalPicker(subcategoryID: id)
                        case nil:
                            Text("Choose a system or category to pick talkgroups or channels.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                importBar
            }
        } else {
            Text("Pick a state and county, or enter a ZIP code.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sourceList(_ county: RRCountyInfo) -> some View {
        List(selection: $rr.source) {
            SwiftUI.Section("Trunked Systems") {
                if county.systems.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(county.systems) { sys in
                    sourceRow(sys.name, icon: "point.3.connected.trianglepath.dotted", source: .system(sys.id))
                }
            }
            ForEach(county.categories) { cat in
                SwiftUI.Section(cat.name) {
                    ForEach(cat.subcategories) { sub in
                        sourceRow(sub.name, icon: "folder", source: .subcategory(sub.id))
                    }
                }
            }
        }
    }

    private func sourceRow(_ name: String, icon: String, source: RRSource) -> some View {
        HStack {
            Label(name, systemImage: icon)
            Spacer()
            let n = rr.pickedCount(source)
            if n > 0 {
                Text("\(n)").font(.caption.bold()).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.25)))
            }
        }
        .tag(source)
    }

    private var importBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectionSummary).font(.callout)
                if !rr.systemsMissingSites.isEmpty {
                    Label("Pick at least one site for \(rr.systemsMissingSites.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if rr.selectionCount > 0 {
                Button("Clear") { rr.clearPicks() }
            }
            Spacer()
            if favorites.directory == nil {
                Text("Load the SD card in Favorites first").foregroundStyle(.secondary)
            } else {
                Picker("Import into", selection: $targetListID) {
                    Text("New list").tag(UUID?.none)
                    ForEach(favorites.lists) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .frame(maxWidth: 260)
            }
            Button("Import") { runImport() }
                .disabled(rr.selectionCount == 0 || favorites.directory == nil || !rr.systemsMissingSites.isEmpty)
                .keyboardShortcut(.defaultAction)
        }
        .padding(10)
    }

    private var selectionSummary: String {
        var parts: [String] = []
        if rr.talkgroupCount > 0 { parts.append("\(rr.talkgroupCount) talkgroup\(rr.talkgroupCount == 1 ? "" : "s")") }
        if rr.channelCount > 0 { parts.append("\(rr.channelCount) channel\(rr.channelCount == 1 ? "" : "s")") }
        return parts.isEmpty ? "Nothing picked" : parts.joined(separator: ", ") + " picked"
    }

    private func runImport() {
        guard let county = rr.county else { return }
        let (conventional, trunks) = rr.buildImport()
        let listID = targetListID ?? favorites.addList(named: String(county.name.prefix(32)))
        favorites.importSystems(into: listID) { builder in
            var systems: [FavSystem] = []
            if let conventional { systems.append(builder.build(conventional)) }
            systems += trunks.map { builder.build($0) }
            return systems
        }
        targetListID = listID
        let listName = favorites.list(listID)?.name ?? "the list"
        importSummary = "Added \(selectionSummary.replacingOccurrences(of: " picked", with: "")) to \(listName). Systems already in the list were added to rather than duplicated. Review them under Favorites, then choose Save to Card."
        rr.clearPicks()
    }
}

// MARK: - Pickers

/// Binding that adds/removes `ids` from a picked set stored in the store.
@MainActor
private func pickBinding(_ rr: RadioReferenceStore, _ keyPath: ReferenceWritableKeyPath<RadioReferenceStore, [Int: Set<Int>]>,
                         _ key: Int, _ ids: [Int]) -> Binding<Bool>
{
    Binding(
        get: { !ids.isEmpty && ids.allSatisfy { rr[keyPath: keyPath][key]?.contains($0) ?? false } },
        set: { on in
            var set = rr[keyPath: keyPath][key] ?? []
            if on { set.formUnion(ids) } else { set.subtract(ids) }
            rr[keyPath: keyPath][key] = set
        }
    )
}

private struct PickerHeader<Trailing: View>: View {
    let title: String
    @Binding var filter: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).lineLimit(1)
            HStack {
                TextField("Search name, description or ID", text: $filter).textFieldStyle(.roundedBorder)
                trailing
            }
        }
        .padding(10)
    }
}

/// Which encrypted talkgroups the picker hides.
enum EncryptionFilter: String, CaseIterable, Identifiable {
    case hideFull = "Hide fully encrypted"
    case hideAll = "Hide all encrypted"
    case showAll = "Show encrypted"

    var id: String { rawValue }

    func shows(_ e: RREncryption) -> Bool {
        switch self {
        case .showAll: return true
        case .hideFull: return e != .full
        case .hideAll: return e == .none
        }
    }
}

struct TrunkPicker: View {
    let systemID: Int
    @EnvironmentObject private var rr: RadioReferenceStore
    @State private var tab = 0
    @State private var filter = ""
    @State private var encryptionFilter = EncryptionFilter.hideFull

    var body: some View {
        if let catalog = rr.trunkCatalogs[systemID] {
            VStack(spacing: 0) {
                PickerHeader(title: catalog.name, filter: $filter) {
                    if tab == 0 {
                        Picker("Encrypted", selection: $encryptionFilter) {
                            ForEach(EncryptionFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .help(encryptionHelp(catalog))
                    }
                }
                Picker("", selection: $tab) {
                    Text("Talkgroups (\(rr.pickedTalkgroups[systemID]?.count ?? 0) of \(catalog.talkgroups.count))").tag(0)
                    Text("Sites (\(rr.pickedSites[systemID]?.count ?? 0) of \(catalog.sites.count))").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().padding([.horizontal, .bottom], 10)
                Divider()
                if tab == 0 { talkgroups(catalog) } else { sites(catalog) }
            }
        } else {
            ProgressView("Downloading system…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func visibleTalkgroups(_ catalog: RRTrunkCatalog) -> [RRTalkgroupItem] {
        catalog.talkgroups.filter { tg in
            encryptionFilter.shows(tg.encryption) && (filter.isEmpty
                || tg.alpha.localizedCaseInsensitiveContains(filter)
                || tg.description.localizedCaseInsensitiveContains(filter)
                || tg.talkgroup.tgid.hasPrefix(filter))
        }
    }

    private func talkgroups(_ catalog: RRTrunkCatalog) -> some View {
        let visible = visibleTalkgroups(catalog)
        let known = Set(catalog.categories.map(\.id))
        var sections: [(id: Int, name: String, items: [RRTalkgroupItem])] = catalog.categories.compactMap { cat in
            let items = visible.filter { $0.categoryId == cat.id }
            return items.isEmpty ? nil : (cat.id, cat.name, items)
        }
        let other = visible.filter { !known.contains($0.categoryId) }
        if !other.isEmpty { sections.append((-1, "Other", other)) }
        return List {
            if sections.isEmpty { Text("No matching talkgroups").foregroundStyle(.secondary) }
            ForEach(sections, id: \.id) { section in
                SwiftUI.Section {
                    ForEach(section.items) { tg in
                        Toggle(isOn: pickBinding(rr, \.pickedTalkgroups, systemID, [tg.id])) {
                            HStack {
                                Text(tg.alpha.isEmpty ? tg.talkgroup.name : tg.alpha).fontWeight(.medium).frame(width: 150, alignment: .leading)
                                Text(tg.description).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                switch tg.encryption {
                                case .full:
                                    Image(systemName: "lock.fill").foregroundStyle(.red)
                                        .help("Fully encrypted: can't be heard. Imported as Avoid.")
                                case .partial:
                                    Image(systemName: "lock.open.fill").foregroundStyle(.orange)
                                        .help("Partly encrypted: sometimes in the clear")
                                case .none:
                                    EmptyView()
                                }
                                Text(tg.talkgroup.tgid).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                } header: {
                    Toggle(isOn: pickBinding(rr, \.pickedTalkgroups, systemID, section.items.map(\.id))) {
                        Text("\(section.name)  (\(section.items.count))")
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private func encryptionHelp(_ catalog: RRTrunkCatalog) -> String {
        let full = catalog.talkgroups.filter { $0.encryption == .full }.count
        let partial = catalog.talkgroups.filter { $0.encryption == .partial }.count
        return "\(full) fully and \(partial) partly encrypted talkgroups in this system"
    }

    private func sites(_ catalog: RRTrunkCatalog) -> some View {
        let center = rr.county?.location
        let countyID = rr.county?.id ?? -1
        let distance: (RRSiteItem) -> Double? = { s in
            guard let center, let loc = s.site.location else { return nil }
            return RRMapping.miles(from: center, to: loc)
        }
        let visible = catalog.sites
            .filter { filter.isEmpty || $0.site.name.localizedCaseInsensitiveContains(filter) }
            .sorted { (distance($0) ?? .infinity) < (distance($1) ?? .infinity) }
        return List {
            Text("A trunked system needs the sites (towers) you're near. Sites in this county are picked for you.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(visible) { s in
                Toggle(isOn: pickBinding(rr, \.pickedSites, systemID, [s.id])) {
                    HStack {
                        Text(s.site.name).lineLimit(1)
                        if s.countyId == countyID {
                            Text("this county").font(.caption2).padding(.horizontal, 5)
                                .background(Capsule().fill(Color.green.opacity(0.25)))
                        }
                        Spacer()
                        Text("\(s.site.frequencies.count) freqs").font(.caption).foregroundStyle(.secondary)
                        if let d = distance(s) {
                            Text(String(format: "%.0f mi", d)).monospacedDigit().foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }
}

struct ConventionalPicker: View {
    let subcategoryID: Int
    @EnvironmentObject private var rr: RadioReferenceStore
    @State private var filter = ""

    var body: some View {
        if let catalog = rr.conventionalCatalogs[subcategoryID] {
            let visible = catalog.items.filter { item in
                filter.isEmpty || item.alpha.localizedCaseInsensitiveContains(filter)
                    || item.description.localizedCaseInsensitiveContains(filter)
                    || String(format: "%.4f", Double(item.channel.frequencyHz) / 1_000_000).hasPrefix(filter)
            }
            VStack(spacing: 0) {
                PickerHeader(title: catalog.subcategory.name, filter: $filter) {
                    Toggle("All", isOn: pickBinding(rr, \.pickedChannels, subcategoryID, visible.map(\.id)))
                        .toggleStyle(.checkbox)
                }
                Divider()
                List {
                    if visible.isEmpty { Text("No matching channels").foregroundStyle(.secondary) }
                    ForEach(visible) { item in
                        Toggle(isOn: pickBinding(rr, \.pickedChannels, subcategoryID, [item.id])) {
                            HStack {
                                Text(item.alpha.isEmpty ? item.channel.name : item.alpha).fontWeight(.medium).frame(width: 150, alignment: .leading)
                                Text(item.description).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                if !item.tone.isEmpty { Text(item.tone).font(.caption).foregroundStyle(.secondary) }
                                Text(String(format: "%.4f", Double(item.channel.frequencyHz) / 1_000_000))
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        } else {
            ProgressView("Downloading channels…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
