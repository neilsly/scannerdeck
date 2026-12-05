import Foundation

public struct RRState: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var code: String
}

public struct RRCounty: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
}

public struct RRZipInfo: Hashable, Sendable {
    public var countyId: Int
    public var stateId: Int
    public var city: String
    public var latitude: Double
    public var longitude: Double
}

public struct RRSubcategory: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var location: ImportLocation?
}

public struct RRCategory: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var subcategories: [RRSubcategory]
}

public struct RRSystemRef: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
}

public struct RRCountyInfo: Hashable, Sendable {
    public var id: Int
    public var name: String
    public var location: ImportLocation?
    public var categories: [RRCategory]
    public var systems: [RRSystemRef]
}

public struct RRFrequency: Hashable, Sendable {
    public var outputMHz: Double
    public var mode: String
    public var tone: String
    public var alpha: String
    public var description: String
    public var tagIds: [Int]
}

public struct RRTrsDetails: Hashable, Sendable {
    public var id: Int
    public var name: String
    public var typeId: Int
    public var flavorId: Int
    public var voiceId: Int
}

public struct RRTrsSite: Hashable, Sendable {
    public var id: Int
    public var number: String
    public var description: String
    /// RadioReference county the site is in (0 if unknown).
    public var countyId: Int = 0
    public var location: ImportLocation?
    /// `use` is RadioReference's channel use flag: `c` primary control, `a` alternate control,
    /// blank (or anything else) for voice.
    public var frequencies: [(mhz: Double, lcn: Int, use: String)]

    public static func == (a: RRTrsSite, b: RRTrsSite) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

public struct RRTalkgroupCategory: Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    /// RadioReference display order (`tgSort`); 0 when unset.
    public var sort: Int = 0
    /// Area the category's agencies cover, when RadioReference has one.
    public var location: ImportLocation?

    public init(id: Int, name: String, sort: Int = 0, location: ImportLocation? = nil) {
        self.id = id; self.name = name; self.sort = sort; self.location = location
    }
}

/// RadioReference talkgroup encryption level (the SOAP `enc` field).
public enum RREncryption: Int, Hashable, Sendable, Comparable {
    case none = 0
    /// Sometimes in the clear.
    case partial = 1
    /// Always encrypted: can't be monitored.
    case full = 2

    public static func < (a: RREncryption, b: RREncryption) -> Bool { a.rawValue < b.rawValue }
}

public struct RRTalkgroup: Hashable, Sendable {
    /// RadioReference's own talkgroup record id (`tgId`); 0 when missing.
    public var id: Int = 0
    public var decimal: Int
    public var alpha: String
    public var description: String
    public var mode: String
    public var encryption: RREncryption = .none
    public var categoryId: Int
    /// RadioReference display order (`tgSort`); 0 when unset.
    public var sort: Int = 0
    public var tagIds: [Int]
}

// MARK: API calls

public struct RRAccount: Sendable, Equatable {
    public var username: String
    /// Premium subscription expiry as RadioReference reports it (e.g. "12-31-2027").
    public var subscriptionExpires: String
}

public extension RRClient {
    /// Checks the username, password and app key; returns the account if all three are accepted.
    func account() async throws -> RRAccount {
        let r = try await call("getUserData")
        return RRAccount(username: r.string("username"), subscriptionExpires: r.string("subExpireDate"))
    }

    func states(countryId: Int = 1) async throws -> [RRState] {
        let r = try await call("getCountryInfo", [.int("coid", countryId)])
        return r.records(having: "stid", "stateName")
            .map { RRState(id: $0.int("stid"), name: $0.string("stateName"), code: $0.string("stateCode")) }
            .sorted { $0.name < $1.name }
    }

    func counties(stateId: Int) async throws -> [RRCounty] {
        let r = try await call("getStateInfo", [.int("stid", stateId)])
        return r.records(having: "ctid", "countyName")
            .map { RRCounty(id: $0.int("ctid"), name: $0.string("countyName")) }
            .sorted { $0.name < $1.name }
    }

    func zipcode(_ zip: String) async throws -> RRZipInfo {
        let digits = Int(zip.trimmingCharacters(in: .whitespaces)) ?? 0
        let r = try await call("getZipcodeInfo", [.int("zipcode", digits)])
        let node = r.child("ctid") != nil ? r : (r.records(having: "ctid").first ?? r)
        return RRZipInfo(countyId: node.int("ctid"), stateId: node.int("stid"), city: node.string("city"),
                         latitude: node.double("lat"), longitude: node.double("lon"))
    }

    func county(_ countyId: Int) async throws -> RRCountyInfo {
        let r = try await call("getCountyInfo", [.int("ctid", countyId)])
        let categories = r.records(having: "cid", "cName").map { cat in
            RRCategory(
                id: cat.int("cid"),
                name: cat.string("cName"),
                subcategories: cat.records(having: "scid", "scName").map {
                    RRSubcategory(id: $0.int("scid"), name: $0.string("scName"), location: Self.location($0))
                }
            )
        }
        let systems = r.records(having: "sid", "sName").map { RRSystemRef(id: $0.int("sid"), name: $0.string("sName")) }
        return RRCountyInfo(id: countyId, name: r.string("countyName"), location: Self.location(r),
                            categories: categories, systems: systems)
    }

    func frequencies(subcategoryId: Int) async throws -> [RRFrequency] {
        let r = try await call("getSubcatFreqs", [.int("scid", subcategoryId)])
        return r.records(having: "out").map {
            RRFrequency(outputMHz: $0.double("out"), mode: $0.string("mode"), tone: $0.string("tone"),
                        alpha: $0.string("alpha"), description: $0.string("descr"), tagIds: Self.tags($0))
        }
    }

    func trsDetails(_ systemId: Int) async throws -> RRTrsDetails {
        let r = try await call("getTrsDetails", [.int("sid", systemId)])
        return RRTrsDetails(id: systemId, name: r.string("sName"), typeId: r.int("sType"),
                            flavorId: r.int("sFlavor"), voiceId: r.int("sVoice"))
    }

    func trsSites(_ systemId: Int) async throws -> [RRTrsSite] {
        let r = try await call("getTrsSites", [.int("sid", systemId)])
        return r.records(having: "siteId").map { site in
            let freqs = site.records(having: "freq").map { (mhz: $0.double("freq"), lcn: $0.int("lcn"), use: $0.string("use")) }
            return RRTrsSite(id: site.int("siteId"), number: site.string("siteNumber"), description: site.string("siteDescr"),
                             countyId: site.int("siteCtid"), location: Self.location(site), frequencies: freqs)
        }
    }

    func talkgroupCategories(_ systemId: Int) async throws -> [RRTalkgroupCategory] {
        let r = try await call("getTrsTalkgroupCats", [.int("sid", systemId)])
        return r.records(having: "tgCid", "tgCname").map {
            RRTalkgroupCategory(id: $0.int("tgCid"), name: $0.string("tgCname"), sort: $0.int("tgSort"), location: Self.location($0))
        }
    }

    func talkgroups(_ systemId: Int) async throws -> [RRTalkgroup] {
        let r = try await call("getTrsTalkgroups", [.int("sid", systemId), .int("tgCid", 0), .int("tgTag", 0), .int("tgDec", 0)])
        return r.records(having: "tgDec").map { Self.talkgroup($0) }
    }

    /// Parses one SOAP `Talkgroup` record. Encryption comes from the `enc` field
    /// (0 none, 1 partial, 2 full); `tgMode` is only a fallback when `enc` is absent.
    static func talkgroup(_ node: XMLTree) -> RRTalkgroup {
        let mode = node.string("tgMode")
        let encryption = node.child("enc") != nil ? RREncryption(rawValue: node.int("enc")) : nil
        let resolved = encryption ?? RRMapping.encryption(fromTalkgroupMode: mode)
        return RRTalkgroup(id: node.int("tgId"), decimal: node.int("tgDec"), alpha: node.string("tgAlpha"),
                           description: node.string("tgDescr"), mode: mode, encryption: resolved,
                           categoryId: node.int("tgCid"), sort: node.int("tgSort"), tagIds: tags(node))
    }

    /// Mode name for a RadioReference mode id (`getMode` takes a `mode` parameter, not `id`).
    func modeName(_ modeId: Int) async throws -> String {
        let r = try await call("getMode", [.int("mode", modeId)])
        let name = r.records(having: "modeName").first?.string("modeName") ?? r.string("modeName")
        return name.isEmpty ? r.allText : name
    }

    /// Description for a RadioReference trunked system type id.
    func trsTypeDescription(_ typeId: Int) async throws -> String {
        let r = try await call("getTrsType", [.int("id", typeId)])
        let match = r.records(having: "sTypeDescr").first { $0.int("sType") == typeId }
            ?? r.records(having: "sTypeDescr").first
        return match?.string("sTypeDescr") ?? r.allText
    }

    static func tags(_ node: XMLTree) -> [Int] {
        node.records(having: "tagId").map { $0.int("tagId") }.filter { $0 > 0 }
    }

    static func location(_ node: XMLTree) -> ImportLocation? {
        let lat = node.double("lat"), lon = node.double("lon")
        guard lat != 0 || lon != 0 else { return nil }
        return ImportLocation(latitude: lat, longitude: lon, rangeMiles: max(node.double("range"), 1))
    }
}
