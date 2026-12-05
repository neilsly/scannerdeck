import Foundation
@testable import ScannerKit
import XCTest

final class HTTPResponseTests: XCTestCase {
    private func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }

    func testHeaderBlockFormat() {
        let r = HTTPResponse(status: .ok, headers: [("Content-Type", "text/plain")], body: .data(Data("hi".utf8)))
        let s = text(r.serialized())
        XCTAssertTrue(s.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(s.contains("Content-Type: text/plain\r\n"))
        XCTAssertTrue(s.contains("Content-Length: 2\r\n"))
        XCTAssertTrue(s.contains("Connection: close\r\n"))
        XCTAssertTrue(s.contains("X-Content-Type-Options: nosniff\r\n"))
        XCTAssertTrue(s.contains("Referrer-Policy: no-referrer\r\n"))
        XCTAssertTrue(s.contains("Cache-Control: no-store\r\n"))
        XCTAssertTrue(s.hasSuffix("\r\n\r\nhi"))
        XCTAssertTrue(text(r.serialized(headOnly: true)).hasSuffix("\r\n\r\n"))
    }

    func testExplicitHeadersWinOverDefaults() {
        let r = HTTPResponse(status: .ok, headers: [("Cache-Control", "no-cache")])
        let s = text(r.headerBlock(contentLength: 0))
        XCTAssertTrue(s.contains("Cache-Control: no-cache\r\n"))
        XCTAssertFalse(s.contains("no-store"))
    }

    func testHeaderInjectionStripped() {
        let r = HTTPResponse(status: .ok, headers: [("X", "a\r\nSet-Cookie: evil")])
        XCTAssertFalse(text(r.headerBlock(contentLength: 0)).contains("\r\nSet-Cookie"))
    }

    func testPartialContentHeaders() {
        var r = HTTPResponse(status: .partialContent, headers: [("Content-Type", "audio/wav")])
        r.setHeader("Content-Range", ByteRange.contentRange(0 ... 1, length: 100))
        r.setHeader("Accept-Ranges", "bytes")
        let s = text(r.headerBlock(contentLength: 2))
        XCTAssertTrue(s.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        XCTAssertTrue(s.contains("Content-Range: bytes 0-1/100\r\n"))
        XCTAssertTrue(s.contains("Content-Length: 2\r\n"))
    }

    func testNoContentHasNoLength() {
        XCTAssertFalse(text(HTTPResponse.noContent.serialized()).contains("Content-Length"))
    }

    func testErrorJSONShape() throws {
        let r = HTTPResponse.error(.conflict, code: "not_connected", message: "Connect first.")
        XCTAssertEqual(r.status.code, 409)
        XCTAssertEqual(r.header("content-type"), "application/json; charset=utf-8")
        guard case let .data(d) = r.body else { return XCTFail() }
        let obj = try JSONSerialization.jsonObject(with: d) as? [String: [String: String]]
        XCTAssertEqual(obj?["error"]?["code"], "not_connected")
        XCTAssertEqual(obj?["error"]?["message"], "Connect first.")
        XCTAssertEqual(HTTPResponse.error(.notFound, message: "x").header("Content-Type"), HTTPResponse.jsonContentType)
    }

    func testRedirectWithCookie() {
        let policy = AccessPolicy(scope: .lan, code: "abcdefghjkmnpqrs", port: 8642)
        let r = HTTPResponse.redirect(to: "/", headers: [("Set-Cookie", policy.setCookieHeader())])
        let s = text(r.serialized())
        XCTAssertTrue(s.hasPrefix("HTTP/1.1 302 Found\r\n"))
        XCTAssertTrue(s.contains("Location: /\r\n"))
        XCTAssertTrue(s.contains("Set-Cookie: scannerdeck_code=abcdefghjkmnpqrs; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax\r\n"))
    }

    func testJSONDatesAndOmittedNils() throws {
        struct V: Encodable { var when: Date; var missing: String?; var path: String }
        let r = HTTPResponse.json(V(when: Date(timeIntervalSince1970: 1_796_479_402), missing: nil, path: "/clips/a.wav"))
        guard case let .data(d) = r.body else { return XCTFail() }
        let obj = try JSONSerialization.jsonObject(with: d) as? [String: String]
        XCTAssertEqual(obj, ["when": "2026-12-05T14:03:22Z", "path": "/clips/a.wav"])
        XCTAssertTrue(text(d).contains("\"/clips/a.wav\"")) // slashes unescaped
    }

    func testEventStreamKeepsConnectionOpen() {
        let r = HTTPResponse(status: .ok, headers: [("Content-Type", "text/event-stream")], body: .eventStream(initial: []))
        let s = text(r.headerBlock(contentLength: nil))
        XCTAssertTrue(s.contains("Connection: keep-alive"))
        XCTAssertFalse(s.contains("Content-Length"))
    }
}
