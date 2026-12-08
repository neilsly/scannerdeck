import Foundation

/// Everything a tool handler needs.
public struct ToolContext: Sendable {
    public var api: ScannerAPI
    public var clips: ClipLocator
    public var now: @Sendable () -> Date
    public var allowControl: Bool

    public init(api: ScannerAPI, clips: ClipLocator, allowControl: Bool, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.clips = clips
        self.allowControl = allowControl
        self.now = now
    }
}

public struct ToolDefinition: Sendable {
    public typealias Handler = @Sendable (ToolArguments, ToolContext) async throws -> JSONValue

    public var name: String
    public var title: String
    public var description: String
    /// JSON Schema for `arguments` (`type: object`).
    public var inputSchema: JSONValue
    /// Changes the scanner or app: only listed and callable with `SCANNERDECK_MCP_ALLOW_CONTROL=1`.
    public var isControl: Bool
    public var idempotent: Bool
    public var handler: Handler

    public init(name: String, title: String, description: String, properties: JSONValue = .object([]),
                required: [String] = [], isControl: Bool = false, idempotent: Bool = true, handler: @escaping Handler)
    {
        self.name = name
        self.title = title
        self.description = description
        var schema: JSONValue = ["type": "object", "properties": properties]
        if !required.isEmpty { schema.set("required", .array(required.map { .string($0) })) }
        schema.set("additionalProperties", false)
        inputSchema = schema
        self.isControl = isControl
        self.idempotent = idempotent
        self.handler = handler
    }

    var argumentNames: [String] { inputSchema["properties"]?.objectValue?.map(\.0) ?? [] }

    var listing: JSONValue {
        .obj([
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .obj([
                "title": .string(title),
                "readOnlyHint": .bool(!isControl),
                "destructiveHint": .bool(false),
                "idempotentHint": .bool(idempotent),
                // Only talks to the ScannerDeck app on this Mac.
                "openWorldHint": .bool(false),
            ]),
        ])
    }
}

/// MCP over JSON-RPC 2.0 (https://modelcontextprotocol.io/specification): `initialize`, `ping`,
/// `tools/list`, `tools/call`. Transport-agnostic: `handle(line:)` takes one newline-delimited
/// message and returns the reply line, or nil for notifications.
public final class MCPServer: Sendable {
    /// Newest first; a client asking for another version gets the newest (it may then disconnect).
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static let serverName = "scannerdeck-mcp"
    public static let version = "1.0.0"

    public static let instructions = """
    Tools for a Uniden SDS100 radio scanner run by the ScannerDeck app on this Mac. Start with \
    get_scanner_status for what is on the scanner now, search_hits for recent calls, and \
    get_activity_overview then get_talkgroup_activity for long-term per-talkgroup statistics. \
    Talkgroups are identified by TGID numbers; names marked nameFromRR come from RadioReference \
    rather than the scanner's favorites. Times are local with a UTC offset. All tools are read-only \
    unless the server was started with SCANNERDECK_MCP_ALLOW_CONTROL=1.
    """

    public let context: ToolContext
    private let tools: [ToolDefinition]

    public init(context: ToolContext, tools: [ToolDefinition]? = nil) {
        self.context = context
        self.tools = tools ?? ScannerTools.all
    }

    /// The tools this server offers (control tools only when allowed).
    public var visibleTools: [ToolDefinition] { tools.filter { !$0.isControl || context.allowControl } }

    // MARK: JSON-RPC

    enum RPCError {
        static let parse = -32700
        static let invalidRequest = -32600
        static let methodNotFound = -32601
        static let invalidParams = -32602
        static let internalError = -32603
    }

    static func errorResponse(id: JSONValue, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(message)]]
    }

    /// One line in, at most one line out.
    public func handle(line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let message = try? JSONValue.parse(trimmed) else {
            return Self.errorResponse(id: .null, code: RPCError.parse, message: "Parse error").serialized
        }
        if case let .array(batch) = message {
            guard !batch.isEmpty else {
                return Self.errorResponse(id: .null, code: RPCError.invalidRequest, message: "Empty batch").serialized
            }
            var replies: [JSONValue] = []
            for m in batch { if let r = await handle(message: m) { replies.append(r) } }
            return replies.isEmpty ? nil : JSONValue.array(replies).serialized
        }
        return await handle(message: message)?.serialized
    }

    public func handle(message: JSONValue) async -> JSONValue? {
        guard case .object = message else {
            return Self.errorResponse(id: .null, code: RPCError.invalidRequest, message: "Invalid Request")
        }
        let id = message["id"]
        guard let method = message["method"]?.stringValue else {
            // A response to a request we never send, or garbage.
            if message["result"] != nil || message["error"] != nil { return nil }
            return Self.errorResponse(id: id ?? .null, code: RPCError.invalidRequest, message: "Invalid Request")
        }
        // Notifications (no id) never get a reply: notifications/initialized, notifications/cancelled, …
        guard let id else { return nil }
        switch id {
        case .string, .int, .double: break
        default: return Self.errorResponse(id: .null, code: RPCError.invalidRequest, message: "id must be a string or number")
        }
        let params = message["params"]
        func reply(_ result: JSONValue) -> JSONValue { ["jsonrpc": "2.0", "id": id, "result": result] }

        switch method {
        case "initialize":
            let requested = params?["protocolVersion"]?.stringValue
            let version = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
                ?? Self.supportedProtocolVersions[0]
            return reply([
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": .string(Self.serverName), "title": "ScannerDeck", "version": .string(Self.version)],
                "instructions": .string(Self.instructions),
            ])
        case "ping":
            return reply(.object([]))
        case "tools/list":
            return reply(["tools": .array(visibleTools.map(\.listing))])
        case "tools/call":
            guard let name = params?["name"]?.stringValue else {
                return Self.errorResponse(id: id, code: RPCError.invalidParams, message: "params.name is required")
            }
            guard let tool = tools.first(where: { $0.name == name }) else {
                return Self.errorResponse(id: id, code: RPCError.invalidParams, message: "Unknown tool: \(name)")
            }
            return reply(await call(tool, arguments: params?["arguments"]))
        case "resources/list":
            return reply(["resources": []])
        case "resources/templates/list":
            return reply(["resourceTemplates": []])
        case "prompts/list":
            return reply(["prompts": []])
        default:
            return Self.errorResponse(id: id, code: RPCError.methodNotFound, message: "Method not found: \(method)")
        }
    }

    /// A tool result. Failures are results with `isError: true` (not JSON-RPC errors), so the
    /// model sees the message.
    func call(_ tool: ToolDefinition, arguments: JSONValue?) async -> JSONValue {
        if tool.isControl, !context.allowControl {
            return Self.toolError("\(tool.name) is a control tool and control is disabled. The user must start the "
                + "ScannerDeck MCP server with SCANNERDECK_MCP_ALLOW_CONTROL=1 to allow changing the scanner.")
        }
        do {
            let args = try ToolArguments(arguments)
            try args.checkKnown(tool.argumentNames)
            let output = try await tool.handler(args, context)
            return ["content": [["type": "text", "text": .string(output.serialized)]], "isError": false]
        } catch let e as ToolError {
            return Self.toolError(e.message)
        } catch {
            return Self.toolError("Unexpected error: \(error)")
        }
    }

    static func toolError(_ message: String) -> JSONValue {
        ["content": [["type": "text", "text": .string(message)]], "isError": true]
    }
}
