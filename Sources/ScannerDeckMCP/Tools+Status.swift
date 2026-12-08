import Foundation

extension ScannerTools {
    static let scannerStatus = ToolDefinition(
        name: "get_scanner_status",
        title: "Scanner status",
        description: """
        What the SDS100 scanner is doing right now, from ScannerDeck's live serial link: connection state, \
        mode (e.g. "Trunk Scan"), favorites list, system, site, department, channel/talkgroup name, TGID, \
        unit ID, frequency, signal (0-5 bars) and RSSI, volume, squelch, hold, whether a call is active \
        (onChannel), ID Search on/off when the display says so, and any app error. nameFromRR=true means \
        the channel/department names come from RadioReference, not the scanner's favorites. Read-only.
        """,
        properties: ["include_display_text": Schema.bool("Also return the raw lines drawn on the scanner's LCD.", default: false)]
    ) { args, ctx in
        let json = try await ctx.api.get("/api/status")
        return statusSummary(json, includeDisplayText: try args.bool("include_display_text", default: false), now: ctx.now())
    }

    /// From the display text, as `ScannerInfo.idSearch`: "ID Searching..." / "ID Scanning..." while
    /// idle, or the "ID Search On/Off" popup. nil when the display doesn't say (e.g. during a call).
    static func idSearch(displayText: [String]) -> Bool? {
        for text in displayText.reversed() {
            let t = text.lowercased()
            if t.contains("id search on") || t.contains("id searching") { return true }
            if t.contains("id search off") || t.contains("id scanning") { return false }
        }
        return nil
    }

    /// A compact view of `LiveStatusDTO`.
    static func statusSummary(_ s: JSONValue, includeDisplayText: Bool, now: Date) -> JSONValue {
        let c = s["connection"]
        let state = c?["state"]?.stringValue ?? "unknown"
        var connection: JSONValue = .obj(["state": .string(state), "model": Format.nonEmpty(c?["model"]),
                                          "firmware": Format.nonEmpty(c?["firmware"]), "port": Format.nonEmpty(c?["port"])])
        if let usb = c?["usbSwitch"]?.stringValue, usb != "none" { connection.set("usbSwitch", .string(usb)) }
        if let last = Format.apiDate(c?["lastUpdate"]) { connection.set("lastUpdate", .string(Format.time(last))) }

        var out: JSONValue = .obj(["now": .string(Format.time(now)), "connection": connection])
        if let sc = s["scanner"], case .object = sc {
            let display = sc["displayText"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let flags = sc["flags"]
            var scanner: JSONValue = .obj([
                "mode": Format.nonEmpty(sc["mode"]),
                "screen": Format.nonEmpty(sc["screen"]),
                "favoritesList": Format.nonEmpty(sc["favoritesList"]),
                "system": Format.nonEmpty(sc["system"]),
                "systemType": Format.nonEmpty(sc["systemType"]),
                "site": Format.nonEmpty(sc["site"]),
                "department": Format.nonEmpty(sc["department"]),
                "channel": Format.nonEmpty(sc["channel"]),
                "nameFromRR": sc["nameFromRR"]?.boolValue == true ? .bool(true) : nil,
                "tgid": Format.nonEmpty(sc["tgid"]),
                "unitID": Format.nonEmpty(sc["unitID"]),
                "frequency": Format.nonEmpty(sc["frequency"]),
                "onChannel": sc["onChannel"],
                "hold": sc["hold"],
                "signal": sc["signal"],
                "rssi": Format.nonEmpty(sc["rssi"]),
                "volume": sc["volume"],
                "squelch": sc["squelch"],
            ])
            if let on = idSearch(displayText: display) { scanner.set("idSearch", .bool(on)) }
            if flags?["mute"]?.boolValue == true { scanner.set("muted", true) }
            if flags?["att"]?.boolValue == true { scanner.set("attenuator", true) }
            if flags?["rec"]?.boolValue == true { scanner.set("scannerRecording", true) }
            if let p25 = Format.nonEmpty(flags?["p25"]) { scanner.set("p25Status", p25) }
            if sc["usbModePrompt"]?.boolValue == true { scanner.set("usbModePrompt", true) }
            if sc["inMenu"]?.boolValue == true, let menu = sc["menu"] {
                let items = (menu["items"]?.arrayValue ?? []).prefix(40).map { item -> JSONValue in
                    var name = item["name"]?.stringValue ?? ""
                    if let v = item["value"]?.stringValue, !v.isEmpty { name += " = \(v)" }
                    if item["selected"]?.boolValue == true { name = "> " + name }
                    return .string(name)
                }
                scanner.set("menu", .obj(["title": menu["title"], "value": Format.nonEmpty(menu["value"]),
                                          "items": items.isEmpty ? nil : .array(Array(items))]))
            }
            if includeDisplayText { scanner.set("displayText", .array(display.map(JSONValue.string))) }
            out.set("scanner", scanner)
        } else {
            out.set("scanner", nil)
            out.set("note", .string(state == "connected"
                    ? "Connected, but the scanner hasn't sent its status yet."
                    : "No live status: the scanner isn't connected to ScannerDeck in Serial Port mode."))
        }
        if let r = s["ranges"] {
            out.set("ranges", .obj(["volume": r["volume"].map { .string("\($0["min"]?.intValue ?? 0)-\($0["max"]?.intValue ?? 0)") },
                                    "squelch": r["squelch"].map { .string("\($0["min"]?.intValue ?? 0)-\($0["max"]?.intValue ?? 0)") }]))
        }
        if let lost = Format.nonEmpty(s["idSearchLost"]) {
            out.set("idSearchLost", lost)
            out.set("idSearchLostNote", "This trunked system went back from ID Search to ID Scan on its own.")
        }
        if let err = Format.nonEmpty(s["lastError"]) { out.set("lastError", err) }
        return out
    }
}
