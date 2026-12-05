import Foundation
import ScannerKit

/// State for the "Program My Area" flow: ZIP → system → site → talkgroups → program.
@MainActor
final class AreaSetupStore: ObservableObject {
    private static let zipKey = "areaSetup.lastZip"

    @Published var zip: String = UserDefaults.standard.string(forKey: AreaSetupStore.zipKey) ?? ""
    @Published private(set) var zipInfo: RRZipInfo?
    @Published private(set) var county: RRCountyInfo?
    @Published private(set) var systemID: Int?
    @Published private(set) var catalog: RRTrunkCatalog?
    @Published var siteIDs: Set<Int> = []
    @Published var talkgroupIDs: Set<Int> = []
    @Published var includePartial = false {
        didSet {
            guard oldValue != includePartial, let catalog else { return }
            if includePartial {
                // Add partly encrypted talkgroups from suggested categories.
                talkgroupIDs.formUnion(planner?.suggestedTalkgroupIDs(includePartial: true) ?? [])
            } else {
                let partial = Set(catalog.talkgroups.filter { $0.encryption == .partial }.map(\.id))
                talkgroupIDs.subtract(partial)
            }
        }
    }

    @Published private(set) var busy: String?
    @Published var errorMessage: String?

    private var catalogs: [Int: RRTrunkCatalog] = [:]

    var planner: AreaPlanner? {
        guard let catalog, let county else { return nil }
        var point: ImportLocation?
        if let z = zipInfo, z.latitude != 0 || z.longitude != 0 {
            point = ImportLocation(latitude: z.latitude, longitude: z.longitude, rangeMiles: 0)
        } else {
            point = county.location
        }
        return AreaPlanner(catalog: catalog, point: point, countyId: county.id, countyName: county.name,
                           city: zipInfo?.city ?? "")
    }

    var placeDescription: String? {
        guard let county else { return nil }
        let city = zipInfo?.city ?? ""
        return city.isEmpty ? county.name : "\(city), \(county.name)"
    }

    private func run(_ label: String, _ work: () async throws -> Void) async {
        busy = label
        defer { busy = nil }
        do { try await work() } catch { errorMessage = error.localizedDescription }
    }

    /// Step 1: look up the ZIP code and the trunked systems covering its county.
    func lookup(using client: RRClient) async {
        let zip = zip.trimmingCharacters(in: .whitespaces)
        guard zip.count == 5, Int(zip) != nil else {
            errorMessage = "Enter a 5-digit ZIP code."
            return
        }
        await run("Looking up \(zip)…") {
            let info = try await client.zipcode(zip)
            guard info.countyId > 0 else { throw RRError.fault("ZIP code \(zip) wasn't found.") }
            let county = try await client.county(info.countyId)
            UserDefaults.standard.set(zip, forKey: Self.zipKey)
            self.zipInfo = info
            self.county = county
            self.systemID = nil
            self.catalog = nil
            self.siteIDs = []
            self.talkgroupIDs = []
        }
        if let only = county?.systems.first, county?.systems.count == 1 {
            await selectSystem(only.id, using: client)
        }
    }

    /// Step 2: download the system and pre-select the suggested site and talkgroups.
    func selectSystem(_ id: Int, using client: RRClient) async {
        guard id != systemID || catalog == nil else { return }
        systemID = id
        catalog = nil
        let name = county?.systems.first { $0.id == id }?.name ?? "system"
        await run("Downloading \(name)…") {
            let catalog: RRTrunkCatalog
            if let cached = catalogs[id] {
                catalog = cached
            } else {
                catalog = try await RRImporter(client: client).trunkCatalog(systemId: id)
                catalogs[id] = catalog
            }
            guard systemID == id else { return } // user picked another system meanwhile
            self.catalog = catalog
            applySuggestions()
        }
    }

    /// Resets the site and talkgroup picks to the suggestions for this location.
    func applySuggestions() {
        guard let planner else { return }
        siteIDs = planner.suggestedSiteID().map { [$0] } ?? []
        talkgroupIDs = planner.suggestedTalkgroupIDs(includePartial: includePartial)
    }

    /// Selects every eligible talkgroup of a service type, or clears them if all are already selected.
    func toggleServiceType(_ ids: [Int]) {
        if ids.allSatisfy(talkgroupIDs.contains) {
            talkgroupIDs.subtract(ids)
        } else {
            talkgroupIDs.formUnion(ids)
        }
    }

    func makeImport() -> ImportTrunk? {
        planner?.makeImport(siteIDs: siteIDs, talkgroupIDs: talkgroupIDs, includePartial: includePartial)
    }
}
