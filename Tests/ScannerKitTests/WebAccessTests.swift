import Foundation
@testable import ScannerKit
import XCTest

final class WebAccessTests: XCTestCase {
    let code = "abcdefghjkmnpqrs"

    func req(_ method: String = "GET", path: String = "/api/status", host: String? = "127.0.0.1:8642",
             headers: [String: String] = [:], query: [String: String] = [:], ip: String = "10.0.0.5") -> HTTPRequest
    {
        var h = headers
        if let host { h["host"] = host }
        return HTTPRequest(method: method, path: path, query: query, headers: h, remoteAddress: ip)
    }

    var localhost: AccessPolicy { AccessPolicy(scope: .localhost, code: "", port: 8642) }
    var lan: AccessPolicy { AccessPolicy(scope: .lan, code: code, port: 8642) }

    func testLocalhostNeedsNoCode() {
        XCTAssertEqual(localhost.authorize(req()), .allowed)
        XCTAssertEqual(localhost.authorize(req(host: "localhost:8642")), .allowed)
        XCTAssertEqual(localhost.authorize(req(host: "[::1]:8642")), .allowed)
        XCTAssertEqual(localhost.authorize(req(host: "LOCALHOST:8642")), .allowed)
    }

    func testLocalhostRejectsOtherHosts() {
        for host in ["evil.example", "evil.example:8642", "127.0.0.1:9999", "127.0.0.1", ""] {
            guard case .forbidden = localhost.authorize(req(host: host)) else { return XCTFail(host) }
        }
        guard case .forbidden = localhost.authorize(req(host: nil)) else { return XCTFail() }
    }

    func testLANRequiresCode() {
        XCTAssertEqual(lan.authorize(req(host: "mac.local:8642")), .unauthorized)
        XCTAssertEqual(lan.authorize(req(host: "mac.local:8642", headers: ["cookie": "scannerdeck_code=\(code)"])), .allowed)
        XCTAssertEqual(lan.authorize(req(host: "mac.local:8642", headers: ["authorization": "bearer \(code)"])), .allowed)
        XCTAssertEqual(lan.authorize(req(host: "mac.local:8642", headers: ["authorization": "Bearer \(code.uppercased())"])), .allowed)
        XCTAssertEqual(lan.authorize(req(host: "192.168.1.2:8642", query: ["code": code])), .allowed)
        XCTAssertEqual(lan.authorize(req(host: "mac.local:8642", headers: ["cookie": "scannerdeck_code=wrong"])), .unauthorized)
        XCTAssertEqual(lan.authorize(req(host: "mac.local:8642", headers: ["authorization": "Basic \(code)"])), .unauthorized)
    }

    func testAnyValidCodeWins() {
        // A stale cookie must not shadow a valid Bearer token or ?code=.
        let stale = ["cookie": "scannerdeck_code=stale", "host": "mac.local:8642"]
        XCTAssertEqual(lan.authorize(req(host: nil, headers: stale.merging(["authorization": "Bearer \(code)"]) { a, _ in a })), .allowed)
        XCTAssertEqual(lan.authorize(req(host: nil, headers: stale, query: ["code": code])), .allowed)
    }

    func testCheckCodesWithoutQuery() {
        let limiter = FailedAttemptLimiter()
        // ?code= is ignored when includeQuery is false (GET /api/session), so it can't be used to guess.
        XCTAssertEqual(lan.checkCodes(req(query: ["code": code]), includeQuery: false, limiter: limiter), .unauthorized)
        XCTAssertEqual(lan.checkCodes(req(headers: ["cookie": "scannerdeck_code=\(code)"]), includeQuery: false, limiter: limiter), .allowed)
        for i in 0 ..< 10 {
            XCTAssertEqual(lan.checkCodes(req(headers: ["authorization": "Bearer g\(i)"]), includeQuery: false, limiter: limiter), .unauthorized)
        }
        XCTAssertEqual(lan.checkCodes(req(headers: ["cookie": "scannerdeck_code=\(code)"]), includeQuery: false, limiter: limiter),
                       .rateLimited)
    }

    func testEmptyCodeNeverMatches() {
        let p = AccessPolicy(scope: .lan, code: "", port: 8642)
        XCTAssertFalse(p.isValid(code: ""))
        XCTAssertEqual(p.authorize(req(headers: ["cookie": "scannerdeck_code="])), .unauthorized)
    }

    func testCodeComparisonTrimsAndIgnoresCase() {
        XCTAssertTrue(lan.isValid(code: "  ABCDEFGHJKMNPQRS \n"))
        XCTAssertFalse(lan.isValid(code: "abcdefghjkmnpqr"))
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(AccessPolicy.constantTimeEquals("abc", "abc"))
        XCTAssertFalse(AccessPolicy.constantTimeEquals("abc", "abd"))
        XCTAssertFalse(AccessPolicy.constantTimeEquals("abc", "abcd"))
        XCTAssertFalse(AccessPolicy.constantTimeEquals("", "a"))
        XCTAssertTrue(AccessPolicy.constantTimeEquals("", ""))
    }

    func testOriginOnPOST() {
        let ok = req("POST", headers: ["origin": "http://127.0.0.1:8642"])
        XCTAssertEqual(localhost.authorize(ok), .allowed)
        XCTAssertEqual(localhost.authorize(req("POST")), .allowed) // no Origin (curl)
        guard case .forbidden = localhost.authorize(req("POST", headers: ["origin": "http://evil.example"])) else { return XCTFail() }
        guard case .forbidden = localhost.authorize(req("POST", headers: ["origin": "null"])) else { return XCTFail() }
        guard case .forbidden = lan.authorize(req("POST", host: "mac.local:8642",
                                                  headers: ["origin": "http://evil.example", "cookie": "scannerdeck_code=\(code)"]))
        else { return XCTFail() }
        // GET with a foreign Origin is harmless (no CORS headers are ever sent).
        XCTAssertEqual(localhost.authorize(req(headers: ["origin": "http://evil.example"])), .allowed)
    }

    func testCookieHeaders() {
        XCTAssertEqual(lan.setCookieHeader(), "scannerdeck_code=\(code); Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax")
        XCTAssertEqual(AccessPolicy.clearCookieHeader(), "scannerdeck_code=; Path=/; Max-Age=0")
    }

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    func testLimiterBlocksAfterTenFailuresThenResets() {
        let clock = Clock()
        let limiter = FailedAttemptLimiter(maxFailures: 10, window: 60, now: { clock.now })
        let p = lan
        for i in 0 ..< 10 {
            XCTAssertEqual(p.authorize(req(host: "mac.local:8642", headers: ["cookie": "scannerdeck_code=bad\(i)"]), limiter: limiter),
                           .unauthorized)
        }
        XCTAssertTrue(limiter.isBlocked("10.0.0.5"))
        XCTAssertEqual(p.authorize(req(host: "mac.local:8642", headers: ["cookie": "scannerdeck_code=\(code)"]), limiter: limiter),
                       .rateLimited)
        // Other IPs aren't affected.
        XCTAssertEqual(p.authorize(req(host: "mac.local:8642", headers: ["cookie": "scannerdeck_code=\(code)"], ip: "10.0.0.6"),
                                   limiter: limiter), .allowed)
        clock.now += 61
        XCTAssertFalse(limiter.isBlocked("10.0.0.5"))
        XCTAssertEqual(p.authorize(req(host: "mac.local:8642", headers: ["cookie": "scannerdeck_code=\(code)"]), limiter: limiter),
                       .allowed)
    }

    func testRepeatedSameWrongCodeCountsOnce() {
        let limiter = FailedAttemptLimiter()
        for _ in 0 ..< 20 { limiter.recordFailure("ip", attempt: "stale") }
        XCTAssertFalse(limiter.isBlocked("ip"))
        for i in 0 ..< 10 { limiter.recordFailure("ip", attempt: "x\(i)") }
        XCTAssertTrue(limiter.isBlocked("ip"))
    }

    func testMissingCodeDoesNotCount() {
        let limiter = FailedAttemptLimiter()
        for _ in 0 ..< 20 { _ = lan.authorize(req(host: "mac.local:8642"), limiter: limiter) }
        XCTAssertFalse(limiter.isBlocked("10.0.0.5"))
    }

    func testAccessCodeGeneration() {
        var seen = Set<String>()
        for _ in 0 ..< 200 {
            let c = AccessCode.generate()
            XCTAssertEqual(c.count, 16)
            XCTAssertTrue(c.allSatisfy { AccessCode.alphabet.contains($0) })
            seen.insert(c)
        }
        XCTAssertEqual(seen.count, 200)
    }
}
