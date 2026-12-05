import Foundation

/// A parsed HTTP/1.x request. Header names are lowercased; `path` is percent-decoded and has
/// no query string.
public struct HTTPRequest: Sendable {
    /// Uppercased method, e.g. `GET`.
    public var method: String
    /// Percent-decoded path without the query, e.g. `/api/status`.
    public var path: String
    /// The request target exactly as sent (path plus query, still encoded).
    public var rawTarget: String
    /// Query parameters: first value wins, `+` means space, percent-decoded.
    public var query: [String: String]
    /// Headers by lowercased name. Repeated headers are joined with `, ` (`; ` for Cookie).
    public var headers: [String: String]
    public var body: Data
    /// Peer IP address, when known.
    public var remoteAddress: String?
    /// `HTTP/1.1` or `HTTP/1.0`.
    public var version: String

    public init(method: String, path: String, rawTarget: String? = nil, query: [String: String] = [:],
                headers: [String: String] = [:], body: Data = Data(), remoteAddress: String? = nil,
                version: String = "HTTP/1.1")
    {
        self.method = method.uppercased()
        self.path = path
        self.rawTarget = rawTarget ?? path
        self.query = query
        var lowered: [String: String] = [:]
        for (k, v) in headers { lowered[k.lowercased()] = v }
        self.headers = lowered
        self.body = body
        self.remoteAddress = remoteAddress
        self.version = version
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public func queryValue(_ name: String) -> String? { query[name] }

    /// Cookies from the `Cookie:` header. The first cookie of a given name wins.
    public var cookies: [String: String] {
        guard let raw = header("cookie") else { return [:] }
        var out: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespaces)
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let name = String(pair[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(pair[pair.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            if !name.isEmpty, out[name] == nil { out[name] = value }
        }
        return out
    }

    /// True when `Content-Type` is `application/json` (parameters such as charset allowed).
    public var hasJSONContentType: Bool {
        guard let ct = header("content-type") else { return false }
        let mime = ct.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return mime == "application/json"
    }

    public func decodeJSON<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try WebJSON.decoder.decode(T.self, from: body)
    }

    /// Parses `a=1&b=x+y&c=%20` (without the leading `?`). The first value of a key wins.
    public static func parseQuery<S: StringProtocol>(_ input: S) -> [String: String] {
        let raw = String(input)
        var out: [String: String] = [:]
        for part in raw.split(separator: "&", omittingEmptySubsequences: true) {
            let key: Substring, value: Substring
            if let eq = part.firstIndex(of: "=") {
                key = part[..<eq]; value = part[part.index(after: eq)...]
            } else {
                key = part[...]; value = ""
            }
            let k = decodeComponent(key), v = decodeComponent(value)
            if !k.isEmpty, out[k] == nil { out[k] = v }
        }
        return out
    }

    private static func decodeComponent<S: StringProtocol>(_ s: S) -> String {
        let spaced = s.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }
}
