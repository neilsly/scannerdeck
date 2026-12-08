import Foundation

extension ScannerTools {
    /// The app keeps at most this many hits and serves at most this many per request.
    static let hitFetchLimit = 5000

    static let searchHits = ToolDefinition(
        name: "search_hits",
        title: "Search recent hits",
        description: """
        Recent calls ("hits") the scanner stopped on, newest first, from ScannerDeck's live hit log \
        (kept in memory by the app: up to the last 5000 calls since it was last cleared). Each hit has \
        start time, duration, system, site, department, channel/talkgroup name, TGID, unit ID, \
        frequency; nameFromRR=true when the name came from RadioReference; clipId/clipURL when the \
        call's audio was recorded (pass clipId to get_clip for the local WAV file). All filters are \
        optional and combine with AND. For long-term statistics per talkgroup use get_talkgroup_activity \
        instead. Read-only.
        """,
        properties: [
            "query": Schema.string("Text to find (case-insensitive) in system, site, department, channel name, TGID, frequency or unit ID."),
            "system": Schema.string("Only hits whose system name contains this (case-insensitive)."),
            "site": Schema.string("Only hits whose site name contains this (case-insensitive)."),
            "talkgroup": Schema.string("Only this talkgroup: TGID number such as \"3359\" (\"TGID:3359\" also works); exact match."),
            "unit_id": Schema.string("Only hits from this radio unit ID (exact match)."),
            "since": Schema.string("Only hits that started at or after this time. " + Format.timeHelp),
            "until": Schema.string("Only hits that started before this time. Same formats as since."),
            "min_duration_seconds": Schema.number("Only calls at least this long.", min: 0),
            "with_clip_only": Schema.bool("Only hits that have a recorded audio clip.", default: false),
            "include_clip_paths": Schema.bool("Add clipPath, the clip's local file path on this Mac, for hits with audio.", default: false),
            "limit": Schema.int("Maximum hits to return.", min: 1, max: 200, default: 20),
        ]
    ) { args, ctx in
        try await searchHitsHandler(args, ctx)
    }

    static func searchHitsHandler(_ args: ToolArguments, _ ctx: ToolContext) async throws -> JSONValue {
        let now = ctx.now()
        let query = try args.string("query")
        let system = try args.string("system")
        let site = try args.string("site")
        let tgid = try args.string("talkgroup").map(Format.normalizeTGID)
        let unit = try args.string("unit_id")
        let since = try args.string("since").map { try time($0, "since", now: now) }
        let until = try args.string("until").map { try time($0, "until", now: now) }
        let minDuration = try args.double("min_duration_seconds")
        let clipOnly = try args.bool("with_clip_only", default: false)
        let paths = try args.bool("include_clip_paths", default: false)
        let limit = try args.int("limit", default: 20, in: 1 ... 200)

        // Filtered here rather than with the API's `q`, which doesn't look at the site.
        let json = try await ctx.api.get("/api/hits", [("limit", String(hitFetchLimit))])
        let all = json["hits"]?.arrayValue ?? []

        var matched: [JSONValue] = []
        var matchedCount = 0
        for h in all {
            let start = Format.apiDate(h["start"])
            if let since, let start, start < since { continue }
            if let until, let start, start >= until { continue }
            if (since != nil || until != nil), start == nil { continue }
            if let system, !Format.contains(h["system"]?.stringValue, system) { continue }
            if let site, !Format.contains(h["site"]?.stringValue, site) { continue }
            if let tgid, Format.normalizeTGID(h["tgid"]?.stringValue ?? "") != tgid { continue }
            if let unit, (h["unitID"]?.stringValue ?? "").caseInsensitiveCompare(unit) != .orderedSame { continue }
            if let minDuration, (h["durationSeconds"]?.doubleValue ?? 0) < minDuration { continue }
            if clipOnly, Format.nonEmpty(h["clipURL"]) == nil { continue }
            if let query, !["system", "site", "department", "channel", "tgid", "frequency", "unitID"]
                .contains(where: { Format.contains(h[$0]?.stringValue, query) }) { continue }
            matchedCount += 1
            if matched.count < limit { matched.append(h) }
        }

        // Hoist system/site when every returned hit shares them.
        let systems = Set(matched.map { $0["system"]?.stringValue ?? "" })
        let sites = Set(matched.map { $0["site"]?.stringValue ?? "" })
        let commonSystem = systems.count == 1 ? systems.first : nil
        let commonSite = sites.count == 1 && commonSystem != nil ? sites.first : nil

        var hits: [JSONValue] = []
        for h in matched {
            var o: JSONValue = .obj([
                "start": Format.apiDate(h["start"]).map { .string(Format.time($0)) },
                "durationSeconds": h["durationSeconds"],
                "system": commonSystem == nil ? Format.nonEmpty(h["system"]) : nil,
                "site": commonSite == nil ? Format.nonEmpty(h["site"]) : nil,
                "department": Format.nonEmpty(h["department"]),
                "channel": Format.nonEmpty(h["channel"]),
                "tgid": Format.nonEmpty(h["tgid"]),
                "unitID": Format.nonEmpty(h["unitID"]),
                "frequency": Format.nonEmpty(h["frequency"]),
                "nameFromRR": h["nameFromRR"]?.boolValue == true ? .bool(true) : nil,
            ])
            if let clip = h["clipURL"]?.stringValue, !clip.isEmpty {
                let id = clipID(fromURL: clip)
                o.set("clipId", id.map(JSONValue.string))
                o.set("clipURL", .string(ctx.api.absoluteURL(clip)))
                if paths, let id, let url = await ctx.clips.url(for: id) { o.set("clipPath", .string(url.path)) }
            }
            hits.append(o)
        }

        var out: JSONValue = .obj([
            "now": .string(Format.time(now)),
            "hitLogSize": json["total"],
            "matched": .int(matchedCount),
            "returned": .int(hits.count),
            "system": commonSystem.flatMap { $0.isEmpty ? nil : .string($0) },
            "site": commonSite.flatMap { $0.isEmpty ? nil : .string($0) },
            "hits": .array(hits),
        ])
        if matchedCount > hits.count {
            out.set("note", .string("\(matchedCount - hits.count) more matched; narrow the filters or raise limit (max 200)."))
        } else if hits.isEmpty, all.isEmpty {
            out.set("note", "The hit log is empty (the scanner may not be connected, or the log was cleared).")
        }
        if hits.contains(where: { $0["clipURL"] != nil }) {
            out.set("clipNote", "clipURL needs the ScannerDeck access code (Authorization: Bearer). Use get_clip with clipId for the local file.")
        }
        return out
    }

    static func time(_ raw: String, _ name: String, now: Date) throws -> Date {
        guard let d = Format.parseTime(raw, now: now) else { throw ToolError("\(name): can't read \"\(raw)\". " + Format.timeHelp) }
        return d
    }

    /// `/clips/<id>.wav` (or a full URL to it) → `<id>`.
    static func clipID(fromURL s: String) -> String? {
        var name = s
        if let q = name.firstIndex(of: "?") { name = String(name[..<q]) }
        name = String(name.split(separator: "/").last ?? "")
        if name.lowercased().hasSuffix(".wav") { name = String(name.dropLast(4)) }
        name = name.lowercased()
        return name.utf8.count == 16 && name.allSatisfy(\.isHexDigit) ? name : nil
    }
}
