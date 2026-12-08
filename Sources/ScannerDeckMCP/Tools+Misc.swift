import Foundation

extension ScannerTools {
    // MARK: Favorites

    static let listFavorites = ToolDefinition(
        name: "list_favorites",
        title: "Favorites lists",
        description: """
        The scanner's favorites lists as loaded in ScannerDeck (from the SD card or a copy): each list \
        with its systems (trunked or conventional, type, avoided flag, site/department/channel counts) \
        and their ids. Use get_favorites_system for a system's departments and channels. Empty when \
        no favorites folder is open in ScannerDeck. Read-only.
        """,
        properties: ["query": Schema.string("Only systems (or lists) whose name contains this (case-insensitive).")]
    ) { args, ctx in
        let query = try args.string("query")
        let json = try await ctx.api.get("/api/favorites")
        guard json["loaded"]?.boolValue == true else {
            return ["loaded": false, "lists": [],
                    "note": "No favorites are loaded. Open the scanner's favorites (SD card or a copy) in ScannerDeck first."]
        }
        let lists = (json["lists"]?.arrayValue ?? []).compactMap { l -> JSONValue? in
            let listMatches = query.map { Format.contains(l["name"]?.stringValue, $0) } ?? true
            let systems = (l["systems"]?.arrayValue ?? []).filter { s in
                listMatches || query.map { Format.contains(s["name"]?.stringValue, $0) } ?? true
            }
            if !listMatches, systems.isEmpty { return nil }
            return .obj([
                "id": l["id"], "name": l["name"], "filename": Format.nonEmpty(l["filename"]),
                "systems": .array(systems.map { s in
                    .obj(["id": s["id"], "name": s["name"], "kind": s["kind"], "systemType": s["systemType"],
                          "avoided": s["avoided"]?.boolValue == true ? .bool(true) : nil,
                          "sites": s["siteCount"], "departments": s["departmentCount"], "channels": s["channelCount"]])
                }),
            ])
        }
        return .obj(["loaded": true, "directory": Format.nonEmpty(json["directory"]),
                     "unsavedChanges": json["isDirty"]?.boolValue == true ? .bool(true) : nil, "lists": .array(lists)])
    }

    static let favoritesSystem = ToolDefinition(
        name: "get_favorites_system",
        title: "Favorites system detail",
        description: """
        One system from the scanner's favorites: departments and their channels (talkgroups with TGID, or \
        conventional frequencies with modulation and tone), service types and avoided flags; optionally \
        the trunked sites with location and control-channel count. list and system accept the ids from \
        list_favorites or a (unique, case-insensitive) part of the name. Read-only.
        """,
        properties: [
            "list": Schema.string("Favorites list id or name."),
            "system": Schema.string("System id or name within that list."),
            "query": Schema.string("Only channels whose name, department, TGID or service type contains this (case-insensitive)."),
            "include_sites": Schema.bool("Also return the trunked system's sites.", default: false),
            "limit": Schema.int("Maximum channels to return in total.", min: 1, max: 2000, default: 150),
        ],
        required: ["list", "system"]
    ) { args, ctx in
        let listArg = try args.requiredString("list"), systemArg = try args.requiredString("system")
        let query = try args.string("query")
        let includeSites = try args.bool("include_sites", default: false)
        let limit = try args.int("limit", default: 150, in: 1 ... 2000)
        let favs = try await ctx.api.get("/api/favorites")
        guard favs["loaded"]?.boolValue == true else {
            throw ToolError("No favorites are loaded in ScannerDeck. Open the scanner's favorites there first.")
        }
        let lists = favs["lists"]?.arrayValue ?? []
        let list = try pickByIDOrName(listArg, lists, what: "favorites list")
        let system = try pickByIDOrName(systemArg, list["systems"]?.arrayValue ?? [], what: "system in \(list["name"]?.stringValue ?? "the list")")
        let detail = try await ctx.api.get("/api/favorites/lists/\(list["id"]?.stringValue ?? "")/systems/\(system["id"]?.stringValue ?? "")")

        var shown = 0, matched = 0
        var departments: [JSONValue] = []
        for d in detail["departments"]?.arrayValue ?? [] {
            let deptName = d["name"]?.stringValue ?? ""
            var channels: [JSONValue] = []
            for c in d["channels"]?.arrayValue ?? [] {
                if let query, ![c["name"]?.stringValue, c["tgid"]?.stringValue, c["serviceTypeName"]?.stringValue, deptName]
                    .contains(where: { Format.contains($0, query) }) { continue }
                matched += 1
                guard shown < limit else { continue }
                shown += 1
                channels.append(.obj([
                    "name": c["name"],
                    "tgid": Format.nonEmpty(c["tgid"]),
                    "frequencyMHz": c["frequencyMHz"],
                    "modulation": Format.nonEmpty(c["modulation"]),
                    "tone": Format.nonEmpty(c["tone"]),
                    "audioType": Format.nonEmpty(c["audioType"]),
                    "service": Format.nonEmpty(c["serviceTypeName"]),
                    "avoided": c["avoided"]?.boolValue == true ? .bool(true) : nil,
                ]))
            }
            if !channels.isEmpty || (query == nil && shown < limit) {
                departments.append(.obj(["name": d["name"], "avoided": d["avoided"]?.boolValue == true ? .bool(true) : nil,
                                         "channels": .array(channels)]))
            }
        }
        var out: JSONValue = .obj([
            "list": list["name"], "system": detail["name"], "kind": detail["kind"], "systemType": detail["systemType"],
            "avoided": detail["avoided"]?.boolValue == true ? .bool(true) : nil,
            "channelsMatched": .int(matched), "channelsReturned": .int(shown),
            "departments": .array(departments),
        ])
        if includeSites {
            out.set("sites", .array((detail["sites"]?.arrayValue ?? []).map { s in
                .obj(["name": s["name"], "avoided": s["avoided"]?.boolValue == true ? .bool(true) : nil,
                      "latitude": Format.nonEmpty(s["latitude"]), "longitude": Format.nonEmpty(s["longitude"]),
                      "rangeMiles": Format.nonEmpty(s["rangeMiles"]),
                      "frequencies": .int(s["frequencies"]?.arrayValue?.count ?? 0)])
            }))
        }
        if matched > shown { out.set("note", .string("\(matched - shown) more channels matched; use query or raise limit.")) }
        return out
    }

    static func pickByIDOrName(_ key: String, _ items: [JSONValue], what: String) throws -> JSONValue {
        if let byID = items.first(where: { $0["id"]?.stringValue?.caseInsensitiveCompare(key) == .orderedSame }) { return byID }
        let name = try NameMatch.pick(key, from: items.compactMap { $0["name"]?.stringValue }, what: what)
        return items.first { $0["name"]?.stringValue == name }!
    }

    // MARK: Audio

    static let audioStatus = ToolDefinition(
        name: "get_audio_status",
        title: "Audio input status",
        description: """
        ScannerDeck's live audio input from the scanner: whether an input is set up and capturing, the \
        device, current level (dBFS), how many web listeners are connected, whether calls are being \
        recorded to clips (and whether one is being recorded right now), microphone permission and any \
        error. Read-only.
        """
    ) { _, ctx in
        let a = try await ctx.api.get("/api/audio")
        return .obj([
            "available": a["available"], "capturing": a["running"], "device": Format.nonEmpty(a["device"]),
            "levelDBFS": a["level"].map { .obj(["rms": $0["rms"], "peak": $0["peak"]]) },
            "recordingCalls": a["recording"], "recordingCallNow": a["recordingCall"],
            "listeners": a["listeners"], "maxListeners": a["maxListeners"],
            "permission": a["permission"], "error": Format.nonEmpty(a["error"]),
        ])
    }

    // MARK: Console

    static let tailConsole = ToolDefinition(
        name: "tail_console",
        title: "Console tail",
        description: """
        The last lines of ScannerDeck's serial console, oldest first: commands sent to the scanner, its \
        replies, and app notes (e.g. "Recorded LIVE_….wav"). Each line is "seq HH:mm:ss [direction] text" \
        in local time. Pass after_seq (the lastSeq from a previous call) to get only newer lines. \
        Read-only.
        """,
        properties: [
            "limit": Schema.int("Maximum lines to return.", min: 1, max: 300, default: 30),
            "after_seq": Schema.int("Only lines with a sequence number greater than this.", min: 0),
            "direction": Schema.oneOf("Only lines of this kind.", ["sent", "received", "info"]),
            "contains": Schema.string("Only lines containing this text (case-insensitive)."),
        ]
    ) { args, ctx in
        let limit = try args.int("limit", default: 30, in: 1 ... 300)
        let after = try args.int("after_seq")
        let direction = try args.string("direction")?.lowercased()
        if let direction, !["sent", "received", "info"].contains(direction) {
            throw ToolError("direction must be sent, received or info.")
        }
        let contains = try args.string("contains")
        let filtering = direction != nil || contains != nil
        var q: [(String, String)] = [("limit", String(filtering ? 2000 : limit))]
        if let after { q.append(("after", String(after))) }
        let json = try await ctx.api.get("/api/console", q)
        let lines = (json["lines"]?.arrayValue ?? []).filter { l in
            if let direction, l["direction"]?.stringValue != direction { return false }
            if let contains, !Format.contains(l["text"]?.stringValue, contains) { return false }
            return true
        }.suffix(limit)
        let text = lines.map { l -> JSONValue in
            let time = Format.apiDate(l["time"]).map { Format.clock($0) } ?? "--:--:--"
            let text = Format.truncate(l["text"]?.stringValue ?? "", 400)
            return .string("\(l["seq"]?.intValue ?? 0) \(time) [\(l["direction"]?.stringValue ?? "?")] \(text)")
        }
        return .obj([
            "lastSeq": json["lastSeq"], "returned": .int(text.count),
            "statusPacketsShown": json["showStatusPackets"],
            "timeZone": .string(TimeZone.current.identifier),
            "lines": .array(text),
        ])
    }
}
