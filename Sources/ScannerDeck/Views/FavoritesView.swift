import ScannerKit
import SwiftUI

enum FavNode: Hashable {
    case list(UUID)
    case system(UUID, UUID)
    case site(UUID, UUID, UUID)
    case department(UUID, UUID, UUID)
}

struct TreeItem: Identifiable, Hashable {
    let id: FavNode
    let title: String
    let icon: String
    let avoided: Bool
    var children: [TreeItem]?
}

struct FavoritesView: View {
    @EnvironmentObject private var store: FavoritesStore
    @EnvironmentObject private var scanner: ScannerController
    @State private var selection: FavNode?
    @State private var newListName = ""
    @State private var showNewList = false

    var body: some View {
        Group {
            if store.directory == nil {
                emptyState
            } else {
                HSplitView {
                    tree.frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                    detail.frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Favorites")
        .navigationSubtitle(store.directory?.path ?? "")
        .toolbar { toolbar }
        .onAppear { store.autodetect() }
        .sheet(isPresented: $showNewList) {
            NameSheet(title: "New Favorites List", name: $newListName) {
                selection = .list(store.addList(named: newListName))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "sdcard").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("No SD card loaded").font(.title2)
            Text("Connect the SDS100 by USB and choose Mass Storage on the scanner, or insert its microSD card in a reader. ScannerDeck looks for BCDx36HP/favorites_lists.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
            if scanner.usbSwitch == .toMassStorage {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the scanner's SD card to mount…").foregroundStyle(.secondary)
                }
            } else if scanner.isConnected {
                Button("Reboot Scanner into SD Card Mode") { scanner.switchToMassStorage() }
                    .disabled(!scanner.canSwitchToMassStorage)
            }
            HStack {
                Button("Detect Card") { store.autodetect() }
                Button("Choose Folder…") { store.chooseFolder() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if let until = scanner.massStorageUntil, store.directory != nil {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let left = max(0, Int(until.timeIntervalSinceNow))
                    Text("Scanner returns to serial in \(left / 60):\(String(format: "%02d", left % 60))")
                        .font(.caption).monospacedDigit().foregroundStyle(left < 120 ? .orange : .secondary)
                }
                .help("After this the scanner reboots into Serial mode on its own. Save before then.")
            }
            Button { scanner.switchToSerial(favorites: store) } label: { Label("Reboot into Serial Mode", systemImage: "cable.connector") }
                .help("Eject the SD card and reboot the scanner into Serial Port mode")
                .disabled(store.directory == nil || !scanner.canSwitchToSerial)
            Button { store.chooseFolder() } label: { Label("Open", systemImage: "folder") }
            Button { newListName = "New List"; showNewList = true } label: { Label("New List", systemImage: "star.badge.plus") }
                .disabled(store.directory == nil)
            Button { store.revealBackups() } label: { Label("Backups", systemImage: "clock.arrow.circlepath") }
            Button { store.revert() } label: { Label("Revert", systemImage: "arrow.uturn.backward") }
                .disabled(!store.isDirty)
            Button { store.save() } label: { Label("Save to Card", systemImage: "square.and.arrow.down") }
                .disabled(!store.isDirty)
        }
    }

    // MARK: Tree

    private var items: [TreeItem] {
        store.lists.map { list in
            TreeItem(id: .list(list.id), title: list.name.isEmpty ? list.filename : list.name, icon: "star.fill", avoided: false,
                     children: list.document.systems.map { sys in
                         var kids: [TreeItem] = sys.sites.map {
                             TreeItem(id: .site(list.id, sys.id, $0.id), title: $0.record.name, icon: "antenna.radiowaves.left.and.right",
                                      avoided: $0.record.avoided, children: nil)
                         }
                         kids += sys.departments.map {
                             TreeItem(id: .department(list.id, sys.id, $0.id), title: $0.record.name, icon: "folder",
                                      avoided: $0.record.avoided, children: nil)
                         }
                         return TreeItem(id: .system(list.id, sys.id), title: sys.record.name,
                                         icon: sys.isTrunk ? "point.3.connected.trianglepath.dotted" : "dot.radiowaves.right",
                                         avoided: sys.record.avoided, children: kids.isEmpty ? nil : kids)
                     })
        }
    }

    private var tree: some View {
        List(items, children: \.children, selection: $selection) { item in
            Label(item.title.isEmpty ? "(unnamed)" : item.title, systemImage: item.icon)
                .strikethrough(item.avoided)
                .foregroundStyle(item.avoided ? .secondary : .primary)
                .contextMenu { contextMenu(for: item.id) }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func contextMenu(for node: FavNode) -> some View {
        switch node {
        case let .list(l):
            Button("Add Conventional System") { if let s = store.addSystem(to: l, trunk: false) { selection = .system(l, s) } }
            Button("Add Trunked System") { if let s = store.addSystem(to: l, trunk: true) { selection = .system(l, s) } }
            Divider()
            Button("Delete List", role: .destructive) { selection = nil; store.removeList(l) }
        case let .system(l, s):
            Button("Add Department") { if let d = store.addDepartment(l, s) { selection = .department(l, s, d) } }
            if store.system(l, s)?.isTrunk == true {
                Button("Add Site") { if let t = store.addSite(l, s) { selection = .site(l, s, t) } }
            }
            Divider()
            Button("Delete System", role: .destructive) { selection = nil; store.removeSystem(l, s) }
        case let .site(l, s, t):
            Button("Delete Site", role: .destructive) { selection = nil; store.removeSite(l, s, t) }
        case let .department(l, s, d):
            Button("Delete Department", role: .destructive) { selection = nil; store.removeDepartment(l, s, d) }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case let .list(l):
            if let binding = store.listBinding(l) { ListDetail(list: binding) } else { placeholder }
        case let .system(l, s):
            if let binding = store.systemBinding(l, s) {
                SystemDetail(system: binding,
                             addDepartment: { if let d = store.addDepartment(l, s) { selection = .department(l, s, d) } },
                             addSite: { if let t = store.addSite(l, s) { selection = .site(l, s, t) } })
            } else { placeholder }
        case let .department(l, s, d):
            if let binding = store.departmentBinding(l, s, d), let sys = store.system(l, s) {
                DepartmentDetail(department: binding, isTrunk: sys.isTrunk, addChannel: { _ = store.addChannel(l, s, d) })
                    .id(d)
            } else { placeholder }
        case let .site(l, s, t):
            if let binding = store.siteBinding(l, s, t) {
                SiteDetail(site: binding, addFrequency: { store.addSiteFrequency(l, s, t) }).id(t)
            } else { placeholder }
        case nil:
            placeholder
        }
    }

    private var placeholder: some View {
        Text("Select a favorites list, system, site or department.\nRight-click items in the tree to add or delete.")
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Detail panes

struct ListDetail: View {
    @Binding var list: LoadedList

    var body: some View {
        Form {
            TextField("Name", text: $list.name)
            LabeledContent("File", value: list.filename)
            LabeledContent("Systems", value: "\(list.document.systems.count)")
            LabeledContent("Channels", value: "\(list.document.systems.reduce(0) { $0 + $1.channelCount })")
            DisclosureGroup("Advanced (F-List columns)") {
                RawFieldsEditor(record: $list.entry)
            }
        }
        .formStyle(.grouped)
    }
}

struct SystemDetail: View {
    @Binding var system: FavSystem
    let addDepartment: () -> Void
    let addSite: () -> Void

    static let trunkTypes = ["P25Standard", "P25OneFrequency", "Motorola", "Edacs", "EdacsSCAT", "Ltr", "MotoTrbo", "DmrOneFrequency", "Nxdn", "NxdnOneFrequency"]

    var body: some View {
        Form {
            TextField("Name", text: $system.record.name)
            Toggle("Avoid", isOn: $system.record.avoided)
            if system.isTrunk {
                EditablePicker(title: "Trunk Type", value: $system.record.systemType, options: Self.trunkTypes)
                LabeledContent("Sites", value: "\(system.sites.count)")
            }
            LabeledContent("Departments", value: "\(system.departments.count)")
            LabeledContent("Channels", value: "\(system.channelCount)")
            HStack {
                Button("Add Department", action: addDepartment)
                if system.isTrunk { Button("Add Site", action: addSite) }
            }
            DisclosureGroup("Advanced (all columns)") {
                RawFieldsEditor(record: $system.record)
            }
        }
        .formStyle(.grouped)
    }
}

struct DepartmentDetail: View {
    @Binding var department: FavDepartment
    let isTrunk: Bool
    let addChannel: () -> Void
    @State private var selection = Set<HPERecord.ID>()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Department name", text: $department.record.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                Toggle("Avoid", isOn: $department.record.avoided)
            }
            .padding(10)
            Divider()
            if isTrunk {
                TalkgroupTable(rows: $department.channels, selection: $selection)
            } else {
                ChannelTable(rows: $department.channels, selection: $selection)
            }
            Divider()
            HStack {
                Button { addChannel() } label: { Label(isTrunk ? "Add Talkgroup" : "Add Channel", systemImage: "plus") }
                Button(role: .destructive) {
                    department.channels.removeAll { selection.contains($0.id) }
                    selection.removeAll()
                } label: { Label("Delete", systemImage: "minus") }
                    .disabled(selection.isEmpty)
                Button { setAvoid(true) } label: { Text("Avoid") }.disabled(selection.isEmpty)
                Button { setAvoid(false) } label: { Text("Unavoid") }.disabled(selection.isEmpty)
                Spacer()
                Text("\(department.channels.count) \(isTrunk ? "talkgroups" : "channels")").foregroundStyle(.secondary)
            }
            .padding(8)
            if selection.count == 1, let id = selection.first {
                Divider()
                DisclosureGroup("Advanced (all columns of selected row)") {
                    ScrollView { RawFieldsEditor(record: rowBinding($department.channels, id)) }.frame(maxHeight: 200)
                }
                .padding(8)
            }
        }
    }

    private func setAvoid(_ on: Bool) {
        for i in department.channels.indices where selection.contains(department.channels[i].id) {
            department.channels[i].avoided = on
        }
    }
}

struct SiteDetail: View {
    @Binding var site: FavSite
    let addFrequency: () -> Void
    @State private var selection = Set<HPERecord.ID>()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Site name", text: $site.record.name)
                Toggle("Avoid", isOn: $site.record.avoided)
                LabeledContent("Location", value: "\(site.record.latitude), \(site.record.longitude)  range \(site.record.range) mi")
                DisclosureGroup("Advanced (all columns)") { RawFieldsEditor(record: $site.record) }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 260)
            Table(site.frequencies, selection: $selection) {
                TableColumn("Frequency (MHz)") { r in FrequencyCell(record: rowBinding($site.frequencies, r.id)) }
                TableColumn("LCN") { r in TextField("", text: rowBinding($site.frequencies, r.id).lcn) }.width(80)
            }
            HStack {
                Button { addFrequency() } label: { Label("Add Frequency", systemImage: "plus") }
                Button(role: .destructive) {
                    site.frequencies.removeAll { selection.contains($0.id) }
                    selection.removeAll()
                } label: { Label("Delete", systemImage: "minus") }
                    .disabled(selection.isEmpty)
                Spacer()
            }
            .padding(8)
        }
    }
}

// MARK: - Tables

struct ChannelTable: View {
    @Binding var rows: [HPERecord]
    @Binding var selection: Set<HPERecord.ID>

    static let modulations = ["AUTO", "AM", "FM", "NFM", "WFM", "FMB"]

    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("Avoid") { r in AvoidCell(record: rowBinding($rows, r.id)) }.width(44)
            TableColumn("Name") { r in TextField("", text: rowBinding($rows, r.id).name) }
            TableColumn("Frequency (MHz)") { r in FrequencyCell(record: rowBinding($rows, r.id)) }.width(min: 110, ideal: 120)
            TableColumn("Mod") { r in EditablePicker(title: "", value: rowBinding($rows, r.id).modulation, options: Self.modulations) }
                .width(min: 80, ideal: 90)
            TableColumn("Tone / NAC") { r in TextField("TONE=C156.7", text: rowBinding($rows, r.id).audioOption) }
                .width(min: 90, ideal: 110)
            TableColumn("Service") { r in ServiceCell(record: rowBinding($rows, r.id)) }.width(min: 110, ideal: 130)
        }
    }
}

struct TalkgroupTable: View {
    @Binding var rows: [HPERecord]
    @Binding var selection: Set<HPERecord.ID>

    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("Avoid") { r in AvoidCell(record: rowBinding($rows, r.id)) }.width(44)
            TableColumn("Name") { r in TextField("", text: rowBinding($rows, r.id).name) }
            TableColumn("TGID") { r in TextField("", text: rowBinding($rows, r.id).tgid).monospaced() }.width(min: 70, ideal: 90)
            TableColumn("Audio") { r in
                EditablePicker(title: "", value: rowBinding($rows, r.id).tgidAudioType, options: ["ALL", "ANALOG", "DIGITAL"])
            }
            .width(min: 90, ideal: 100)
            TableColumn("Service") { r in ServiceCell(record: rowBinding($rows, r.id)) }.width(min: 110, ideal: 130)
        }
    }
}

/// A binding to a single row located by id (safe across insertions/deletions).
@MainActor
func rowBinding(_ rows: Binding<[HPERecord]>, _ id: HPERecord.ID) -> Binding<HPERecord> {
    let fallback = rows.wrappedValue.first { $0.id == id } ?? HPERecord(type: "", fields: [])
    return Binding(
        get: { rows.wrappedValue.first { $0.id == id } ?? fallback },
        set: { new in
            if let i = rows.wrappedValue.firstIndex(where: { $0.id == id }) { rows.wrappedValue[i] = new }
        }
    )
}

struct AvoidCell: View {
    @Binding var record: HPERecord
    var body: some View {
        Toggle("", isOn: $record.avoided).labelsHidden().toggleStyle(.checkbox)
    }
}

struct FrequencyCell: View {
    @Binding var record: HPERecord
    var body: some View {
        TextField("", value: $record.frequencyMHz, format: .number.precision(.fractionLength(4 ... 6)).grouping(.never))
            .monospacedDigit()
    }
}

struct ServiceCell: View {
    @Binding var record: HPERecord
    var body: some View {
        Picker("", selection: $record.serviceType) {
            if !ServiceType.all.contains(where: { $0.id == record.serviceType }) {
                Text(ServiceType.name(for: record.serviceType)).tag(record.serviceType)
            }
            ForEach(ServiceType.all, id: \.id) { Text($0.name).tag($0.id) }
        }
        .labelsHidden()
    }
}

/// Picker that also preserves (and shows) values not in `options`.
struct EditablePicker: View {
    let title: String
    @Binding var value: String
    let options: [String]

    var body: some View {
        Picker(title, selection: $value) {
            if !options.contains(value) { Text(value.isEmpty ? "—" : value).tag(value) }
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden(title.isEmpty)
    }
}

private extension View {
    @ViewBuilder func labelsHidden(_ hidden: Bool) -> some View {
        if hidden { labelsHidden() } else { self }
    }
}

/// Editor for every raw column of a record — an escape hatch for settings this app doesn't model.
struct RawFieldsEditor: View {
    @Binding var record: HPERecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.type).font(.caption.bold())
            ForEach(record.fields.indices, id: \.self) { i in
                HStack {
                    Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                    TextField("", text: Binding(get: { record[safe: i] }, set: { record[safe: i] = $0 }))
                        .font(.system(.callout, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }
}

struct NameSheet: View {
    let title: String
    @Binding var name: String
    let onCreate: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { onCreate(); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}
