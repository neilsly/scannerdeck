import Foundation
@testable import ScannerDeckMCP
import XCTest

final class JSONValueTests: XCTestCase {
    func testParseKeepsTypes() throws {
        let v = try JSONValue.parse(#"{"b":true,"i":3,"d":1.5,"s":"x","n":null,"a":[1,"2"]}"#)
        XCTAssertEqual(v["b"], .bool(true))
        XCTAssertEqual(v["i"], .int(3))
        XCTAssertEqual(v["d"], .double(1.5))
        XCTAssertEqual(v["s"], .string("x"))
        XCTAssertEqual(v["n"], .null)
        XCTAssertEqual(v["a"], [1, "2"])
    }

    func testSerializeKeepsOrderAndEscapes() {
        let v: JSONValue = ["z": 1, "a": "q\"uote\\ / line\nend\u{01}", "f": 2.5, "w": 3.0]
        XCTAssertEqual(v.serialized, #"{"z":1,"a":"q\"uote\\ / line\nend\u0001","f":2.5,"w":3}"#)
    }

    func testRoundTrip() throws {
        let v: JSONValue = ["list": [true, false, nil, ["k": "ü 😀"]], "n": -7]
        XCTAssertEqual(try JSONValue.parse(v.serialized), v)
    }

    func testObjBuilderDropsNil() {
        let v = JSONValue.obj(["a": .int(1), "b": nil, "c": .string("x")])
        XCTAssertEqual(v.serialized, #"{"a":1,"c":"x"}"#)
    }
}

final class JSONRPCTests: XCTestCase {
    let server = makeServer(MockTransport(routes: [:]))

    func testInitializeEchoesSupportedVersion() async throws {
        let r = try await server.request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                                        "clientInfo": ["name": "test", "version": "1"]])
        XCTAssertEqual(r["jsonrpc"], "2.0")
        XCTAssertEqual(r["id"], 1)
        XCTAssertEqual(r["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(r["result"]?["serverInfo"]?["name"], "scannerdeck-mcp")
        XCTAssertNotNil(r["result"]?["capabilities"]?["tools"])
        XCTAssertNotNil(r["result"]?["instructions"]?.stringValue)
    }

    func testInitializeOffersNewestForUnknownVersion() async throws {
        let r = try await server.request("initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual(r["result"]?["protocolVersion"]?.stringValue, MCPServer.supportedProtocolVersions.first)
    }

    func testStringIDIsEchoed() async throws {
        let r = try await server.request("ping", id: "abc-1")
        XCTAssertEqual(r["id"], "abc-1")
        XCTAssertEqual(r["result"], .object([]))
    }

    func testNotificationsGetNoReply() async {
        let none = await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(none)
        let cancelled = await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#)
        XCTAssertNil(cancelled)
        let blank = await server.handle(line: "   ")
        XCTAssertNil(blank)
    }

    func testResponsesFromClientAreIgnored() async {
        let reply = await server.handle(line: #"{"jsonrpc":"2.0","id":9,"result":{}}"#)
        XCTAssertNil(reply)
    }

    func testParseError() async throws {
        let line = await server.handle(line: "{not json")
        let r = try JSONValue.parse(XCTUnwrap(line))
        XCTAssertEqual(r["error"]?["code"], .int(-32700))
        XCTAssertEqual(r["id"], .null)
    }

    func testInvalidRequest() async throws {
        let line = await server.handle(line: #"{"jsonrpc":"2.0","id":4}"#)
        let r = try JSONValue.parse(XCTUnwrap(line))
        XCTAssertEqual(r["error"]?["code"], .int(-32600))
        XCTAssertEqual(r["id"], 4)
        let bad = await server.handle(line: "42")
        XCTAssertEqual(try JSONValue.parse(XCTUnwrap(bad))["error"]?["code"], .int(-32600))
    }

    func testUnknownMethod() async throws {
        let r = try await server.request("sampling/createMessage")
        XCTAssertEqual(r["error"]?["code"], .int(-32601))
    }

    func testEmptyResourceAndPromptLists() async throws {
        let resources = try await server.request("resources/list")
        XCTAssertEqual(resources["result"]?["resources"], [])
        let prompts = try await server.request("prompts/list")
        XCTAssertEqual(prompts["result"]?["prompts"], [])
    }

    func testBatch() async throws {
        let line = await server.handle(line: #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":2,"method":"ping"}]"#)
        let r = try JSONValue.parse(XCTUnwrap(line))
        XCTAssertEqual(r.arrayValue?.count, 2)
        XCTAssertEqual(r[1]?["id"], 2)
    }

    func testToolsListIsReadOnlyByDefault() async throws {
        let tools = try await server.request("tools/list")["result"]?["tools"]?.arrayValue ?? []
        let names = tools.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(names, ["get_scanner_status", "search_hits", "get_activity_overview", "get_talkgroup_activity",
                               "list_clips", "get_clip", "list_favorites", "get_favorites_system", "get_audio_status",
                               "tail_console"])
        for t in tools {
            XCTAssertEqual(t["inputSchema"]?["type"], "object")
            XCTAssertEqual(t["annotations"]?["readOnlyHint"], true)
            XCTAssertGreaterThan(t["description"]?.stringValue?.count ?? 0, 80)
            // Every required argument is a declared property.
            let props = t["inputSchema"]?["properties"]?.objectValue?.map(\.0) ?? []
            for r in t["inputSchema"]?["required"]?.arrayValue ?? [] { XCTAssertTrue(props.contains(r.stringValue ?? "")) }
        }
    }

    func testControlToolsListedOnlyWhenAllowed() async throws {
        let s = makeServer(MockTransport(routes: [:]), allowControl: true)
        let tools = try await s.request("tools/list")["result"]?["tools"]?.arrayValue ?? []
        let control = tools.filter { $0["annotations"]?["readOnlyHint"] == false }
        XCTAssertEqual(control.compactMap { $0["name"]?.stringValue }, ["press_key", "set_volume", "set_squelch", "set_id_search"])
        for t in control { XCTAssertTrue(t["description"]?.stringValue?.hasPrefix("CONTROL TOOL") == true) }
    }

    func testUnknownToolIsProtocolError() async throws {
        let r = try await server.request("tools/call", ["name": "launch_missiles", "arguments": [:]])
        XCTAssertEqual(r["error"]?["code"], .int(-32602))
    }

    func testUnknownArgumentIsToolError() async throws {
        let (text, isError) = try await server.callTool("search_hits", ["tgid": "3359"])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("Unknown argument tgid"), text)
        XCTAssertTrue(text.contains("talkgroup"), text)
    }

    func testNonObjectArgumentsIsToolError() async throws {
        let (text, isError) = try await server.callTool("get_scanner_status", [1, 2])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("JSON object"))
    }
}
