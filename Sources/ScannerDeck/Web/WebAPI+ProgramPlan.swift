import Foundation
import ScannerKit

/// Read-only "Program From What I Heard" plan (docs/PROGRAM_FROM_ACTIVITY.md). Programming
/// itself is Mac-only for now: it edits the SD card.
///
/// `GET /api/activity/program-plan?system=…&site=…[&days=7][&minDays=2][&minCalls=10]
///   [&partlyEncrypted=1][&unlisted=0][&visiting=0]` — `days=0` means all history; `site` may be
/// empty, or omitted for every site.
extension WebAPI {
    func programPlan(_ req: HTTPRequest) -> HTTPResponse {
        guard let system = req.query["system"] else { return Self.badRequest("system is required.") }
        let site = req.query["site"]
        let days = req.query["days"].flatMap(Int.init) ?? HeardWindow.week.rawValue
        guard days >= 0 else { return Self.badRequest("days must be 0 (all history) or more.") }
        var rules = HeardPlanRules.standard
        if let v = req.query["minDays"].flatMap(Int.init) { rules.minDays = max(1, v) }
        if let v = req.query["minCalls"].flatMap(Int.init) { rules.minCalls = max(1, v) }
        func flag(_ name: String) -> Bool? { req.query[name].map { ["1", "true", "yes", "on"].contains($0.lowercased()) } }
        if let v = flag("partlyEncrypted") { rules.includePartlyEncrypted = v }
        if let v = flag("unlisted") { rules.includeUnlisted = v }
        if let v = flag("visiting") { rules.includeVisiting = v }

        let since: Date? = days == 0 ? nil : Date().addingTimeInterval(-Double(days) * 86400)
        let candidates = HeardPlanner.candidates(calls: activity.calls, system: system, site: site, since: since,
                                                 info: activity.heardInfo(system: system),
                                                 favoritesTGIDs: favorites.heardProgrammedTGIDs(system: system), rules: rules)
        guard !candidates.isEmpty else { return Self.notFound("Nothing was heard on that system and site in this window.") }
        return .json(ProgramPlanDTO(system: system, site: site, days: days, since: since, rules: rules,
                                    favoritesLoaded: favorites.directory != nil, candidates: candidates))
    }
}

struct ProgramPlanDTO: Encodable {
    struct Talkgroup: Encodable {
        var tgid: String
        var name: String
        var department: String
        var alpha: String?
        var description: String?
        var category: String?
        var encryption: String
        var serviceType: Int
        var calls: Int
        var airtimeSeconds: Double
        var distinctDays: Int
        var firstHeard: Date
        var lastHeard: Date
        var pattern: String
        var inFavorites: Bool?
        var verdict: String
        var suggested: Bool
        var explanation: String
    }

    var system: String
    var site: String?
    var days: Int
    var since: Date?
    var rules: HeardPlanRules
    var favoritesLoaded: Bool
    var counts: [String: Int]
    var suggestedCount: Int
    var talkgroups: [Talkgroup]

    init(system: String, site: String?, days: Int, since: Date?, rules: HeardPlanRules, favoritesLoaded: Bool,
         candidates: [HeardCandidate])
    {
        self.system = system; self.site = site; self.days = days; self.since = since
        self.rules = rules; self.favoritesLoaded = favoritesLoaded
        counts = Dictionary(grouping: candidates, by: \.verdict.rawValue).mapValues(\.count)
        suggestedCount = candidates.filter(\.isSuggested).count
        talkgroups = candidates.map { c in
            Talkgroup(tgid: c.tgid, name: c.channelName, department: c.departmentName, alpha: c.info?.alpha,
                      description: c.info?.description, category: c.info?.category,
                      encryption: c.encryption.map(TalkgroupRowDTO.encryptionName) ?? "unknown",
                      serviceType: c.serviceType, calls: c.activity.calls,
                      airtimeSeconds: (c.activity.airtime * 10).rounded() / 10, distinctDays: c.activity.distinctDays,
                      firstHeard: c.activity.firstHeard, lastHeard: c.activity.lastHeard,
                      pattern: c.activity.pattern.rawValue, inFavorites: c.inFavorites, verdict: c.verdict.rawValue,
                      suggested: c.isSuggested, explanation: c.verdict.explanation(rules))
        }
    }
}
