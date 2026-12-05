import Foundation
@testable import ScannerKit
import XCTest

final class HTTPRequestParserTests: XCTestCase {
    private func parse(_ chunks: [String], file: StaticString = #filePath, line: UInt = #line) -> HTTPRequestParser.ParseResult {
        var p = HTTPRequestParser()
        var result = HTTPRequestParser.ParseResult.needMore
        for (i, c) in chunks.enumerated() {
            result = p.feed(Data(c.utf8))
            if i < chunks.count - 1, case .needMore = result {} else if i < chunks.count - 1 {
                XCTFail("finished early at chunk \(i)", file: file, line: line)
            }
        }
        return result
    }

    private func request(_ chunks: [String], file: StaticString = #filePath, line: UInt = #line) -> HTTPRequest? {
        if case let .request(r) = parse(chunks, file: file, line: line) { return r }
        XCTFail("expected a request", file: file, line: line)
        return nil
    }

    private func status(_ raw: String) -> Int? {
        if case let .failure(s) = parse([raw]) { return s.code }
        return nil
    }

    func testGETSplitAcrossFeedsIncludingTerminator() {
        let r = request(["GET /api/st", "atus HTTP/1.1\r\nHost: 127.0.0.1:8642\r", "\n\r", "\n"])
        XCTAssertEqual(r?.method, "GET")
        XCTAssertEqual(r?.path, "/api/status")
        XCTAssertEqual(r?.header("Host"), "127.0.0.1:8642")
        XCTAssertEqual(r?.body.count, 0)
    }

    func testLeadingEmptyLinesIgnored() {
        XCTAssertEqual(request(["\r\n\r\nGET /a HTTP/1.1\r\nHost: x\r\n\r\n"])?.path, "/a")
        XCTAssertEqual(request(["\r\n", "\r\n", "GET /b HTTP/1.1\r\n\r\n"])?.path, "/b")
    }

    func testNeedsMoreUntilHeadersEnd() {
        var p = HTTPRequestParser()
        guard case .needMore = p.feed(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) else { return XCTFail() }
    }

    func testPOSTBodyInTwoChunks() {
        let r = request(["POST /api/scanner/key HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: 14\r\n\r\n{\"key\":",
                         "\"menu\"}"])
        XCTAssertEqual(r?.method, "POST")
        XCTAssertEqual(r.map { String(decoding: $0.body, as: UTF8.self) }, "{\"key\":\"menu\"}")
        XCTAssertEqual(r?.hasJSONContentType, true)
    }

    func testExpectContinue() {
        var p = HTTPRequestParser()
        guard case .needMore = p.feed(Data("POST /x HTTP/1.1\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\n".utf8)) else { return XCTFail() }
        XCTAssertTrue(p.expectsContinue)
        guard case .request = p.feed(Data("{}".utf8)) else { return XCTFail() }
    }

    func testQueryDecoding() {
        let target = "/api/activity/talkgroups?system=Michigan%27s+Public%20Safety+(MPSCS)&site=&q=a&q=b&x=%28y%29&flag"
        let r = request(["GET \(target) HTTP/1.1\r\n\r\n"])
        XCTAssertEqual(r?.path, "/api/activity/talkgroups")
        XCTAssertEqual(r?.rawTarget, target)
        XCTAssertEqual(r?.query["system"], "Michigan's Public Safety (MPSCS)")
        XCTAssertEqual(r?.query["site"], "")
        XCTAssertEqual(r?.query["q"], "a")
        XCTAssertEqual(r?.query["x"], "(y)")
        XCTAssertEqual(r?.query["flag"], "")
        XCTAssertEqual(r?.queryValue("missing"), nil)
    }

    func testPathIsPercentDecoded() {
        XCTAssertEqual(request(["GET /a%20b HTTP/1.0\r\n\r\n"])?.path, "/a b")
    }

    func testHeadersLowercasedAndCookies() {
        let r = request(["GET / HTTP/1.1\r\nX-Thing:  value  \r\nCookie: a=1; scannerdeck_code=abc\r\nCookie: b=\"2\"\r\n\r\n"])
        XCTAssertEqual(r?.headers["x-thing"], "value")
        XCTAssertEqual(r?.header("X-THING"), "value")
        XCTAssertEqual(r?.cookies, ["a": "1", "scannerdeck_code": "abc", "b": "2"])
    }

    func testHeaderTooLarge() {
        let big = String(repeating: "a", count: 17_000)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nX: \(big)\r\n\r\n"), 431)
        var p = HTTPRequestParser()
        guard case let .failure(s) = p.feed(Data("GET / HTTP/1.1\r\nX: \(big)".utf8)) else { return XCTFail() }
        XCTAssertEqual(s.code, 431)
    }

    func testBodyTooLarge() {
        XCTAssertEqual(status("POST / HTTP/1.1\r\nContent-Length: 65537\r\n\r\n"), 413)
    }

    func testChunkedNotSupported() {
        XCTAssertEqual(status("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), 501)
    }

    func testBadRequestLines() {
        XCTAssertEqual(status("GET\r\n\r\n"), 400)
        XCTAssertEqual(status("GET  / HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET http://x/ HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("G@T / HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nNoColon\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nContent-Length: abc\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / FOO\r\n\r\n"), 400)
    }

    func testPathTraversalRejected() {
        XCTAssertEqual(status("GET /clips/../x HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /%2e%2e/etc/passwd HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /clips/%2E%2E/x HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /a%00b HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /a\\b HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /a%5cb HTTP/1.1\r\n\r\n"), 400)
    }

    func testHTTP2PrefaceRejected() {
        let code = status("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
        XCTAssertTrue(code == 505 || code == 400, "\(String(describing: code))")
        XCTAssertEqual(status("GET / HTTP/2.0\r\n\r\n"), 505)
    }
}
