import Foundation

/// Site-first programming for one trunked system: given where the user listens (a ZIP
/// code's location and county), ranks the system's sites, suggests talkgroups, and
/// builds an import containing only control channels and listenable talkgroups.
///
/// RadioReference has no per-site talkgroup list, so suggestions are a best guess:
/// categories whose coverage area includes the location, whose name mentions the
/// county or city, or that look statewide / interop.
public struct AreaPlanner: Sendable {
    public let catalog: RRTrunkCatalog
    public let point: ImportLocation?
    public let countyId: Int
    public let countyName: String
    public let city: String

    public init(catalog: RRTrunkCatalog, point: ImportLocation?, countyId: Int, countyName: String, city: String) {
        self.catalog = catalog
        self.point = point
        self.countyId = countyId
        self.countyName = countyName
        self.city = city
    }

    // MARK: Sites

    public struct RankedSite: Identifiable, Hashable, Sendable {
        public var site: RRSiteItem
        /// Miles from the location, when both have coordinates.
        public var miles: Double?
        /// The location is inside the site's RadioReference coverage radius.
        public var covers: Bool
        public var inCounty: Bool
        public var id: Int { site.id }
    }

    /// All sites, nearest first (sites without coordinates last).
    public func rankedSites() -> [RankedSite] {
        catalog.sites.map { s in
            let miles = point.flatMap { p in s.site.location.map { RRMapping.miles(from: p, to: $0) } }
            let covers = miles.map { m in m <= (s.site.location?.rangeMiles ?? 0) } ?? false
            return RankedSite(site: s, miles: miles, covers: covers, inCounty: countyId > 0 && s.countyId == countyId)
        }
        .sorted { a, b in
            switch (a.miles, b.miles) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.site.site.name < b.site.site.name
            }
        }
    }

    /// The nearest site whose coverage includes the location; else the nearest site in the
    /// county; else the nearest site.
    public func suggestedSiteID() -> Int? {
        let ranked = rankedSites()
        return (ranked.first { $0.covers } ?? ranked.first { $0.inCounty } ?? ranked.first)?.id
    }

    // MARK: Talkgroups

    /// Fully encrypted talkgroups are never offered; partly encrypted ones only on request.
    public static func isEligible(_ tg: RRTalkgroupItem, includePartial: Bool) -> Bool {
        switch tg.encryption {
        case .none: return true
        case .partial: return includePartial
        case .full: return false
        }
    }

    public func eligibleTalkgroups(includePartial: Bool) -> [RRTalkgroupItem] {
        catalog.talkgroups.filter { Self.isEligible($0, includePartial: includePartial) }
    }

    public var fullyEncryptedCount: Int { catalog.talkgroups.filter { $0.encryption == .full }.count }
    public var partlyEncryptedCount: Int { catalog.talkgroups.filter { $0.encryption == .partial }.count }

    static let wideAreaKeywords = ["statewide", "state wide", "interop", "mutual aid", "mutual-aid"]

    /// Why a category is suggested for this location, or nil if it isn't.
    public func suggestionReason(for category: RRTalkgroupCategory) -> String? {
        let name = category.name.lowercased()
        let county = Self.baseCountyName(countyName)
        if county.count >= 3, name.contains(county) { return "Mentions \(countyName)" }
        let cityName = city.lowercased().trimmingCharacters(in: .whitespaces)
        if cityName.count >= 3, name.contains(cityName) { return "Mentions \(city)" }
        if Self.wideAreaKeywords.contains(where: name.contains) { return "Statewide / interop" }
        if let p = point, let loc = category.location, loc.rangeMiles > 0,
           RRMapping.miles(from: p, to: loc) <= loc.rangeMiles
        {
            return "Covers this area"
        }
        return nil
    }

    public func suggestedCategoryIDs() -> Set<Int> {
        Set(catalog.categories.filter { suggestionReason(for: $0) != nil }.map(\.id))
    }

    /// Talkgroups in suggested categories, excluding anything not eligible.
    public func suggestedTalkgroupIDs(includePartial: Bool) -> Set<Int> {
        let cats = suggestedCategoryIDs()
        return Set(eligibleTalkgroups(includePartial: includePartial).filter { cats.contains($0.categoryId) }.map(\.id))
    }

    /// Service types present among eligible talkgroups, in Uniden's service-type order.
    public func serviceTypes(includePartial: Bool) -> [(id: Int, name: String, talkgroupIDs: [Int])] {
        let eligible = eligibleTalkgroups(includePartial: includePartial)
        var known = ServiceType.all.compactMap { type -> (id: Int, name: String, talkgroupIDs: [Int])? in
            let ids = eligible.filter { $0.talkgroup.serviceType == type.id }.map(\.id)
            return ids.isEmpty ? nil : (type.id, type.name, ids)
        }
        let knownIDs = Set(ServiceType.all.map(\.id))
        let custom = eligible.filter { !knownIDs.contains($0.talkgroup.serviceType) }.map(\.id)
        if !custom.isEmpty { known.append((0, "Uncategorised", custom)) }
        return known
    }

    // MARK: Import

    /// One system with the chosen sites (control channels only when marked) and the chosen
    /// talkgroups. Ineligible talkgroups are dropped even if their ids are passed in.
    public func makeImport(siteIDs: Set<Int>, talkgroupIDs: Set<Int>, includePartial: Bool) -> ImportTrunk {
        let allowed = Set(eligibleTalkgroups(includePartial: includePartial).map(\.id)).intersection(talkgroupIDs)
        var trunk = catalog.importTrunk(siteIDs: [], talkgroupIDs: allowed)
        trunk.sites = rankedSites().map(\.site).filter { siteIDs.contains($0.id) }.map { $0.importSite(controlOnly: true) }
        return trunk
    }

    static func baseCountyName(_ name: String) -> String {
        var n = name.lowercased().trimmingCharacters(in: .whitespaces)
        for suffix in [" county", " parish", " borough", " census area"] where n.hasSuffix(suffix) {
            n = String(n.dropLast(suffix.count))
        }
        return n
    }
}
