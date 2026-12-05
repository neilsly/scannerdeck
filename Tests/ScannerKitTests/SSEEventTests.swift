@testable import ScannerKit
import XCTest

final class SSEEventTests: XCTestCase {
    private func s(_ e: SSEEvent) -> String { String(decoding: e.encoded(), as: UTF8.self) }

    func testSingleLine() {
        XCTAssertEqual(s(SSEEvent(name: "status", data: #"{"a":1}"#)), "event: status\ndata: {\"a\":1}\n\n")
    }

    func testMultiLine() {
        XCTAssertEqual(s(SSEEvent(name: "x", data: "a\nb")), "event: x\ndata: a\ndata: b\n\n")
        XCTAssertEqual(s(SSEEvent(name: "x", data: "a\r\nb\rc")), "event: x\ndata: a\ndata: b\ndata: c\n\n")
    }

    func testNameCannotInjectLines() {
        XCTAssertEqual(s(SSEEvent(name: "a\nb", data: "")), "event: ab\ndata: \n\n")
    }

    func testRetryAndPing() {
        XCTAssertEqual(String(decoding: SSEEvent.retry, as: UTF8.self), "retry: 3000\n\n")
        XCTAssertEqual(String(decoding: SSEEvent.ping, as: UTF8.self), ": ping\n\n")
    }
}
