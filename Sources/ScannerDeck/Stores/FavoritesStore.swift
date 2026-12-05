import AppKit
import Foundation
import ScannerKit
import SwiftUI

struct LoadedList: Identifiable, Hashable {
    let id = UUID()
    var entry: HPERecord
    var document: FavoritesListDocument

    var name: String {
        get { entry.listName }
        set { entry.listName = newValue }
    }

    var filename: String { entry.listFilename }
}

@MainActor
final class FavoritesStore: ObservableObject {
    @Published private(set) var directory: URL?
    @Published var lists: [LoadedList] = [] {
        didSet { if !loading { isDirty = true } }
    }

    @Published private(set) var isDirty = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    private var config = FListConfig()
    private var originalFiles: Set<String> = []
    private var loading = false

    // MARK: Loading

    func autodetect() {
        guard directory == nil else { return }
        if let found = FavoritesFolder.mountedCards().first { load(found) }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the SD card (scanner in Mass Storage mode), its BCDx36HP folder, or a copy of favorites_lists."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let dir = FavoritesFolder.favoritesDirectory(for: url) else {
            errorMessage = "No favorites_lists folder found in \(url.path)."
            return
        }
        load(dir)
    }

    func load(_ dir: URL) {
        do {
            let loaded = try FavoritesFolder.load(dir)
            loading = true
            config = loaded.config
            lists = loaded.lists.map { LoadedList(entry: $0.entry, document: $0.document) }
            loading = false
            directory = dir
            originalFiles = Set(lists.map(\.filename))
            isDirty = false
            statusMessage = "Loaded \(lists.count) favorites list(s) from \(dir.path)"
        } catch {
            loading = false
            errorMessage = "Could not read favorites: \(error.localizedDescription)"
        }
    }

    /// Reloads from the scanner's card after it (re)mounts, unless there are unsaved edits.
    func reloadFromMountedCard() {
        guard !isDirty, let found = FavoritesFolder.mountedCards().first else { return }
        load(found)
    }

    /// Before the card is ejected: offers to save unsaved edits. Returns false if the user cancels.
    func confirmLeavingCard() -> Bool {
        guard isDirty, let directory, directory.path.hasPrefix("/Volumes/") else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to the SD card first?"
        alert.informativeText = "The card will be ejected so the scanner can return to Serial Port mode. Unsaved favorites edits will be lost."
        alert.addButton(withTitle: "Save and Switch")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !isDirty
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    /// Forgets a card that is about to be ejected.
    func unloadCard() {
        guard let directory, directory.path.hasPrefix("/Volumes/") else { return }
        loading = true
        lists = []
        config = FListConfig()
        loading = false
        isDirty = false
        originalFiles = []
        self.directory = nil
        statusMessage = nil
    }

    func revert() {
        if let directory { load(directory) }
    }

    func save() {
        guard let directory else { return }
        do {
            let backup = try FavoritesFolder.backup(directory)
            config.entries = lists.map(\.entry)
            var docs: [String: FavoritesListDocument] = [:]
            for list in lists { docs[list.filename] = list.document }
            let removed = Array(originalFiles.subtracting(docs.keys))
            try FavoritesFolder.save(directory: directory, config: config, documents: docs, removedFiles: removed)
            originalFiles = Set(docs.keys)
            isDirty = false
            statusMessage = "Saved. Backup of the previous files: \(backup.path)"
        } catch {
            errorMessage = "Save failed: \(error.localizedDescription)"
        }
    }

    func revealBackups() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScannerDeck/Backups")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        NSWorkspace.shared.open(support)
    }

    // MARK: Templates & builders

    /// The first existing record of each type — used so new records copy the layout already on the card.
    var templates: [String: HPERecord] {
        var out: [String: HPERecord] = [:]
        for list in lists {
            for r in list.document.records where out[r.type] == nil { out[r.type] = r }
        }
        return out
    }

    func builder(for listID: UUID) -> HPEBuilder {
        let maxId = lists.first { $0.id == listID }?.document.maxId ?? 0
        return HPEBuilder(nextId: maxId + 1, templates: templates)
    }

    // MARK: Lists

    @discardableResult
    func addList(named name: String) -> UUID {
        let filename = FavoritesFolder.nextFilename(existing: lists.map(\.filename) + Array(originalFiles))
        let entry = FListConfig.makeEntry(name: name, filename: filename, template: lists.first?.entry)
        let header = lists.first?.document.header ?? FavoritesListDocument.defaultHeader
        let format = lists.first?.document.format ?? TextFormat()
        let list = LoadedList(entry: entry, document: FavoritesListDocument(header: header, format: format))
        lists.append(list)
        return list.id
    }

    func removeList(_ id: UUID) {
        lists.removeAll { $0.id == id }
    }

    func importSystems(into listID: UUID, build: (inout HPEBuilder) -> [FavSystem]) {
        guard let li = lists.firstIndex(where: { $0.id == listID }) else { return }
        var b = builder(for: listID)
        for system in build(&b) {
            if let existing = lists[li].document.systems.firstIndex(where: { $0.isSameSystem(as: system) }) {
                lists[li].document.systems[existing].merge(system)
            } else {
                lists[li].document.systems.append(system)
            }
        }
    }

    // MARK: Lookup

    /// TGIDs already programmed for this trunked system in any loaded list, or nil when no
    /// card is loaded.
    func trunkTGIDs(forSystem system: String) -> Set<String>? {
        guard directory != nil else { return nil }
        var out = Set<String>()
        for list in lists {
            for sys in list.document.systems where sys.isTrunk && sys.record.name.caseInsensitiveCompare(system) == .orderedSame {
                for dept in sys.departments { out.formUnion(dept.channels.map { CallRecord.normalize(tgid: $0.tgid) }) }
            }
        }
        return out
    }

    func list(_ l: UUID) -> LoadedList? { lists.first { $0.id == l } }

    func system(_ l: UUID, _ s: UUID) -> FavSystem? {
        list(l)?.document.systems.first { $0.id == s }
    }

    func mutateSystem(_ l: UUID, _ s: UUID, _ body: (inout FavSystem) -> Void) {
        guard let li = lists.firstIndex(where: { $0.id == l }),
              let si = lists[li].document.systems.firstIndex(where: { $0.id == s }) else { return }
        body(&lists[li].document.systems[si])
    }

    func listBinding(_ l: UUID) -> Binding<LoadedList>? {
        guard let current = list(l) else { return nil }
        return Binding(
            get: { [weak self] in self?.list(l) ?? current },
            set: { [weak self] v in
                guard let self, let i = self.lists.firstIndex(where: { $0.id == l }) else { return }
                self.lists[i] = v
            }
        )
    }

    func systemBinding(_ l: UUID, _ s: UUID) -> Binding<FavSystem>? {
        guard let current = system(l, s) else { return nil }
        return Binding(
            get: { [weak self] in self?.system(l, s) ?? current },
            set: { [weak self] v in self?.mutateSystem(l, s) { $0 = v } }
        )
    }

    func departmentBinding(_ l: UUID, _ s: UUID, _ d: UUID) -> Binding<FavDepartment>? {
        guard let current = system(l, s)?.departments.first(where: { $0.id == d }) else { return nil }
        return Binding(
            get: { [weak self] in self?.system(l, s)?.departments.first { $0.id == d } ?? current },
            set: { [weak self] v in
                self?.mutateSystem(l, s) { sys in
                    if let i = sys.departments.firstIndex(where: { $0.id == d }) { sys.departments[i] = v }
                }
            }
        )
    }

    func siteBinding(_ l: UUID, _ s: UUID, _ site: UUID) -> Binding<FavSite>? {
        guard let current = system(l, s)?.sites.first(where: { $0.id == site }) else { return nil }
        return Binding(
            get: { [weak self] in self?.system(l, s)?.sites.first { $0.id == site } ?? current },
            set: { [weak self] v in
                self?.mutateSystem(l, s) { sys in
                    if let i = sys.sites.firstIndex(where: { $0.id == site }) { sys.sites[i] = v }
                }
            }
        )
    }

    // MARK: Structure edits

    func addSystem(to l: UUID, trunk: Bool) -> UUID? {
        guard let li = lists.firstIndex(where: { $0.id == l }) else { return nil }
        var b = builder(for: l)
        let record = trunk ? b.trunkSystem(name: "New Trunked System", type: "P25Standard")
            : b.conventionalSystem(name: "New Conventional System")
        let system = FavSystem(record: record)
        lists[li].document.systems.append(system)
        return system.id
    }

    func addDepartment(_ l: UUID, _ s: UUID) -> UUID? {
        guard let sys = system(l, s) else { return nil }
        var b = builder(for: l)
        let dept = FavDepartment(record: b.department(name: "New Department", in: sys.record))
        mutateSystem(l, s) { $0.departments.append(dept) }
        return dept.id
    }

    func addSite(_ l: UUID, _ s: UUID) -> UUID? {
        guard let sys = system(l, s), sys.isTrunk else { return nil }
        var b = builder(for: l)
        let site = FavSite(record: b.site(name: "New Site", in: sys.record))
        mutateSystem(l, s) { $0.sites.append(site) }
        return site.id
    }

    func addChannel(_ l: UUID, _ s: UUID, _ d: UUID) -> UUID? {
        guard let sys = system(l, s), let dept = sys.departments.first(where: { $0.id == d }) else { return nil }
        var b = builder(for: l)
        let record = sys.isTrunk
            ? b.talkgroup(ImportTalkgroup(name: "New Talkgroup", tgid: "0"), in: dept.record)
            : b.channel(ImportChannel(name: "New Channel", frequencyHz: 0), in: dept.record)
        mutateSystem(l, s) { sys in
            if let i = sys.departments.firstIndex(where: { $0.id == d }) { sys.departments[i].channels.append(record) }
        }
        return record.id
    }

    func addSiteFrequency(_ l: UUID, _ s: UUID, _ siteID: UUID) {
        guard let site = system(l, s)?.sites.first(where: { $0.id == siteID }) else { return }
        var b = builder(for: l)
        let record = b.siteFrequency(hz: 0, lcn: 0, in: site.record)
        mutateSystem(l, s) { sys in
            if let i = sys.sites.firstIndex(where: { $0.id == siteID }) { sys.sites[i].frequencies.append(record) }
        }
    }

    func removeSystem(_ l: UUID, _ s: UUID) {
        guard let li = lists.firstIndex(where: { $0.id == l }) else { return }
        lists[li].document.systems.removeAll { $0.id == s }
    }

    func removeDepartment(_ l: UUID, _ s: UUID, _ d: UUID) {
        mutateSystem(l, s) { $0.departments.removeAll { $0.id == d } }
    }

    func removeSite(_ l: UUID, _ s: UUID, _ site: UUID) {
        mutateSystem(l, s) { $0.sites.removeAll { $0.id == site } }
    }
}
