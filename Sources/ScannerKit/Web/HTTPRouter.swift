import Foundation

/// Maps method + path to a handler. Patterns are `/`-separated; `:name` segments capture.
/// Trailing slashes are ignored. `HEAD` falls back to `GET` routes.
public struct HTTPRouter<Handler> {
    public enum Match {
        case found(Handler, params: [String: String])
        case notFound
        case methodNotAllowed(allow: [String])
    }

    private struct Route {
        var method: String
        var segments: [String]
        var handler: Handler
    }

    private var routes: [Route] = []

    public init() {}

    public mutating func add(_ method: String, _ pattern: String, _ handler: Handler) {
        routes.append(Route(method: method.uppercased(), segments: Self.segments(pattern), handler: handler))
    }

    private static func segments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func capture(_ pattern: [String], _ path: [String]) -> [String: String]? {
        guard pattern.count == path.count else { return nil }
        var params: [String: String] = [:]
        for (p, s) in zip(pattern, path) {
            if p.hasPrefix(":") {
                guard !s.isEmpty else { return nil }
                params[String(p.dropFirst())] = s
            } else if p != s {
                return nil
            }
        }
        return params
    }

    public func match(method: String, path: String) -> Match {
        let method = method.uppercased()
        let parts = Self.segments(path)
        var allowed = Set<String>()
        var fallback: (Handler, [String: String])?
        for route in routes {
            guard let params = Self.capture(route.segments, parts) else { continue }
            if route.method == method { return .found(route.handler, params: params) }
            if method == "HEAD", route.method == "GET", fallback == nil { fallback = (route.handler, params) }
            allowed.insert(route.method)
            if route.method == "GET" { allowed.insert("HEAD") }
        }
        if let fallback { return .found(fallback.0, params: fallback.1) }
        return allowed.isEmpty ? .notFound : .methodNotAllowed(allow: allowed.sorted())
    }
}
