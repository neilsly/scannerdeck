import Foundation
import Security

/// Who may reach the web server.
public enum WebScope: String, Codable, Sendable, CaseIterable {
    /// Bound to 127.0.0.1; no access code.
    case localhost
    /// Every interface; an access code is required.
    case lan
}

/// Access rules for the web interface (Host check, Origin check, access code).
public struct AccessPolicy: Sendable {
    public enum AuthDecision: Equatable, Sendable {
        case allowed
        case unauthorized
        case forbidden(String)
        case rateLimited
    }

    public var scope: WebScope
    public var code: String
    public var port: UInt16

    public init(scope: WebScope, code: String, port: UInt16) {
        self.scope = scope
        self.code = code
        self.port = port
    }

    public static let cookieName = "scannerdeck_code"

    public var authRequired: Bool { scope == .lan }

    /// Host check (localhost scope, against DNS rebinding) and Origin check (state-changing
    /// methods, against CSRF).
    public func checkHostAndOrigin(_ req: HTTPRequest) -> AuthDecision {
        let host = req.header("host")?.trimmingCharacters(in: .whitespaces) ?? ""
        if scope == .localhost {
            let allowed = ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"]
            guard allowed.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) else {
                return .forbidden("This address isn't allowed. Use http://127.0.0.1:\(port)/.")
            }
        }
        if req.method != "GET", req.method != "HEAD", let origin = req.header("origin") {
            guard !host.isEmpty, origin.caseInsensitiveCompare("http://" + host) == .orderedSame else {
                return .forbidden("Cross-site requests aren't allowed.")
            }
        }
        return .allowed
    }

    /// Every code the request carries: `Authorization: Bearer`, the cookie, and (unless
    /// `includeQuery` is false) `?code=`.
    public func presentedCodes(_ req: HTTPRequest, includeQuery: Bool = true) -> [String] {
        var out: [String] = []
        if let auth = req.header("authorization") {
            let parts = auth.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].caseInsensitiveCompare("bearer") == .orderedSame {
                out.append(String(parts[1]))
            }
        }
        if let cookie = req.cookies[Self.cookieName], !cookie.isEmpty { out.append(cookie) }
        if includeQuery, let q = req.queryValue("code"), !q.isEmpty { out.append(q) }
        return out
    }

    /// Checks the codes a request carries, honouring and feeding `limiter`: `.allowed` if any
    /// is right, `.unauthorized` if none is (each distinct wrong one counts as a failure) or
    /// none was sent, `.rateLimited` while the client's IP is blocked.
    public func checkCodes(_ req: HTTPRequest, includeQuery: Bool = true, limiter: FailedAttemptLimiter?) -> AuthDecision {
        let ip = req.remoteAddress ?? "?"
        if limiter?.isBlocked(ip) == true { return .rateLimited }
        let codes = presentedCodes(req, includeQuery: includeQuery)
        guard !codes.isEmpty else { return .unauthorized }
        if codes.contains(where: { isValid(code: $0) }) { return .allowed }
        for c in codes { limiter?.recordFailure(ip, attempt: Self.normalize(c)) }
        return .unauthorized
    }

    /// Case-insensitive, whitespace-trimmed, constant-time comparison with the current code.
    public func isValid(code candidate: String) -> Bool {
        let expected = Self.normalize(code)
        guard !expected.isEmpty else { return false }
        return Self.constantTimeEquals(Self.normalize(candidate), expected)
    }

    /// Full check for a protected route. In LAN scope a wrong code counts toward `limiter`.
    public func authorize(_ req: HTTPRequest, limiter: FailedAttemptLimiter? = nil) -> AuthDecision {
        let hostCheck = checkHostAndOrigin(req)
        guard hostCheck == .allowed else { return hostCheck }
        guard scope == .lan else { return .allowed }
        return checkCodes(req, limiter: limiter)
    }

    public func setCookieHeader() -> String {
        "\(Self.cookieName)=\(Self.normalize(code)); Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax"
    }

    public static func clearCookieHeader() -> String {
        "\(cookieName)=; Path=/; Max-Age=0"
    }

    public static func normalize(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(truncatingIfNeeded: x.count ^ y.count)
        for i in 0 ..< max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            diff |= l ^ r
        }
        return diff == 0
    }
}

public enum AccessCode {
    /// No 0/1/i/l/o, so codes are easy to read and type.
    public static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
    public static let length = 16

    /// 16 characters from `alphabet` (about 79 bits), from `SecRandomCopyBytes`.
    public static func generate() -> String {
        var out: [Character] = []
        let limit = UInt8(256 - 256 % alphabet.count) // reject the biased tail
        while out.count < length {
            var bytes = [UInt8](repeating: 0, count: 32)
            if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
                var g = SystemRandomNumberGenerator()
                bytes = bytes.map { _ in UInt8.random(in: 0 ... 255, using: &g) }
            }
            for b in bytes where b < limit && out.count < length {
                out.append(alphabet[Int(b) % alphabet.count])
            }
        }
        return String(out)
    }
}

/// Counts wrong access codes per IP. Once an IP has made `maxFailures` distinct wrong
/// attempts within `window` seconds, it is blocked (every further code check gets 429) until
/// the oldest of them is `window` seconds old. With the defaults, more than 10 failed checks
/// in a minute → 429. Repeating the same wrong code (e.g. a stale cookie) counts once.
public final class FailedAttemptLimiter: @unchecked Sendable {
    public let maxFailures: Int
    public let window: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var failures: [String: [(time: Date, attempt: String)]] = [:]

    public init(maxFailures: Int = 10, window: TimeInterval = 60, now: @escaping @Sendable () -> Date = { Date() }) {
        self.maxFailures = maxFailures
        self.window = window
        self.now = now
    }

    private func prune(_ ip: String, at t: Date) -> [(time: Date, attempt: String)] {
        let kept = (failures[ip] ?? []).filter { t.timeIntervalSince($0.time) < window }
        failures[ip] = kept.isEmpty ? nil : kept
        return kept
    }

    public func isBlocked(_ ip: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return prune(ip, at: now()).count >= maxFailures
    }

    public func recordFailure(_ ip: String, attempt: String = UUID().uuidString) {
        lock.lock(); defer { lock.unlock() }
        let t = now()
        var list = prune(ip, at: t)
        guard !list.contains(where: { $0.attempt == attempt }) else { return }
        list.append((t, attempt))
        failures[ip] = list
        if failures.count > 1000 { // keep memory bounded
            for key in failures.keys where key != ip { _ = prune(key, at: t) }
        }
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        failures.removeAll()
    }
}
