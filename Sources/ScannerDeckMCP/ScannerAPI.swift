import Foundation

/// A failure shown to the model as a tool error (`isError: true`), so it can explain or retry.
public struct ToolError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Thin JSON client for the app's web API (Sources/ScannerDeck/Web/WebAPI*.swift).
public struct ScannerAPI: Sendable {
    public let transport: APITransport

    public init(transport: APITransport) { self.transport = transport }

    public func get(_ path: String, _ query: [(String, String)] = []) async throws -> JSONValue {
        try await send(APIRequest(method: "GET", path: path, query: query)) ?? .null
    }

    /// nil for `204 No Content`.
    @discardableResult
    public func post(_ path: String, _ body: JSONValue) async throws -> JSONValue? {
        try await send(APIRequest(method: "POST", path: path, body: body))
    }

    func send(_ request: APIRequest) async throws -> JSONValue? {
        let response: APIResponse
        do {
            response = try await transport.send(request)
        } catch let e as TransportError {
            throw ToolError(Self.message(for: e, webEnabled: transport.webEnabled))
        } catch {
            throw ToolError("Couldn't reach ScannerDeck: \(error.localizedDescription)")
        }
        switch response.status {
        case 200 ..< 300:
            if response.status == 204 || response.body.isEmpty { return nil }
            guard let json = try? JSONValue.parse(response.body) else {
                throw ToolError("ScannerDeck sent a response that isn't JSON (\(request.path)).")
            }
            return json
        case 401:
            throw ToolError("ScannerDeck rejected the access code. The MCP server uses SCANNERDECK_TOKEN if set, "
                + "otherwise the app's own code (defaults local.scannerdeck web.accessCode). "
                + "Check it matches ScannerDeck ▸ Settings ▸ Web Access.")
        default:
            let envelope = try? JSONValue.parse(response.body)
            let message = envelope?["error"]?["message"]?.stringValue
            let code = envelope?["error"]?["code"]?.stringValue
            var text = "ScannerDeck answered HTTP \(response.status)"
            if let code { text += " (\(code))" }
            text += ": " + (message ?? String(decoding: response.body.prefix(300), as: UTF8.self))
            if response.status == 404, code == nil || code == "not_found", message == "No such API route." || message == nil {
                text += " This ScannerDeck version may be too old for this tool."
            }
            throw ToolError(text)
        }
    }

    static func message(for e: TransportError, webEnabled: Bool?) -> String {
        switch e {
        case let .unreachable(url):
            var text = "ScannerDeck isn't running or isn't reachable at \(url). Start the ScannerDeck app on this Mac"
            if webEnabled == false {
                text += " and turn on Web Access (it's switched off in ScannerDeck ▸ Settings ▸ Web Access)."
            } else {
                text += " and check that Web Access is on (ScannerDeck ▸ Settings ▸ Web Access)."
            }
            return text
        case let .timedOut(url):
            return "ScannerDeck at \(url) didn't answer in time. The app may be busy or hung; try again."
        case let .other(text):
            return "Couldn't reach ScannerDeck: \(text)"
        }
    }

    /// An absolute URL for an app path such as `/clips/<id>.wav`.
    public func absoluteURL(_ path: String) -> String {
        var base = transport.baseURL.absoluteString
        if base.hasSuffix("/") { base.removeLast() }
        return base + path
    }
}
