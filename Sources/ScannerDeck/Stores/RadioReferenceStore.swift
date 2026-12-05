import Foundation
import ScannerKit
import Security

/// Something in a county that can be browsed: a trunked system or a conventional subcategory.
enum RRSource: Hashable {
    case system(Int)
    case subcategory(Int)
}

@MainActor
final class RadioReferenceStore: ObservableObject {
    private static let keychainService = "ScannerDeck.RadioReference"

    @Published var credentials: RRCredentials
    @Published private(set) var states: [RRState] = []
    @Published var selectedStateID: Int? {
        didSet { if oldValue != selectedStateID, let id = selectedStateID { Task { await loadCounties(id) } } }
    }

    @Published private(set) var counties: [RRCounty] = []
    @Published var selectedCountyID: Int? {
        didSet { if oldValue != selectedCountyID, let id = selectedCountyID { Task { await loadCounty(id) } } }
    }

    @Published private(set) var county: RRCountyInfo?
    /// The system / subcategory being browsed.
    @Published var source: RRSource? {
        didSet { if let source, source != oldValue { Task { await loadCatalog(source) } } }
    }

    @Published private(set) var trunkCatalogs: [Int: RRTrunkCatalog] = [:]
    @Published private(set) var conventionalCatalogs: [Int: RRConventionalCatalog] = [:]
    /// Picked talkgroup ids, site ids and channel ids, keyed by system / subcategory id.
    @Published var pickedTalkgroups: [Int: Set<Int>] = [:]
    @Published var pickedSites: [Int: Set<Int>] = [:]
    @Published var pickedChannels: [Int: Set<Int>] = [:]
    @Published private(set) var busy: String?
    @Published var errorMessage: String?

    init() {
        let loaded = Keychain.load(RRCredentials.self, service: Self.keychainService, account: "default")
        credentials = loaded?.sanitized ?? RRCredentials()
        // Fix credentials saved with pasted line breaks / control characters.
        if let loaded, loaded.sanitized != loaded {
            try? Keychain.save(loaded.sanitized, service: Self.keychainService, account: "default")
        }
        // Items created by an ad-hoc signed build only trust that exact build (its cdhash),
        // so every rebuild prompted for the password. Re-creating the item from a build
        // signed with a real certificate makes the keychain trust the signing identity
        // instead, so later rebuilds read it silently. Done once per signing setup.
        let resaveKey = "radioReference.keychainResaved.v1"
        if let loaded, loaded.isComplete, !UserDefaults.standard.bool(forKey: resaveKey), Self.isCertificateSigned {
            if (try? Keychain.save(loaded, service: Self.keychainService, account: "default")) != nil {
                UserDefaults.standard.set(true, forKey: resaveKey)
            }
        }
    }

    /// Whether this build is signed with a certificate (not ad-hoc).
    private static var isCertificateSigned: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return dict[kSecCodeInfoTeamIdentifier as String] != nil
    }

    var client: RRClient { RRClient(credentials: credentials) }
    var hasCredentials: Bool { credentials.isComplete }

    enum CredentialCheck: Equatable {
        case checking
        case valid(RRAccount)
        /// RadioReference rejected the login; nothing was saved.
        case rejected(String)
        /// Couldn't reach RadioReference; saved anyway.
        case unverified(String)
    }

    @Published var credentialCheck: CredentialCheck?

    /// Verifies the credentials with RadioReference, then saves them if they're accepted
    /// (or if the server couldn't be reached, so an offline save still works).
    func validateAndSaveCredentials() async {
        credentials = credentials.sanitized
        guard credentials.isComplete else {
            credentialCheck = .rejected("Enter all three: username, password and API key.")
            return
        }
        credentialCheck = .checking
        do {
            let account = try await client.account()
            saveCredentials()
            credentialCheck = .valid(account)
            states = []
            await loadStates()
        } catch let RRError.server(message, _, code) {
            credentialCheck = .rejected(Self.explain(message: message, code: code))
        } catch {
            saveCredentials()
            credentialCheck = .unverified("Saved, but couldn't reach RadioReference to check it: \(error.localizedDescription)")
        }
    }

    private static func explain(message: String, code: String) -> String {
        let lower = message.lowercased()
        if lower.contains("msg parsing") || lower.contains("invalid character") {
            return "RadioReference couldn't read the request. A field may contain an unusual character; retype it rather than pasting. (\(message))"
        }
        if lower.contains("key") { return "API key not accepted: \(message)" }
        if lower.contains("subscri") || lower.contains("premium") || lower.contains("expire") {
            return "Account not accepted: \(message)"
        }
        return message.isEmpty ? "RadioReference rejected the login (\(code))." : message
    }

    func saveCredentials() {
        if credentials.sanitized != credentials { credentials = credentials.sanitized }
        do {
            try Keychain.save(credentials, service: Self.keychainService, account: "default")
        } catch {
            errorMessage = "Could not save to Keychain: \(error.localizedDescription)"
        }
    }

    private func run(_ label: String, _ work: () async throws -> Void) async {
        busy = label
        defer { busy = nil }
        do { try await work() } catch { errorMessage = error.localizedDescription }
    }

    func loadStates() async {
        guard states.isEmpty else { return }
        await run("Loading states…") { states = try await client.states() }
    }

    func loadCounties(_ stateID: Int) async {
        counties = []
        county = nil
        await run("Loading counties…") { counties = try await client.counties(stateId: stateID) }
    }

    func loadCounty(_ countyID: Int) async {
        source = nil
        clearPicks()
        trunkCatalogs = [:]
        conventionalCatalogs = [:]
        await run("Loading county…") { county = try await client.county(countyID) }
    }

    func lookupZip(_ zip: String) async {
        await run("Looking up \(zip)…") {
            let info = try await client.zipcode(zip)
            guard info.countyId > 0 else { throw RRError.fault("Zip code \(zip) not found") }
            if states.isEmpty { states = try await client.states() }
            if selectedStateID != info.stateId {
                selectedStateID = nil
                counties = try await client.counties(stateId: info.stateId)
                selectedStateID = info.stateId
            }
            selectedCountyID = info.countyId
        }
    }

    // MARK: Picking

    func loadCatalog(_ source: RRSource) async {
        guard let county else { return }
        let importer = RRImporter(client: client)
        switch source {
        case let .system(id) where trunkCatalogs[id] == nil:
            let name = county.systems.first { $0.id == id }?.name ?? "system"
            await run("Downloading \(name)…") {
                let catalog = try await importer.trunkCatalog(systemId: id)
                trunkCatalogs[id] = catalog
                if pickedSites[id] == nil {
                    pickedSites[id] = catalog.defaultSiteIDs(countyId: county.id, near: county.location)
                }
            }
        case let .subcategory(id) where conventionalCatalogs[id] == nil:
            guard let sub = county.categories.flatMap(\.subcategories).first(where: { $0.id == id }) else { return }
            await run("Downloading \(sub.name)…") {
                conventionalCatalogs[id] = try await importer.conventionalCatalog(sub, countyLocation: county.location)
            }
        default:
            break
        }
    }

    func clearPicks() {
        pickedTalkgroups = [:]
        pickedChannels = [:]
        // Keep site choices: they're per system and still sensible for the next import.
    }

    func pickedCount(_ source: RRSource) -> Int {
        switch source {
        case let .system(id): return pickedTalkgroups[id]?.count ?? 0
        case let .subcategory(id): return pickedChannels[id]?.count ?? 0
        }
    }

    var talkgroupCount: Int { pickedTalkgroups.values.reduce(0) { $0 + $1.count } }
    var channelCount: Int { pickedChannels.values.reduce(0) { $0 + $1.count } }
    var selectionCount: Int { talkgroupCount + channelCount }

    /// Systems with talkgroups picked but no sites (the scanner can't monitor those).
    var systemsMissingSites: [String] {
        pickedTalkgroups.compactMap { id, tgs in
            guard !tgs.isEmpty, pickedSites[id]?.isEmpty ?? true else { return nil }
            return trunkCatalogs[id]?.name
        }
    }

    /// Import models for everything picked (no network access needed).
    func buildImport() -> (ImportConventional?, [ImportTrunk]) {
        guard let county else { return (nil, []) }
        var groups: [ImportGroup<ImportChannel>] = []
        for sub in county.categories.flatMap(\.subcategories) {
            guard let picked = pickedChannels[sub.id], !picked.isEmpty, let catalog = conventionalCatalogs[sub.id] else { continue }
            let items = catalog.items.filter { picked.contains($0.id) }.map(\.channel)
            groups.append(ImportGroup(name: String(sub.name.prefix(64)), location: catalog.location, items: items))
        }
        let conventional = groups.isEmpty ? nil : ImportConventional(name: county.name.isEmpty ? "Conventional" : county.name, groups: groups)
        let trunks: [ImportTrunk] = county.systems.compactMap { sys in
            guard let tgs = pickedTalkgroups[sys.id], !tgs.isEmpty, let catalog = trunkCatalogs[sys.id] else { return nil }
            return catalog.importTrunk(siteIDs: pickedSites[sys.id] ?? [], talkgroupIDs: tgs)
        }
        return (conventional, trunks)
    }
}
