import Foundation

/// Where the app's web API is and how to authenticate. Read for every request, so a new access
/// code or port in ScannerDeck's settings is picked up without restarting the MCP server.
public struct ServerConfig: Sendable, Equatable {
    public var baseURL: URL
    /// nil or empty: send no Authorization header (the app's "this Mac only" scope needs none).
    public var token: String?
    /// Web Access is switched off in the app's settings (from its defaults; nil when unknown).
    public var webEnabled: Bool?

    public init(baseURL: URL, token: String?, webEnabled: Bool? = nil) {
        self.baseURL = baseURL
        self.token = token
        self.webEnabled = webEnabled
    }

    public static let defaultsDomain = "local.scannerdeck"
    public static let defaultPort = 8888

    /// `SCANNERDECK_URL` / `SCANNERDECK_TOKEN` win; otherwise the app's own settings
    /// (`web.port`, `web.accessCode`, `web.enabled` in the `local.scannerdeck` defaults).
    public static func resolve(environment env: [String: String] = ProcessInfo.processInfo.environment,
                               defaults: UserDefaults? = UserDefaults(suiteName: defaultsDomain)) -> ServerConfig
    {
        let port = (defaults?.object(forKey: "web.port") as? Int).flatMap { $0 > 0 && $0 < 65536 ? $0 : nil } ?? defaultPort
        var base = URL(string: "http://127.0.0.1:\(port)")!
        if let raw = env["SCANNERDECK_URL"]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty,
           let url = URL(string: raw.hasSuffix("/") ? String(raw.dropLast()) : raw), url.scheme != nil
        {
            base = url
        }
        let envToken = env["SCANNERDECK_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = (envToken?.isEmpty == false ? envToken : nil) ?? defaults?.string(forKey: "web.accessCode")
        let enabled = defaults?.object(forKey: "web.enabled") as? Bool
        return ServerConfig(baseURL: base, token: token, webEnabled: env["SCANNERDECK_URL"] == nil ? enabled : nil)
    }
}

public struct APIRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var query: [(String, String)]
    public var body: JSONValue?

    public init(method: String = "GET", path: String, query: [(String, String)] = [], body: JSONValue? = nil) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
    }

    public static func == (a: APIRequest, b: APIRequest) -> Bool {
        a.method == b.method && a.path == b.path && a.body == b.body
            && a.query.map { "\($0.0)=\($0.1)" } == b.query.map { "\($0.0)=\($0.1)" }
    }

    public func queryValue(_ name: String) -> String? { query.first { $0.0 == name }?.1 }
}

public struct APIResponse: Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    public init(status: Int, json: JSONValue) {
        self.init(status: status, body: Data(json.serialized.utf8))
    }
}

public enum TransportError: Error, Equatable {
    /// Nothing answered at the address (app not running, or Web Access off).
    case unreachable(String)
    case timedOut(String)
    case other(String)
}

/// The HTTP layer, swapped for a mock in tests.
public protocol APITransport: Sendable {
    func send(_ request: APIRequest) async throws -> APIResponse
    /// Base URL used for links in tool output (clip URLs).
    var baseURL: URL { get }
    var webEnabled: Bool? { get }
}

/// Talks to the running app over HTTP with `URLSession`. No cookies, no caching.
public final class URLSessionTransport: APITransport, @unchecked Sendable {
    private let session: URLSession
    private let configProvider: @Sendable () -> ServerConfig

    public init(timeout: TimeInterval = 15, config: @escaping @Sendable () -> ServerConfig = { ServerConfig.resolve() }) {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout * 2
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c)
        configProvider = config
    }

    public var baseURL: URL { configProvider().baseURL }
    public var webEnabled: Bool? { configProvider().webEnabled }

    static func url(base: URL, path: String, query: [(String, String)]) -> URL? {
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = basePath + path
        if !query.isEmpty {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+?#")
            comps.percentEncodedQuery = query.map { k, v in
                (k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k) + "="
                    + (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)
            }.joined(separator: "&")
        }
        return comps.url
    }

    public func send(_ request: APIRequest) async throws -> APIResponse {
        let config = configProvider()
        guard let url = Self.url(base: config.baseURL, path: request.path, query: request.query) else {
            throw TransportError.other("Invalid ScannerDeck URL \(config.baseURL.absoluteString)")
        }
        var r = URLRequest(url: url)
        r.httpMethod = request.method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = config.token, !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if request.method != "GET" {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data((request.body ?? .object([])).serialized.utf8)
        }
        do {
            let (data, response) = try await session.data(for: r)
            return APIResponse(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch let e as URLError {
            let where_ = config.baseURL.absoluteString
            switch e.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed:
                throw TransportError.unreachable(where_)
            case .timedOut:
                throw TransportError.timedOut(where_)
            default:
                throw TransportError.other("\(e.localizedDescription) (\(where_))")
            }
        }
    }
}
