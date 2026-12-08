import Foundation
import ScannerKit

// "Program From What I Heard": the app glue around `HeardPlanner` (ScannerKit). The plan is
// built from the activity log + RadioReference names; it is written by merging into the loaded
// favorites (the same path as Program My Area), and reaches the SD card only through
// `FavoritesStore.save()` (which backs up the card's files first).

/// Time windows offered for the plan, in days (0 = all history).
enum HeardWindow: Int, CaseIterable, Identifiable {
    case day = 1, threeDays = 3, week = 7, twoWeeks = 14, month = 30, all = 0

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .day: return "Last 24 hours"
        case .threeDays: return "Last 3 days"
        case .week: return "Last 7 days"
        case .twoWeeks: return "Last 14 days"
        case .month: return "Last 30 days"
        case .all: return "All history"
        }
    }

    func since(now: Date = Date()) -> Date? {
        rawValue == 0 ? nil : now.addingTimeInterval(-Double(rawValue) * 86400)
    }
}

extension ActivityStore {
    /// RadioReference facts by normalised TGID: the full catalog when it's loaded (service
    /// types, audio type), else the cached name table.
    func heardInfo(system: String) -> (String) -> HeardTalkgroupInfo? {
        let items = rrTalkgroups(for: system)
        let categories = Dictionary((catalog(for: system)?.categories ?? []).map { ($0.id, $0.name) }) { a, _ in a }
        let table = rrSystemID(for: system).flatMap { nameTables[$0] }
        return { key in
            if let item = items[key] {
                let category = categories[item.categoryId] ?? table?.entry(tgid: key)?.category ?? ""
                return HeardTalkgroupInfo(item, category: category)
            }
            return table?.entry(tgid: key).map(HeardTalkgroupInfo.init)
        }
    }

    func heardCandidates(system: String, site: String?, window: HeardWindow, rules: HeardPlanRules,
                         favoritesTGIDs: Set<String>?) -> [HeardCandidate]
    {
        HeardPlanner.candidates(calls: calls, system: system, site: site, since: window.since(),
                                info: heardInfo(system: system), favoritesTGIDs: favoritesTGIDs, rules: rules)
    }
}

extension FavoritesStore {
    /// Normalised TGIDs programmed for `system` in any loaded list; nil when no favorites are loaded.
    func heardProgrammedTGIDs(system: String) -> Set<String>? {
        guard directory != nil else { return nil }
        return HeardPlanner.programmedTGIDs(in: lists.flatMap(\.document.systems), systemName: system)
    }

    /// The list's copy of a trunked system, matched by name like `FavSystem.isSameSystem`.
    func heardTargetSystem(list listID: UUID, system: String) -> FavSystem? {
        list(listID)?.document.systems.first {
            $0.isTrunk && $0.record.name.caseInsensitiveCompare(system) == .orderedSame
        }
    }

    /// Merges a heard plan into a list (nil = a new list named `newListName`). When the list
    /// doesn't have the system yet, it is created with `copySites` (copied from another list) or,
    /// if empty, the sites already in `trunk`. Edits stay in memory until `save()`.
    @discardableResult
    func programHeard(_ trunk: ImportTrunk, into listID: UUID?, newListName: String, copySites: [FavSite]) -> UUID {
        let id = listID ?? addList(named: String(newListName.prefix(32)))
        let hasSystem = heardTargetSystem(list: id, system: trunk.name) != nil
        var trunk = trunk
        if hasSystem { trunk.sites = [] } // never add sites to a system the user already set up
        importSystems(into: id) { builder in
            var system = builder.build(trunk)
            if !hasSystem, !copySites.isEmpty { system.sites = builder.copySites(copySites, into: system.record) }
            return [system]
        }
        return id
    }
}
