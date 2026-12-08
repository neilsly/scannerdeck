import Foundation
import ScannerKit

extension ScannerTools {
    static let activityOverview = ToolDefinition(
        name: "get_activity_overview",
        title: "Site Activity overview",
        description: """
        Long-term Site Activity logged by ScannerDeck (all calls ever logged, imported from the scanner's \
        Discovery runs or recorded live): each system with its RadioReference link and, per site, the call \
        count and when logging began. Use the system/site names here with get_talkgroup_activity and \
        list_clips. Read-only.
        """
    ) { _, ctx in
        let json = try await ctx.api.get("/api/activity")
        let systems = (json["systems"]?.arrayValue ?? []).map { s -> JSONValue in
            let sites = (s["sites"]?.arrayValue ?? []).map { site -> JSONValue in
                .obj(["name": site["name"], "calls": site["calls"],
                      "loggedSince": Format.apiDate(site["loggedSince"]).map { .string(Format.time($0)) }])
            }
            return .obj(["name": s["name"],
                         "radioReference": s["rr"].map { .obj(["systemId": $0["systemId"], "name": $0["name"]]) },
                         "radioReferenceProblem": Format.nonEmpty(s["rrProblem"]),
                         "sites": .array(sites)])
        }
        var out: JSONValue = .obj(["recordingLiveCalls": json["recording"], "busy": Format.nonEmpty(json["busy"]),
                                   "systems": .array(systems)])
        if systems.isEmpty { out.set("note", "Nothing has been logged yet.") }
        return out
    }

    /// Resolves a system (and site) against `/api/activity`, so models can pass partial names.
    static func resolvePlace(_ ctx: ToolContext, system: String, site: String?) async throws -> (system: String, site: String) {
        let json = try await ctx.api.get("/api/activity")
        let systems = json["systems"]?.arrayValue ?? []
        let name = try NameMatch.pick(system, from: systems.compactMap { $0["name"]?.stringValue }, what: "logged system")
        let entry = systems.first { $0["name"]?.stringValue == name }
        let sites = entry?["sites"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        if let site {
            if sites.contains(site) { return (name, site) }
            if site.isEmpty { throw ToolError("\(name) has no calls logged without a site. Sites: \(sites.map { "\"\($0)\"" }.joined(separator: ", ")).") }
            return (name, try NameMatch.pick(site, from: sites, what: "site of \(name)"))
        }
        if sites.count == 1 { return (name, sites[0]) }
        throw ToolError("\(name) has several logged sites; pass site. Sites: \(sites.map { "\"\($0)\"" }.joined(separator: ", ")).")
    }

    static let talkgroupActivity = ToolDefinition(
        name: "get_talkgroup_activity",
        title: "Talkgroup statistics",
        description: """
        Per-talkgroup statistics for one system and site from ScannerDeck's Site Activity log: TGID, name \
        and category (RadioReference when known), call count, total airtime, first/last heard, distinct \
        days, distinct units, busiest hours, activity pattern, encryption, number of recorded clips and \
        whether it is in the scanner's favorites. Sorted by calls unless sort_by says otherwise. Get \
        system/site names from get_activity_overview. Read-only.
        """,
        properties: [
            "system": systemArg,
            "site": siteArg,
            "query": Schema.string("Only talkgroups whose name, category or TGID contains this (case-insensitive)."),
            "talkgroup": tgidArg,
            "sort_by": Schema.oneOf("Sort order (descending).", ["calls", "airtime", "last_heard", "first_heard", "units"], default: "calls"),
            "min_calls": Schema.int("Only talkgroups with at least this many calls.", min: 0),
            "encryption": Schema.oneOf("Only talkgroups with this encryption status.", ["none", "partial", "full"]),
            "include_hour_counts": Schema.bool("Add hourCounts: calls per local hour of day, 24 numbers from midnight.", default: false),
            "limit": Schema.int("Maximum talkgroups to return.", min: 1, max: 500, default: 25),
        ],
        required: ["system"]
    ) { args, ctx in
        let place = try await resolvePlace(ctx, system: try args.requiredString("system"), site: try args.rawString("site"))
        let query = try args.string("query")
        let tgid = try args.string("talkgroup").map(Format.normalizeTGID)
        let sort = try args.string("sort_by") ?? "calls"
        guard ["calls", "airtime", "last_heard", "first_heard", "units"].contains(sort) else {
            throw ToolError("sort_by must be calls, airtime, last_heard, first_heard or units.")
        }
        let minCalls = try args.int("min_calls")
        let encryption = try args.string("encryption")?.lowercased()
        let hours = try args.bool("include_hour_counts", default: false)
        let limit = try args.int("limit", default: 25, in: 1 ... 500)

        let json = try await ctx.api.get("/api/activity/talkgroups", [("system", place.system), ("site", place.site)])
        let all = json["talkgroups"]?.arrayValue ?? []
        var rows = all.filter { t in
            if let query, !["name", "category", "tgid"].contains(where: { Format.contains(t[$0]?.stringValue, query) }) { return false }
            if let tgid, Format.normalizeTGID(t["tgid"]?.stringValue ?? "") != tgid { return false }
            if let minCalls, (t["calls"]?.intValue ?? 0) < minCalls { return false }
            if let encryption, t["encryption"]?.stringValue != encryption { return false }
            return true
        }
        func key(_ t: JSONValue) -> Double {
            switch sort {
            case "airtime": return t["airtimeSeconds"]?.doubleValue ?? 0
            case "last_heard": return Format.apiDate(t["lastHeard"])?.timeIntervalSince1970 ?? 0
            case "first_heard": return Format.apiDate(t["firstHeard"])?.timeIntervalSince1970 ?? 0
            case "units": return Double(t["unitCount"]?.intValue ?? 0)
            default: return Double(t["calls"]?.intValue ?? 0)
            }
        }
        if sort != "calls" { rows.sort { key($0) > key($1) } }
        let matched = rows.count
        rows = Array(rows.prefix(limit))

        var patterns: [(String, JSONValue)] = []
        let out = rows.map { t -> JSONValue in
            if let p = t["pattern"]?.stringValue, !patterns.contains(where: { $0.0 == p }),
               let e = t["patternExplanation"] { patterns.append((p, e)) }
            let enc = t["encryption"]?.stringValue
            return .obj([
                "tgid": t["tgid"],
                "name": Format.nonEmpty(t["name"]),
                "category": Format.nonEmpty(t["category"]),
                "nameSource": t["nameSource"],
                "calls": t["calls"],
                "airtimeSeconds": t["airtimeSeconds"],
                "firstHeard": Format.apiDate(t["firstHeard"]).map { .string(Format.time($0)) },
                "lastHeard": Format.apiDate(t["lastHeard"]).map { .string(Format.time($0)) },
                "distinctDays": t["distinctDays"],
                "unitCount": t["unitCount"],
                "busiestHours": Format.nonEmpty(t["busiestHours"]),
                "pattern": t["pattern"],
                "encryption": enc == nil || enc == "none" ? nil : .string(enc!),
                "clipCount": t["clipCount"],
                "inFavorites": t["inFavorites"],
                "hourCounts": hours ? t["hourCounts"] : nil,
            ])
        }
        var result: JSONValue = .obj([
            "system": .string(place.system),
            "site": .string(place.site),
            "favoritesLoaded": json["favoritesLoaded"],
            "talkgroupsLogged": .int(all.count),
            "matched": .int(matched),
            "returned": .int(out.count),
            "talkgroups": .array(out),
        ])
        if !patterns.isEmpty { result.set("patterns", .object(patterns)) }
        if matched > out.count { result.set("note", .string("\(matched - out.count) more matched; raise limit (max 500) or filter.")) }
        return result
    }

    // MARK: Clips

    static let listClips = ToolDefinition(
        name: "list_clips",
        title: "List audio clips",
        description: """
        Recorded audio clips (WAV) for one talkgroup, newest first: time, duration, the Discovery run or \
        "Live", size, an id, and (by default) the local file path on this Mac, so you can play, transcribe \
        or analyse the audio directly. Use get_talkgroup_activity to see which talkgroups have clips \
        (clipCount). Read-only.
        """,
        properties: [
            "system": systemArg,
            "site": siteArg,
            "talkgroup": tgidArg,
            "since": Schema.string("Only clips recorded at or after this time. " + Format.timeHelp),
            "until": Schema.string("Only clips recorded before this time. Same formats as since."),
            "include_paths": Schema.bool("Include each clip's local file path.", default: true),
            "limit": Schema.int("Maximum clips to return.", min: 1, max: 200, default: 20),
        ],
        required: ["system", "talkgroup"]
    ) { args, ctx in
        let now = ctx.now()
        let place = try await resolvePlace(ctx, system: try args.requiredString("system"), site: try args.rawString("site"))
        let tgid = Format.normalizeTGID(try args.requiredString("talkgroup"))
        let since = try args.string("since").map { try time($0, "since", now: now) }
        let until = try args.string("until").map { try time($0, "until", now: now) }
        let paths = try args.bool("include_paths", default: true)
        let limit = try args.int("limit", default: 20, in: 1 ... 200)

        let json = try await ctx.api.get("/api/clips", [("system", place.system), ("site", place.site), ("tgid", tgid)])
        let all = json["clips"]?.arrayValue ?? []
        let sorted = all.sorted { (Format.apiDate($0["time"]) ?? .distantPast) > (Format.apiDate($1["time"]) ?? .distantPast) }
        let filtered = sorted.filter { c in
            let t = Format.apiDate(c["time"])
            if let since, (t ?? .distantPast) < since { return false }
            if let until, (t ?? .distantFuture) >= until { return false }
            return true
        }
        var clips: [JSONValue] = []
        for c in filtered.prefix(limit) {
            let id = c["id"]?.stringValue ?? ""
            var o: JSONValue = .obj([
                "id": .string(id),
                "time": Format.apiDate(c["time"]).map { .string(Format.time($0)) },
                "durationSeconds": c["durationSeconds"],
                "run": Format.nonEmpty(c["run"]),
                "sizeBytes": c["sizeBytes"],
            ])
            if paths, let url = await ctx.clips.url(for: id) {
                o.set("path", .string(url.path))
            } else if let url = c["url"]?.stringValue {
                o.set("url", .string(ctx.api.absoluteURL(url)))
            }
            clips.append(o)
        }
        var out: JSONValue = .obj([
            "system": .string(place.system), "site": .string(place.site), "tgid": .string(tgid),
            "name": json["name"],
            "totalClips": .int(all.count), "matched": .int(filtered.count), "returned": .int(clips.count),
            "clips": .array(clips),
        ])
        if filtered.count > clips.count { out.set("note", .string("\(filtered.count - clips.count) older clips not shown; use since/until or raise limit.")) }
        if paths, clips.contains(where: { $0["path"] == nil }) {
            out.set("pathNote", .string("Some clip files weren't found under \(ctx.clips.root.path)."))
        }
        return out
    }

    static let getClip = ToolDefinition(
        name: "get_clip",
        title: "Clip file",
        description: """
        Details of one recorded audio clip: its local WAV file path on this Mac (readable by other tools \
        for playback or transcription), size, duration and audio format, and the folder it is filed under \
        (system/site/TGID). Takes a clip id from search_hits (clipId) or list_clips (id); a clip URL \
        like /clips/<id>.wav also works. Read-only; the file is not modified.
        """,
        properties: ["clip_id": Schema.string("16-character clip id, or a /clips/<id>.wav URL.")],
        required: ["clip_id"]
    ) { args, ctx in
        let raw = try args.requiredString("clip_id")
        guard let id = clipID(fromURL: raw) else {
            throw ToolError("clip_id must be a 16-character hex clip id (from search_hits or list_clips).")
        }
        guard let url = await ctx.clips.url(for: id) else {
            throw ToolError("No clip file with id \(id) under \(ctx.clips.root.path). It may have been deleted, or "
                + "recorded somewhere else (set SCANNERDECK_CLIPS_DIR if the clips folder moved).")
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue
        let info = WAVInfo.read(url)
        let rel = ClipCatalog.relativePath(of: url, root: ctx.clips.root)
        let folders = rel.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)
        return .obj([
            "id": .string(id),
            "path": .string(url.path),
            "sizeBytes": size.map(JSONValue.int),
            "durationSeconds": info.map { .double(($0.duration * 100).rounded() / 100) },
            "format": info.map { .string("\($0.formatTag == 1 || $0.formatTag == 0xFFFE ? "PCM" : "format \($0.formatTag)") "
                    + "\($0.bitsPerSample)-bit, \($0.sampleRate) Hz, \($0.channels == 1 ? "mono" : "\($0.channels) channels")") },
            "folder": folders.isEmpty ? nil : .string(folders.joined(separator: "/")),
            "url": .string(ctx.api.absoluteURL("/clips/\(id).wav")),
        ])
    }
}
