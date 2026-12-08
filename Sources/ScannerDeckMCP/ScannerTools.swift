import Foundation

/// JSON Schema snippets for tool inputs.
enum Schema {
    static func string(_ description: String) -> JSONValue { ["type": "string", "description": .string(description)] }

    static func int(_ description: String, min: Int? = nil, max: Int? = nil, default value: Int? = nil) -> JSONValue {
        .obj(["type": "integer", "description": .string(description), "minimum": min.map(JSONValue.int),
              "maximum": max.map(JSONValue.int), "default": value.map(JSONValue.int)])
    }

    static func number(_ description: String, min: Double? = nil) -> JSONValue {
        .obj(["type": "number", "description": .string(description), "minimum": min.map(JSONValue.double)])
    }

    static func bool(_ description: String, default value: Bool? = nil) -> JSONValue {
        .obj(["type": "boolean", "description": .string(description), "default": value.map(JSONValue.bool)])
    }

    static func oneOf(_ description: String, _ values: [String], default value: String? = nil) -> JSONValue {
        .obj(["type": "string", "description": .string(description), "enum": .array(values.map(JSONValue.string)),
              "default": value.map(JSONValue.string)])
    }
}

/// The MCP tools. Read-only ones first; control tools (`isControl`) need SCANNERDECK_MCP_ALLOW_CONTROL=1.
public enum ScannerTools {
    public static var all: [ToolDefinition] { readOnly + control }

    public static var readOnly: [ToolDefinition] {
        [scannerStatus, searchHits, activityOverview, talkgroupActivity, listClips, getClip,
         listFavorites, favoritesSystem, audioStatus, tailConsole]
    }

    public static var control: [ToolDefinition] { [pressKey, setVolume, setSquelch, setIDSearch] }

    // Shared descriptions.
    static let systemArg = Schema.string("Trunked or conventional system name as the scanner shows it. Case-insensitive; "
        + "a unique part of the name is enough (e.g. \"MPSCS\").")
    static let siteArg = Schema.string("Site name (case-insensitive, unique part is enough). Optional when the system has only "
        + "one logged site. Conventional systems use the empty site \"\".")
    static let tgidArg = Schema.string("Talkgroup ID number, e.g. \"3359\" (\"TGID:3359\" also works).")
}
