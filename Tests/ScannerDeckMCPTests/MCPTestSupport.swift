import Foundation
@testable import ScannerDeckMCP
import XCTest

/// Records requests and answers them from a closure, in place of the app's HTTP API.
final class MockTransport: APITransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [APIRequest] = []
    private let handler: @Sendable (APIRequest) throws -> APIResponse
    let baseURL = URL(string: "http://127.0.0.1:8888")!
    let webEnabled: Bool?

    init(webEnabled: Bool? = true, _ handler: @escaping @Sendable (APIRequest) throws -> APIResponse) {
        self.webEnabled = webEnabled
        self.handler = handler
    }

    /// Answers by path; anything else is a 404 like the app's router.
    convenience init(routes: [String: JSONValue]) {
        self.init { req in
            if let json = routes[req.path] { return APIResponse(status: 200, json: json) }
            return APIResponse(status: 404, json: ["error": ["code": "not_found", "message": "No such API route."]])
        }
    }

    var requests: [APIRequest] { lock.withLock { _requests } }

    func send(_ request: APIRequest) async throws -> APIResponse {
        lock.withLock { _requests.append(request) }
        return try handler(request)
    }
}

/// 2026-12-08T05:00:00Z
let fixedNow = Date(timeIntervalSince1970: 1_796_706_000)

func makeServer(_ transport: MockTransport, allowControl: Bool = false,
                clipsRoot: URL = URL(fileURLWithPath: "/nonexistent-clips")) -> MCPServer
{
    MCPServer(context: ToolContext(api: ScannerAPI(transport: transport), clips: ClipLocator(root: clipsRoot),
                                   allowControl: allowControl, now: { fixedNow }))
}

extension MCPServer {
    /// Sends one request line and parses the reply.
    func request(_ method: String, _ params: JSONValue? = nil, id: JSONValue = 1) async throws -> JSONValue {
        var msg: JSONValue = ["jsonrpc": "2.0", "id": id, "method": .string(method)]
        if let params { msg.set("params", params) }
        let line = await handle(line: msg.serialized)
        return try JSONValue.parse(XCTUnwrap(line))
    }

    /// Calls a tool; returns (text, isError).
    func callTool(_ name: String, _ arguments: JSONValue = .object([])) async throws -> (text: String, isError: Bool) {
        let reply = try await request("tools/call", ["name": .string(name), "arguments": arguments])
        let result = try XCTUnwrap(reply["result"], "no result in \(reply.serialized)")
        let text = try XCTUnwrap(result["content"]?[0]?["text"]?.stringValue)
        return (text, result["isError"]?.boolValue ?? false)
    }

    /// Calls a tool that must succeed and parses its JSON output.
    func callJSON(_ name: String, _ arguments: JSONValue = .object([]),
                  file: StaticString = #filePath, line: UInt = #line) async throws -> JSONValue
    {
        let (text, isError) = try await callTool(name, arguments)
        XCTAssertFalse(isError, "tool error: \(text)", file: file, line: line)
        return try JSONValue.parse(text)
    }
}
