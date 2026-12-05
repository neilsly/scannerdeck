@testable import ScannerKit
import XCTest

final class HTTPRouterTests: XCTestCase {
    var router: HTTPRouter<String> = {
        var r = HTTPRouter<String>()
        r.add("GET", "/api/status", "status")
        r.add("POST", "/api/scanner/key", "key")
        r.add("GET", "/api/favorites/lists/:list/systems/:system", "system")
        r.add("GET", "/api/hits", "hits")
        r.add("GET", "/api/hits.csv", "csv")
        r.add("GET", "/api/session", "session")
        r.add("POST", "/api/session", "login")
        return r
    }()

    func name(_ m: HTTPRouter<String>.Match) -> String? {
        if case let .found(h, _) = m { return h }
        return nil
    }

    func testExactMatch() {
        XCTAssertEqual(name(router.match(method: "GET", path: "/api/status")), "status")
        XCTAssertEqual(name(router.match(method: "get", path: "/api/hits.csv")), "csv")
        XCTAssertEqual(name(router.match(method: "GET", path: "/api/hits")), "hits")
        XCTAssertEqual(name(router.match(method: "POST", path: "/api/session")), "login")
    }

    func testParams() {
        guard case let .found(h, params) = router.match(method: "GET", path: "/api/favorites/lists/L1/systems/S 2") else { return XCTFail() }
        XCTAssertEqual(h, "system")
        XCTAssertEqual(params, ["list": "L1", "system": "S 2"])
    }

    func testTrailingSlash() {
        XCTAssertEqual(name(router.match(method: "GET", path: "/api/status/")), "status")
    }

    func testNotFoundVsMethodNotAllowed() {
        guard case .notFound = router.match(method: "GET", path: "/api/nope") else { return XCTFail() }
        guard case .notFound = router.match(method: "GET", path: "/api/favorites/lists/L1") else { return XCTFail() }
        guard case let .methodNotAllowed(allow) = router.match(method: "GET", path: "/api/scanner/key") else { return XCTFail() }
        XCTAssertEqual(allow, ["POST"])
        guard case let .methodNotAllowed(allow2) = router.match(method: "DELETE", path: "/api/status") else { return XCTFail() }
        XCTAssertEqual(allow2, ["GET", "HEAD"])
    }

    func testHeadFallsBackToGet() {
        XCTAssertEqual(name(router.match(method: "HEAD", path: "/api/status")), "status")
        guard case .methodNotAllowed = router.match(method: "HEAD", path: "/api/scanner/key") else { return XCTFail() }
    }
}
