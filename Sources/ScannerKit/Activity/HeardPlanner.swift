import Foundation

// "Program From What I Heard": turn what the scanner heard in ID Search mode into favorites.
// Pure planning logic; the app feeds it the activity log, RadioReference names and the loaded
// favorites, and writes the result through the normal favorites import/merge path.

/// RadioReference facts about one talkgroup, from the cached name table or a full catalog.
public struct HeardTalkgroupInfo: Sendable, Hashable {
    public var alpha: String
    public var description: String
    public var category: String
    public var encryption: RREncryption
    /// Uniden service type from RadioReference tags (nil when only the name table is cached).
    public var serviceType: Int?
    /// TGID audio type from the RadioReference mode (nil when unknown).
    public var audioType: String?

    public init(alpha: String, description: String, category: String, encryption: RREncryption = .none,
                serviceType: Int? = nil, audioType: String? = nil)
    {
        self.alpha = alpha; self.description = description; self.category = category
        self.encryption = encryption; self.serviceType = serviceType; self.audioType = audioType
    }

    public init(_ entry: RRTalkgroupNames.Entry) {
        self.init(alpha: entry.alpha, description: entry.description, category: entry.category,
                  encryption: RREncryption(rawValue: entry.encryption) ?? .none)
    }

    public init(_ item: RRTalkgroupItem, category: String) {
        self.init(alpha: item.alpha, description: item.description, category: category, encryption: item.encryption,
                  serviceType: item.talkgroup.serviceType, audioType: item.talkgroup.audioType)
    }
}

/// The selection rules. The defaults are what the flow suggests before the user changes anything.
public struct HeardPlanRules: Sendable, Hashable, Codable {
    /// Suggest talkgroups heard on at least this many different days...
    public var minDays: Int = 2
    /// ...or with at least this many calls (unless they all came in one short burst).
    public var minCalls: Int = 10
    /// Talkgroups RadioReference marks as sometimes encrypted (only those the scanner didn't
    /// hear encrypted every time).
    public var includePartlyEncrypted = true
    /// Talkgroups that aren't in the RadioReference table (no name, no encryption info).
    public var includeUnlisted = false
    /// Talkgroups heard only in one short burst while the log covers 2+ days.
    public var includeVisiting = false

    public init(minDays: Int = 2, minCalls: Int = 10, includePartlyEncrypted: Bool = true,
                includeUnlisted: Bool = false, includeVisiting: Bool = false)
    {
        self.minDays = minDays; self.minCalls = minCalls; self.includePartlyEncrypted = includePartlyEncrypted
        self.includeUnlisted = includeUnlisted; self.includeVisiting = includeVisiting
    }

    public static let standard = HeardPlanRules()
}

/// Why a heard talkgroup is, or isn't, suggested.
public enum HeardVerdict: String, Sendable, Hashable, Codable {
    /// Suggested: heard on `minDays` or more days.
    case regular
    /// Suggested: `minCalls` or more calls on fewer days.
    case busy
    case alreadyInFavorites
    /// RadioReference marks it fully encrypted: the SDS100 can't decode it.
    case fullyEncrypted
    /// The scanner reported every call it heard as encrypted.
    case heardEncrypted
    /// Partly encrypted and the rules leave those out.
    case partlyEncrypted
    /// Not in the RadioReference table and the rules leave those out.
    case notOnRadioReference
    /// Only heard in one short burst (probably a unit passing through).
    case visiting
    /// Below both the days and the calls threshold.
    case tooQuiet

    public var isSuggested: Bool { self == .regular || self == .busy }

    /// Can never be programmed: already there, or impossible to listen to.
    public var isBlocked: Bool { self == .alreadyInFavorites || self == .fullyEncrypted || self == .heardEncrypted }

    public var label: String {
        switch self {
        case .regular: return "Regular"
        case .busy: return "Busy"
        case .alreadyInFavorites: return "In favorites"
        case .fullyEncrypted: return "Encrypted"
        case .heardEncrypted: return "Heard encrypted"
        case .partlyEncrypted: return "Partly encrypted"
        case .notOnRadioReference: return "Not on RR"
        case .visiting: return "Visiting"
        case .tooQuiet: return "Quiet"
        }
    }

    public func explanation(_ rules: HeardPlanRules) -> String {
        switch self {
        case .regular: return "Heard on \(rules.minDays)+ different days: regular traffic on this site."
        case .busy: return "\(rules.minCalls)+ calls, spread over more than one short burst."
        case .alreadyInFavorites: return "Already programmed in your favorites."
        case .fullyEncrypted: return "RadioReference marks it fully encrypted; the SDS100 can't decode it."
        case .heardEncrypted: return "The scanner reported every call on it as encrypted."
        case .partlyEncrypted: return "Partly encrypted on RadioReference; turn on \"Include partly encrypted\" to suggest it."
        case .notOnRadioReference: return "Not listed on RadioReference (no name or encryption info); tick it to add it as \"TGID n\"."
        case .visiting: return "\(rules.minCalls)+ calls, but all in one short burst: probably units visiting from another area."
        case .tooQuiet: return "Heard on fewer than \(rules.minDays) days and fewer than \(rules.minCalls) calls."
        }
    }
}

/// One talkgroup heard on the site in the chosen window, with its suggested favorites entry.
public struct HeardCandidate: Identifiable, Sendable, Hashable {
    /// Normalised decimal TGID (`RRTalkgroupNames.key`).
    public var tgid: String
    public var activity: TalkgroupActivity
    public var info: HeardTalkgroupInfo?
    /// nil when no favorites are loaded.
    public var inFavorites: Bool?
    public var verdict: HeardVerdict
    /// Suggested channel name (RR alpha tag, else description, else "TGID n").
    public var channelName: String
    /// Suggested department (RR category, else `HeardPlanner.unlistedDepartment`).
    public var departmentName: String
    public var serviceType: Int
    public var audioType: String

    public var id: String { tgid }
    public var tgidNumber: Int { Int(tgid) ?? Int.max }
    public var isSuggested: Bool { verdict.isSuggested }
    /// RadioReference's flag when listed, else what the scanner reported.
    public var encryption: RREncryption? { info?.encryption ?? activity.heardEncryption }
}

/// What applying a plan will do to one favorites system.
public struct HeardPreview: Sendable, Hashable {
    public struct Department: Sendable, Hashable, Identifiable {
        public var name: String
        /// False when the department already exists in the target system (channels are added to it).
        public var isNew: Bool
        public var talkgroups: [ImportTalkgroup]
        public var id: String { name }
    }

    /// The target list doesn't have this system yet; it is created (with `siteCount` sites).
    public var systemIsNew: Bool
    public var siteCount: Int
    public var departments: [Department]
    /// Picked talkgroups left out because the target system already has them.
    public var skippedDuplicates: [String]

    public var talkgroupCount: Int { departments.reduce(0) { $0 + $1.talkgroups.count } }
}

public enum HeardPlanner {
    public static let unlistedDepartment = "Not on RadioReference"
    /// Label used for the merged "site" when planning across every site of a system.
    public static let allSites = "All sites"

    // MARK: Candidates

    /// The calls of `system` (and `site`, or every site when nil) since `since`, with TGIDs
    /// normalised so `TGID:03152`, `03152` and `3152` count as one talkgroup.
    public static func calls(_ calls: [CallRecord], system: String, site: String?, since: Date?) -> [CallRecord] {
        calls.compactMap { c in
            guard c.system == system, site == nil || c.site == site, since.map({ c.start >= $0 }) ?? true else { return nil }
            let key = RRTalkgroupNames.key(c.tgid)
            guard !key.isEmpty else { return nil }
            var c = c
            c.tgid = key
            if site == nil { c.site = allSites }
            return c
        }
    }

    /// Every talkgroup heard, busiest first, each with a verdict under `rules`.
    /// - Parameters:
    ///   - info: RadioReference facts by normalised TGID.
    ///   - favoritesTGIDs: normalised TGIDs already programmed for this system; nil when no
    ///     favorites are loaded (nothing is then treated as already programmed).
    public static func candidates(calls all: [CallRecord], system: String, site: String?, since: Date?,
                                  info: (String) -> HeardTalkgroupInfo?, favoritesTGIDs: Set<String>?,
                                  rules: HeardPlanRules = .standard, calendar: Calendar = .current) -> [HeardCandidate]
    {
        let window = calls(all, system: system, site: site, since: since)
        return ActivityAnalyzer.summarize(window, calendar: calendar).map { a in
            let rr = info(a.tgid)
            let inFavorites = favoritesTGIDs.map { $0.contains(a.tgid) }
            var candidate = HeardCandidate(
                tgid: a.tgid, activity: a, info: rr, inFavorites: inFavorites, verdict: .tooQuiet,
                channelName: channelName(tgid: a.tgid, info: rr, heardName: a.heardName),
                departmentName: String((rr.map { $0.category.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
                    ?? unlistedDepartment).prefix(64)),
                serviceType: rr?.serviceType ?? guessServiceType(rr),
                audioType: rr?.audioType ?? "ALL"
            )
            candidate.verdict = verdict(for: candidate, rules: rules)
            return candidate
        }
    }

    /// Applies the rules in order: already programmed, can't be heard, excluded kinds, activity.
    public static func verdict(for c: HeardCandidate, rules: HeardPlanRules) -> HeardVerdict {
        if c.inFavorites == true { return .alreadyInFavorites }
        if c.info?.encryption == .full { return .fullyEncrypted }
        if c.activity.heardEncryption == .full { return .heardEncrypted }
        if c.info?.encryption == .partial, !rules.includePartlyEncrypted { return .partlyEncrypted }
        if c.info == nil, !rules.includeUnlisted { return .notOnRadioReference }
        if c.activity.distinctDays >= max(1, rules.minDays) { return .regular }
        guard c.activity.calls >= max(1, rules.minCalls) else { return .tooQuiet }
        // Busy, but only in one short burst while the log covers 2+ days.
        if c.activity.pattern == .visiting, !rules.includeVisiting { return .visiting }
        return .busy
    }

    /// Normalised TGIDs already programmed for `systemName` (any department, any list).
    public static func programmedTGIDs(in systems: [FavSystem], systemName: String) -> Set<String> {
        var out = Set<String>()
        for sys in systems where sys.isTrunk && sys.record.name.caseInsensitiveCompare(systemName) == .orderedSame {
            for dept in sys.departments {
                for ch in dept.channels where ch.type == RecordType.tgid {
                    let key = RRTalkgroupNames.key(ch.tgid)
                    if !key.isEmpty { out.insert(key) }
                }
            }
        }
        return out
    }

    static func channelName(tgid: String, info: HeardTalkgroupInfo?, heardName: String) -> String {
        if let info {
            let alpha = info.alpha.trimmingCharacters(in: .whitespaces)
            let desc = info.description.trimmingCharacters(in: .whitespaces)
            let name = alpha.isEmpty ? desc : alpha
            if !name.isEmpty { return String(name.prefix(64)) }
        }
        // Logged names before RR naming were placeholders ("TGID:11801", "11801").
        let heard = heardName.trimmingCharacters(in: .whitespaces)
        if !heard.isEmpty, !heard.uppercased().hasPrefix("TGID"), !heard.allSatisfy(\.isNumber) {
            return String(heard.prefix(64))
        }
        return "TGID \(tgid)"
    }

    /// A Uniden service type from RadioReference words, used when only the name table (no tags)
    /// is cached. Falls back to Other.
    public static func guessServiceType(_ info: HeardTalkgroupInfo?) -> Int {
        guard let info else { return ServiceType.other }
        let text = " \(info.alpha) \(info.description) \(info.category) ".lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        let dispatch = has("dispatch", "911", "disp", "page", "paging")
        if has("fire", "mabas") { return dispatch ? 3 : 8 }
        if has("ems", "ambulance", "medical", "aeromed") { return has("hospital") && !dispatch ? 12 : (dispatch ? 4 : 9) }
        if has("police", "sheriff", "law", "lein", "trooper", "state police") { return dispatch ? 2 : 7 }
        if has("hospital", "health") { return 12 }
        if has("interop", "mutual aid", "event", "statewide") { return 11 }
        if has("corrections") { return 37 }
        if has("school", "college", "universit") { return 32 }
        if has("security") { return 33 }
        if has("mdot", "transportation", "transit", "road") { return 26 }
        if has("public works", "dpw") { return 14 }
        if has("energy", "utilit", "electric", "water") { return 34 }
        if has("federal") { return 16 }
        if has("government") { return 21 }
        return ServiceType.other
    }

    // MARK: Import

    /// The picked talkgroups as one trunk import, grouped into departments (in name order, the
    /// unlisted department last; talkgroups by TGID). `renames` overrides channel names by
    /// TGID, `departments` overrides departments by TGID. Fully encrypted talkgroups and those
    /// in `excluding` (normalised TGIDs already in the target system) are never included.
    public static func makeImport(_ picked: [HeardCandidate], systemName: String, systemType: String,
                                  renames: [String: String] = [:], departments: [String: String] = [:],
                                  excluding: Set<String> = [], sites: [ImportSite] = []) -> ImportTrunk
    {
        var groups: [String: [(Int, ImportTalkgroup)]] = [:]
        var seen = Set<String>()
        for c in picked where !c.verdict.isBlocked && c.info?.encryption != .full && !excluding.contains(c.tgid) {
            guard seen.insert(c.tgid).inserted else { continue }
            let name = clean(renames[c.tgid]) ?? c.channelName
            let dept = clean(departments[c.tgid]) ?? c.departmentName
            let tg = ImportTalkgroup(name: String(name.prefix(64)), tgid: c.tgid, audioType: c.audioType,
                                     serviceType: c.serviceType, avoided: false)
            groups[String(dept.prefix(64)), default: []].append((c.tgidNumber, tg))
        }
        let names = groups.keys.sorted { a, b in
            if (a == unlistedDepartment) != (b == unlistedDepartment) { return b == unlistedDepartment }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return ImportTrunk(name: systemName, type: systemType, sites: sites, groups: names.map { name in
            ImportGroup(name: name, items: (groups[name] ?? []).sorted { $0.0 < $1.0 }.map(\.1))
        })
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// What merging `trunk` into `existing` (the target list's copy of the system, or nil when
    /// the list doesn't have it) will add. Mirrors `FavSystem.merge`: departments match by
    /// exact name; a TGID the system already has anywhere is skipped.
    public static func preview(_ trunk: ImportTrunk, into existing: FavSystem?) -> HeardPreview {
        let have = existing.map { programmedTGIDs(in: [$0], systemName: $0.record.name) } ?? []
        var skipped: [String] = []
        var depts: [HeardPreview.Department] = []
        for group in trunk.groups {
            var items: [ImportTalkgroup] = []
            for tg in group.items {
                if have.contains(RRTalkgroupNames.key(tg.tgid)) { skipped.append(tg.tgid) } else { items.append(tg) }
            }
            guard !items.isEmpty else { continue }
            let isNew = !(existing?.departments.contains { $0.record.name == group.name } ?? false)
            depts.append(.init(name: group.name, isNew: isNew, talkgroups: items))
        }
        return HeardPreview(systemIsNew: existing == nil, siteCount: existing == nil ? trunk.sites.count : 0,
                            departments: depts, skippedDuplicates: skipped)
    }

    /// Sites to give a new copy of the system: those of an existing favorites copy whose name
    /// matches the heard site, else all of the first copy's sites. Empty when no copy has sites.
    public static func sitesToCopy(from systems: [FavSystem], systemName: String, heardSite: String?) -> [FavSite] {
        let copies = systems.filter {
            $0.isTrunk && !$0.sites.isEmpty && $0.record.name.caseInsensitiveCompare(systemName) == .orderedSame
        }
        if let heardSite, !heardSite.isEmpty {
            for sys in copies {
                let match = sys.sites.filter { $0.record.name.caseInsensitiveCompare(heardSite) == .orderedSame }
                if !match.isEmpty { return match }
            }
        }
        return copies.first?.sites ?? []
    }
}

public extension HPEBuilder {
    /// A copy of `record` with a fresh own id and its parent id pointed at `parent`. Records
    /// written by the scanner/Sentinel (blank id columns) are copied as they are.
    mutating func copy(_ record: HPERecord, parent: HPERecord?) -> HPERecord {
        var r = HPERecord(type: record.type, fields: record.fields)
        guard let keys = HPEBuilder.idKeys[record.type] else { return r }
        if let own = keys.first, r.idValue(own) != nil { r.setIdValue(own, allocateId()) }
        if keys.count > 1, r.idValue(keys[1]) != nil, let parent, let parentId = HPEBuilder.ownId(of: parent) {
            r.setIdValue(keys[1], parentId)
        }
        return r
    }

    /// Copies sites (with their frequencies and extras) into another system record.
    mutating func copySites(_ sites: [FavSite], into system: HPERecord) -> [FavSite] {
        sites.map { site in
            let record = copy(site.record, parent: system)
            // Extras (e.g. band plans) that point at the old site follow the copy.
            var extras = site.extras.map { HPERecord(type: $0.type, fields: $0.fields) }
            if let old = HPEBuilder.ownId(of: site.record), let new = HPEBuilder.ownId(of: record) {
                for i in extras.indices {
                    extras[i].fields = extras[i].fields.map { $0 == "SiteId=\(old)" ? "SiteId=\(new)" : $0 }
                }
            }
            return FavSite(record: record, extras: extras, frequencies: site.frequencies.map { copy($0, parent: record) })
        }
    }
}
