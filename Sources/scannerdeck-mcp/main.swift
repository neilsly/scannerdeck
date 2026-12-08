import Foundation
import ScannerDeckMCP

// scannerdeck-mcp: an MCP server on stdio (newline-delimited JSON-RPC 2.0) that lets AI tools use the
// SDS100 through the running ScannerDeck app's web API. stdout carries only protocol messages;
// diagnostics go to stderr. See docs/MCP.md.

let env = ProcessInfo.processInfo.environment
let args = CommandLine.arguments.dropFirst()

if args.contains("--help") || args.contains("-h") {
    FileHandle.standardError.write(Data("""
    scannerdeck-mcp \(MCPServer.version): MCP server (stdio) for the ScannerDeck app. See docs/MCP.md.
    Environment:
      SCANNERDECK_URL               app address (default http://127.0.0.1:<web.port from the app's settings>)
      SCANNERDECK_TOKEN             access code (default: the app's own, defaults local.scannerdeck web.accessCode)
      SCANNERDECK_CLIPS_DIR         clips folder (default ~/Library/Application Support/ScannerDeck/clips)
      SCANNERDECK_MCP_ALLOW_CONTROL 1 to offer tools that change the scanner (keys, volume, squelch, ID Search)

    """.utf8))
    exit(0)
}
if args.contains("--version") {
    FileHandle.standardError.write(Data("scannerdeck-mcp \(MCPServer.version)\n".utf8))
    exit(0)
}

let allowControl = ["1", "true", "yes"].contains((env["SCANNERDECK_MCP_ALLOW_CONTROL"] ?? "").lowercased())
let server = MCPServer(context: ToolContext(api: ScannerAPI(transport: URLSessionTransport()),
                                            clips: ClipLocator(root: ClipLocator.defaultRoot()),
                                            allowControl: allowControl))

/// Serializes writes so concurrent replies never interleave.
actor Output {
    func write(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

let output = Output()
FileHandle.standardError.write(Data("scannerdeck-mcp \(MCPServer.version) ready (control tools \(allowControl ? "ENABLED" : "off"))\n".utf8))

// Requests are handled concurrently (a slow call doesn't block ping); the process exits at
// end of input once every reply is written.
await withTaskGroup(of: Void.self) { group in
    do {
        for try await line in FileHandle.standardInput.bytes.lines {
            group.addTask {
                if let reply = await server.handle(line: line) { await output.write(reply) }
            }
        }
    } catch {
        FileHandle.standardError.write(Data("scannerdeck-mcp: stdin error: \(error)\n".utf8))
    }
    await group.waitForAll()
}
