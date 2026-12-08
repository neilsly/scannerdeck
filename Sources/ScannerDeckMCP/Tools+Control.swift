import Foundation

/// Tools that change the scanner. Only offered with SCANNERDECK_MCP_ALLOW_CONTROL=1.
extension ScannerTools {
    /// As `WebAPI.keyNames`.
    static let keyNames = ["system", "department", "channel", "menu", "function", "avoid", "replay", "enter", "decimal",
                           "knobLeft", "knobRight", "knobPush"] + (0 ... 9).map(String.init)

    static let controlWarning = "CONTROL TOOL: changes the real scanner (enabled because SCANNERDECK_MCP_ALLOW_CONTROL=1). "
        + "Only use it when the user asked for this change."

    static let pressKey = ToolDefinition(
        name: "press_key",
        title: "Press scanner key",
        description: controlWarning + """
         Presses one key on the SDS100 as if on its keypad: system, department, channel, menu, function, \
        avoid, replay, enter, decimal, the digits 0-9, or the scroll knob (knobLeft/knobRight turn it one \
        click, knobPush pushes it). long=true holds the key (e.g. long avoid). Careful: "avoid" locks out \
        the current channel/talkgroup and "function" changes the meaning of the next key. Check the \
        result with get_scanner_status.
        """,
        properties: [
            "key": Schema.oneOf("The key to press.", keyNames),
            "long": Schema.bool("Hold the key (long press).", default: false),
        ],
        required: ["key"], isControl: true, idempotent: false
    ) { args, ctx in
        let key = try args.requiredString("key")
        guard let name = keyNames.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) else {
            throw ToolError("Unknown key \"\(key)\". Keys: \(keyNames.joined(separator: ", ")).")
        }
        let long = try args.bool("long", default: false)
        try await ctx.api.post("/api/scanner/key", .obj(["key": .string(name), "long": long ? .bool(true) : nil]))
        return ["pressed": .string(name), "long": .bool(long), "next": "Call get_scanner_status to see the result."]
    }

    static func levelTool(squelch: Bool) -> ToolDefinition {
        let what = squelch ? "squelch" : "volume"
        return ToolDefinition(
            name: squelch ? "set_squelch" : "set_volume",
            title: squelch ? "Set squelch" : "Set volume",
            description: controlWarning + " Sets the scanner's \(what) level (usually 0-15; get_scanner_status shows "
                + "the range and current value). Values outside the range are clamped.",
            properties: ["value": Schema.int("New \(what) level.", min: 0, max: 99)],
            required: ["value"], isControl: true
        ) { args, ctx in
            guard let value = try args.int("value") else { throw ToolError("value is required.") }
            guard value >= 0 else { throw ToolError("value can't be negative.") }
            try await ctx.api.post(squelch ? "/api/scanner/squelch" : "/api/scanner/volume", ["value": .int(value)])
            return ["set": .string(what), "requested": .int(value), "next": "Call get_scanner_status to confirm the new level."]
        }
    }

    static let setVolume = levelTool(squelch: false)
    static let setSquelch = levelTool(squelch: true)

    static let setIDSearch = ToolDefinition(
        name: "set_id_search",
        title: "ID Search on/off",
        description: controlWarning + """
         Switches ID Search on (stop on every talkgroup heard, including ones not in favorites) or off \
        (ID Scan: only programmed talkgroups) for the trunked system the scanner is on. Fails if the \
        scanner isn't scanning a trunked system. Returns the new status.
        """,
        properties: ["enabled": Schema.bool("true = ID Search, false = ID Scan.")],
        required: ["enabled"], isControl: true
    ) { args, ctx in
        guard let enabled = try args.bool("enabled") else { throw ToolError("enabled is required.") }
        let status = try await ctx.api.post("/api/scanner/id-search", ["enabled": .bool(enabled)])
        var out: JSONValue = ["idSearchRequested": .bool(enabled)]
        if let status { out.set("status", statusSummary(status, includeDisplayText: false, now: ctx.now())) }
        return out
    }
}
