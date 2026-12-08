import Foundation
@testable import ScannerDeckMCP
import XCTest

final class FormatTests: XCTestCase {
    let detroit = TimeZone(identifier: "America/Detroit")!

    func testRelativeTimes() {
        XCTAssertEqual(Format.parseTime("15m", now: fixedNow), fixedNow.addingTimeInterval(-900))
        XCTAssertEqual(Format.parseTime("2h ago", now: fixedNow), fixedNow.addingTimeInterval(-7200))
        XCTAssertEqual(Format.parseTime("1.5d", now: fixedNow), fixedNow.addingTimeInterval(-1.5 * 86400))
        XCTAssertEqual(Format.parseTime("1w", now: fixedNow), fixedNow.addingTimeInterval(-7 * 86400))
        XCTAssertEqual(Format.parseTime("90s", now: fixedNow), fixedNow.addingTimeInterval(-90))
        XCTAssertEqual(Format.parseTime("now", now: fixedNow), fixedNow)
    }

    func testAbsoluteTimes() {
        XCTAssertEqual(Format.parseTime("2026-12-08T05:00:00Z", now: fixedNow), fixedNow)
        XCTAssertEqual(Format.parseTime("2026-12-08T00:00:00-05:00", now: fixedNow), fixedNow)
        XCTAssertEqual(Format.parseTime("2026-12-08T05:00:00.250Z", now: fixedNow), fixedNow.addingTimeInterval(0.25))
        // No offset: local time.
        XCTAssertEqual(Format.parseTime("2026-12-08T00:00", now: fixedNow, timeZone: detroit), fixedNow)
        XCTAssertEqual(Format.parseTime("2026-12-08 00:00:00", now: fixedNow, timeZone: detroit), fixedNow)
        XCTAssertEqual(Format.parseTime("2026-12-08", now: fixedNow, timeZone: detroit), fixedNow)
        XCTAssertNil(Format.parseTime("last tuesday", now: fixedNow))
        XCTAssertNil(Format.parseTime("5x", now: fixedNow))
    }

    func testFormatTimeIsLocalWithOffset() {
        XCTAssertEqual(Format.time(fixedNow, timeZone: detroit), "2026-12-08T00:00:00-05:00")
        XCTAssertEqual(Format.clock(fixedNow, timeZone: detroit), "00:00:00")
    }

    func testNormalizeTGID() {
        XCTAssertEqual(Format.normalizeTGID("TGID:13494"), "13494")
        XCTAssertEqual(Format.normalizeTGID(" tgid 13494 "), "13494")
        XCTAssertEqual(Format.normalizeTGID("13494"), "13494")
    }

    func testClipIDFromURL() {
        XCTAssertEqual(ScannerTools.clipID(fromURL: "/clips/c063b9e8a33edb2f.wav"), "c063b9e8a33edb2f")
        XCTAssertEqual(ScannerTools.clipID(fromURL: "C063B9E8A33EDB2F"), "c063b9e8a33edb2f")
        XCTAssertEqual(ScannerTools.clipID(fromURL: "http://h:1/clips/c063b9e8a33edb2f.wav?x=1"), "c063b9e8a33edb2f")
        XCTAssertNil(ScannerTools.clipID(fromURL: "/clips/../secret.wav"))
        XCTAssertNil(ScannerTools.clipID(fromURL: "c063b9e8a33edb2"))
    }

    func testNameMatch() throws {
        let names = ["Kent County Simulcast", "Ottawa County", ""]
        XCTAssertEqual(try NameMatch.pick("ottawa", from: names, what: "site"), "Ottawa County")
        XCTAssertEqual(try NameMatch.pick("OTTAWA COUNTY", from: names, what: "site"), "Ottawa County")
        XCTAssertThrowsError(try NameMatch.pick("county", from: names, what: "site")) { e in
            XCTAssertTrue((e as? ToolError)?.message.contains("several") == true)
        }
        XCTAssertThrowsError(try NameMatch.pick("allegan", from: names, what: "site"))
    }

    func testArgumentsAreLenient() throws {
        let a = try ToolArguments(["n": "12", "b": "true", "s": 5, "e": "  ", "d": "1.5"])
        XCTAssertEqual(try a.int("n"), 12)
        XCTAssertEqual(try a.bool("b"), true)
        XCTAssertEqual(try a.string("s"), "5")
        XCTAssertNil(try a.string("e"))
        XCTAssertEqual(try a.rawString("e"), "")
        XCTAssertEqual(try a.double("d"), 1.5)
        XCTAssertEqual(try a.int("missing", default: 20, in: 1 ... 200), 20)
        XCTAssertEqual(try ToolArguments(["n": 9999]).int("n", default: 20, in: 1 ... 200), 200)
        XCTAssertThrowsError(try ToolArguments(["n": "many"]).int("n"))
        XCTAssertThrowsError(try ToolArguments(["b": "maybe"]).bool("b"))
    }
}

final class TransportConfigTests: XCTestCase {
    func testQueryEncoding() throws {
        let url = try XCTUnwrap(URLSessionTransport.url(base: URL(string: "http://127.0.0.1:8888")!, path: "/api/clips",
                                                         query: [("system", "Michigan's A+B & C (MPSCS)"), ("site", "")]))
        XCTAssertEqual(url.absoluteString, "http://127.0.0.1:8888/api/clips?system=Michigan's%20A%2BB%20%26%20C%20(MPSCS)&site=")
        let prefixed = URLSessionTransport.url(base: URL(string: "http://host:1/prefix/")!, path: "/api/status", query: [])
        XCTAssertEqual(prefixed?.absoluteString, "http://host:1/prefix/api/status")
    }

    func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "scannerdeck-mcp-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        try body(d)
    }

    func testConfigFromAppDefaults() {
        withDefaults { d in
            d.set(9999, forKey: "web.port")
            d.set("abcd-efgh", forKey: "web.accessCode")
            d.set(false, forKey: "web.enabled")
            let c = ServerConfig.resolve(environment: [:], defaults: d)
            XCTAssertEqual(c.baseURL.absoluteString, "http://127.0.0.1:9999")
            XCTAssertEqual(c.token, "abcd-efgh")
            XCTAssertEqual(c.webEnabled, false)
        }
    }

    func testConfigEnvironmentWins() {
        withDefaults { d in
            d.set("abcd-efgh", forKey: "web.accessCode")
            let c = ServerConfig.resolve(environment: ["SCANNERDECK_URL": "http://10.0.0.2:8642/", "SCANNERDECK_TOKEN": "testcode"],
                                         defaults: d)
            XCTAssertEqual(c.baseURL.absoluteString, "http://10.0.0.2:8642")
            XCTAssertEqual(c.token, "testcode")
            XCTAssertNil(c.webEnabled)
        }
    }

    func testConfigDefaultsWhenAppNeverRan() {
        withDefaults { d in
            let c = ServerConfig.resolve(environment: ["SCANNERDECK_TOKEN": " "], defaults: d)
            XCTAssertEqual(c.baseURL.absoluteString, "http://127.0.0.1:8888")
            XCTAssertNil(c.token)
        }
    }

    /// Nothing listens on port 9 (discard) on a Mac: the real transport reports "unreachable".
    func testRealTransportUnreachable() async {
        let t = URLSessionTransport(timeout: 5) { ServerConfig(baseURL: URL(string: "http://127.0.0.1:9")!, token: nil) }
        do {
            _ = try await t.send(APIRequest(path: "/api/status"))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? TransportError, .unreachable("http://127.0.0.1:9"))
        }
    }
}
