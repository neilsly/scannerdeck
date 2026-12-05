import Foundation

/// Translates RadioReference database values into SDS100 favorites values.
public enum RRMapping {
    /// `"156.7 PL"` → `TONE=C156.7`, `"023 DPL"` → `TONE=D023`, `"NAC 293"` → `NAC=293`.
    public static func audioOption(fromTone raw: String) -> String {
        let tone = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard !tone.isEmpty, tone != "CSQ" else { return "" }
        let number = tone.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .first { !$0.isEmpty } ?? ""
        guard !number.isEmpty else { return "" }
        if tone.contains("NAC") { return "NAC=\(number)" }
        if tone.contains("RAN") { return "RAN=\(number)" }
        if tone.contains("CC") || tone.contains("COLOR") { return "ColorCode=\(number)" }
        if tone.contains("DPL") || tone.contains("DCS") || (tone.hasPrefix("D") && !tone.contains("DMR")) {
            return "TONE=D\(number)"
        }
        if tone.contains("PL") || tone.contains("CTCSS") || number.contains(".") { return "TONE=C\(number)" }
        return ""
    }

    /// RadioReference mode name → SDS100 modulation. Digital modes use AUTO so the
    /// scanner detects P25/DMR/NXDN itself.
    public static func modulation(fromModeName raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).uppercased() {
        case "AM": return "AM"
        case "FM": return "FM"
        case "FMN", "NFM": return "NFM"
        case "WFM", "FMW": return "WFM"
        default: return "AUTO"
        }
    }

    /// RadioReference talkgroup mode (A, D, T, E, M, DE, TE...) → TGID audio type.
    public static func audioType(fromTalkgroupMode mode: String) -> String {
        let m = mode.uppercased()
        if m.hasPrefix("A") { return "ANALOG" }
        if m.hasPrefix("D") || m.hasPrefix("T") { return "DIGITAL" }
        return "ALL"
    }

    /// Fallback when a record has no `enc` field: RadioReference writes fully
    /// encrypted modes with a capital E (`DE`, `TE`) and partly encrypted ones with
    /// a lowercase e (`De`, `Te`).
    public static func encryption(fromTalkgroupMode mode: String) -> RREncryption {
        let flags = mode.dropFirst()
        if flags.contains("E") || mode == "E" { return .full }
        if flags.contains("e") { return .partial }
        return .none
    }

    /// RadioReference system-type description → SDS100 trunk type.
    public static func trunkType(fromDescription raw: String) -> String {
        let d = raw.lowercased()
        if d.contains("project 25") || d.contains("p25") { return "P25Standard" }
        if d.contains("edacs") { return "Edacs" }
        if d.contains("ltr") || d.contains("passport") { return "Ltr" }
        if d.contains("nxdn") || d.contains("nexedge") || d.contains("idas") { return "Nxdn" }
        if d.contains("dmr") || d.contains("trbo") || d.contains("capacity") || d.contains("connect plus") { return "MotoTrbo" }
        if d.contains("motorola") || d.contains("smartnet") || d.contains("smartzone") { return "Motorola" }
        return "P25Standard"
    }

    public static func serviceType(fromTags tags: [Int]) -> Int {
        tags.first { id in ServiceType.all.contains { $0.id == id } } ?? ServiceType.other
    }

    public static func channelName(alpha: String, description: String) -> String {
        let name = alpha.isEmpty ? description : alpha
        return String(name.prefix(64))
    }

    public static func hz(fromMHz mhz: Double) -> Int { Int((mhz * 1_000_000).rounded()) }
}

// MARK: Catalogs (everything in a subcategory / system, for picking individual items)

public struct RRChannelItem: Identifiable, Hashable, Sendable {
    public var id: Int
    public var channel: ImportChannel
    public var alpha: String
    public var description: String
    public var tone: String
}

/// All frequencies in one RadioReference subcategory.
public struct RRConventionalCatalog: Hashable, Sendable {
    public var subcategory: RRSubcategory
    public var location: ImportLocation?
    public var items: [RRChannelItem]
}

public struct RRTalkgroupItem: Identifiable, Hashable, Sendable {
    public var id: Int
    public var talkgroup: ImportTalkgroup
    public var alpha: String
    public var description: String
    public var categoryId: Int
    public var encryption: RREncryption
    /// RadioReference display order within the category.
    public var sort: Int

    public init(id: Int, talkgroup: ImportTalkgroup, alpha: String, description: String, categoryId: Int,
                encryption: RREncryption = .none, sort: Int = 0)
    {
        self.id = id; self.talkgroup = talkgroup; self.alpha = alpha; self.description = description
        self.categoryId = categoryId; self.encryption = encryption; self.sort = sort
    }

    public var encrypted: Bool { encryption != .none }
}

public struct RRSiteItem: Identifiable, Hashable, Sendable {
    public var id: Int
    /// The site with all of its frequencies.
    public var site: ImportSite
    public var countyId: Int
    /// Frequencies RadioReference marks as primary or alternate control channels (may be empty).
    public var controlFrequencies: [(hz: Int, lcn: Int)] = []

    public init(id: Int, site: ImportSite, countyId: Int, controlFrequencies: [(hz: Int, lcn: Int)] = []) {
        self.id = id; self.site = site; self.countyId = countyId; self.controlFrequencies = controlFrequencies
    }

    public static func == (a: RRSiteItem, b: RRSiteItem) -> Bool {
        a.id == b.id && a.site == b.site && a.countyId == b.countyId && a.controlFrequencies.map(\.hz) == b.controlFrequencies.map(\.hz)
    }

    public func hash(into h: inout Hasher) { h.combine(id) }

    /// True when RadioReference marks at least one control channel.
    public var hasMarkedControlChannels: Bool { !controlFrequencies.isEmpty }

    /// The site for import. With `controlOnly`, only control channels are written (a P25
    /// scanner follows the control channel to voice grants); if none are marked, every
    /// frequency is kept so the site still works.
    public func importSite(controlOnly: Bool) -> ImportSite {
        guard controlOnly, hasMarkedControlChannels else { return site }
        var s = site
        s.frequencies = controlFrequencies
        return s
    }

    /// Whether a frequency `use` flag marks a control channel (`c` primary, `a` alternate).
    public static func isControl(use: String) -> Bool {
        let u = use.trimmingCharacters(in: .whitespaces).lowercased()
        return u.hasPrefix("c") || u.hasPrefix("a")
    }
}

/// Everything in one trunked system.
public struct RRTrunkCatalog: Hashable, Sendable {
    public var systemId: Int
    public var name: String
    public var type: String
    public var sites: [RRSiteItem]
    public var categories: [RRTalkgroupCategory]
    public var talkgroups: [RRTalkgroupItem]

    /// Sites to pre-select for a county: those RadioReference places in the county, else
    /// those within 30 miles of its centre, else the nearest one.
    public func defaultSiteIDs(countyId: Int, near location: ImportLocation?) -> Set<Int> {
        let inCounty = sites.filter { $0.countyId == countyId && countyId > 0 }
        if !inCounty.isEmpty { return Set(inCounty.map(\.id)) }
        guard let location else { return sites.count == 1 ? [sites[0].id] : [] }
        let measured = sites.compactMap { s in s.site.location.map { (s.id, RRMapping.miles(from: location, to: $0)) } }
        let near = measured.filter { $0.1 <= 30 }
        if !near.isEmpty { return Set(near.map(\.0)) }
        return measured.min { $0.1 < $1.1 }.map { [$0.0] } ?? []
    }

    /// Categories in RadioReference order (`tgSort`, then name).
    public static func sorted(_ categories: [RRTalkgroupCategory]) -> [RRTalkgroupCategory] {
        categories.sorted { ($0.sort, $0.name.localizedLowercase, $0.id) < ($1.sort, $1.name.localizedLowercase, $1.id) }
    }

    /// Talkgroups in RadioReference order: by category order, then `tgSort`, then decimal TGID.
    public static func sorted(_ talkgroups: [RRTalkgroupItem], categories: [RRTalkgroupCategory]) -> [RRTalkgroupItem] {
        var rank: [Int: Int] = [:]
        for (i, c) in sorted(categories).enumerated() { rank[c.id] = i }
        func key(_ t: RRTalkgroupItem) -> (Int, Int, Int) {
            (rank[t.categoryId] ?? Int.max, t.sort, Int(t.talkgroup.tgid) ?? Int.max)
        }
        return talkgroups.sorted { key($0) < key($1) }
    }

    /// Import model containing only the picked sites and talkgroups (grouped by RR category).
    public func importTrunk(siteIDs: Set<Int>, talkgroupIDs: Set<Int>) -> ImportTrunk {
        let picked = talkgroups.filter { talkgroupIDs.contains($0.id) }
        var groups: [ImportGroup<ImportTalkgroup>] = categories.compactMap { cat in
            let items = picked.filter { $0.categoryId == cat.id }.map(\.talkgroup)
            return items.isEmpty ? nil : ImportGroup(name: String(cat.name.prefix(64)), items: items)
        }
        let known = Set(categories.map(\.id))
        let other = picked.filter { !known.contains($0.categoryId) }.map(\.talkgroup)
        if !other.isEmpty { groups.append(ImportGroup(name: "Other", items: other)) }
        return ImportTrunk(name: name, type: type, sites: sites.filter { siteIDs.contains($0.id) }.map(\.site), groups: groups)
    }
}

public extension RRMapping {
    /// Great-circle distance in miles.
    static func miles(from a: ImportLocation, to b: ImportLocation) -> Double {
        let r = 3958.8, rad = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * rad, dLon = (b.longitude - a.longitude) * rad
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * rad) * cos(b.latitude * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

/// Downloads RadioReference subcategories / systems as pickable catalogs.
public struct RRImporter: Sendable {
    public let client: RRClient

    public init(client: RRClient) {
        self.client = client
    }

    public func conventionalCatalog(_ sub: RRSubcategory, countyLocation: ImportLocation?) async throws -> RRConventionalCatalog {
        var modeCache: [String: String] = [:]
        var items: [RRChannelItem] = []
        for f in try await client.frequencies(subcategoryId: sub.id) where f.outputMHz > 0 {
            let modeName: String
            if let cached = modeCache[f.mode] {
                modeName = cached
            } else if let id = Int(f.mode) {
                modeName = (try? await client.modeName(id)) ?? ""
                modeCache[f.mode] = modeName
            } else {
                modeName = f.mode
            }
            let channel = ImportChannel(
                name: RRMapping.channelName(alpha: f.alpha, description: f.description),
                frequencyHz: RRMapping.hz(fromMHz: f.outputMHz),
                modulation: RRMapping.modulation(fromModeName: modeName),
                audioOption: RRMapping.audioOption(fromTone: f.tone),
                serviceType: RRMapping.serviceType(fromTags: f.tagIds)
            )
            items.append(RRChannelItem(id: items.count, channel: channel, alpha: f.alpha, description: f.description, tone: f.tone))
        }
        return RRConventionalCatalog(subcategory: sub, location: sub.location ?? countyLocation, items: items)
    }

    /// Converts API talkgroups into pickable items, sorted the way RadioReference shows them.
    /// Item ids are RR's `tgId` so picks survive re-sorting; fully encrypted talkgroups are
    /// marked Avoid if they are ever imported.
    public static func items(from tgs: [RRTalkgroup], categories: [RRTalkgroupCategory]) -> [RRTalkgroupItem] {
        let idsUsable = tgs.allSatisfy { $0.id > 0 } && Set(tgs.map(\.id)).count == tgs.count
        let items = tgs.enumerated().map { i, tg in
            RRTalkgroupItem(id: idsUsable ? tg.id : i, talkgroup: ImportTalkgroup(
                name: RRMapping.channelName(alpha: tg.alpha, description: tg.description),
                tgid: String(tg.decimal),
                audioType: RRMapping.audioType(fromTalkgroupMode: tg.mode),
                serviceType: RRMapping.serviceType(fromTags: tg.tagIds),
                avoided: tg.encryption == .full
            ), alpha: tg.alpha, description: tg.description, categoryId: tg.categoryId,
            encryption: tg.encryption, sort: tg.sort)
        }
        return RRTrunkCatalog.sorted(items, categories: categories)
    }

    public static func siteItem(_ s: RRTrsSite) -> RRSiteItem {
        let freqs = s.frequencies.filter { $0.mhz > 0 }
        return RRSiteItem(
            id: s.id,
            site: ImportSite(
                name: String((s.description.isEmpty ? "Site \(s.number)" : s.description).prefix(64)),
                location: s.location,
                frequencies: freqs.map { (hz: RRMapping.hz(fromMHz: $0.mhz), lcn: $0.lcn) }
            ),
            countyId: s.countyId,
            controlFrequencies: freqs.filter { RRSiteItem.isControl(use: $0.use) }
                .map { (hz: RRMapping.hz(fromMHz: $0.mhz), lcn: $0.lcn) }
        )
    }

    public func trunkCatalog(systemId: Int) async throws -> RRTrunkCatalog {
        let details = try await client.trsDetails(systemId)
        let typeText = (try? await client.trsTypeDescription(details.typeId)) ?? ""
        let sites = try await client.trsSites(systemId)
        let cats = RRTrunkCatalog.sorted(try await client.talkgroupCategories(systemId))
        let tgs = try await client.talkgroups(systemId)

        let siteItems = sites.map(RRImporter.siteItem)
        return RRTrunkCatalog(systemId: systemId, name: String(details.name.prefix(64)),
                              type: RRMapping.trunkType(fromDescription: typeText),
                              sites: siteItems, categories: cats, talkgroups: RRImporter.items(from: tgs, categories: cats))
    }
}
