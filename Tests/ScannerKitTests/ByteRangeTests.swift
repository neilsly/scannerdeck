@testable import ScannerKit
import XCTest

final class ByteRangeTests: XCTestCase {
    func r(_ h: String?, _ len: Int = 1000) -> ByteRange.Resolution { ByteRange.resolve(header: h, length: len) }

    func testRanges() {
        XCTAssertEqual(r(nil), .full)
        XCTAssertEqual(r("bytes=0-1"), .partial(0 ... 1))
        XCTAssertEqual(r("bytes=0-"), .partial(0 ... 999))
        XCTAssertEqual(r("bytes=10-"), .partial(10 ... 999))
        XCTAssertEqual(r("bytes=-500"), .partial(500 ... 999))
        XCTAssertEqual(r("bytes=-99999"), .partial(0 ... 999))
        XCTAssertEqual(r("bytes=900-5000"), .partial(900 ... 999))
        XCTAssertEqual(r("Bytes=0-1"), .partial(0 ... 1))
    }

    func testUnsatisfiable() {
        XCTAssertEqual(r("bytes=1000-"), .unsatisfiable)
        XCTAssertEqual(r("bytes=1000-2000"), .unsatisfiable)
        XCTAssertEqual(r("bytes=-0"), .unsatisfiable)
    }

    func testIgnoredHeaders() {
        XCTAssertEqual(r("bytes=5-2"), .full)
        XCTAssertEqual(r("garbage"), .full)
        XCTAssertEqual(r("items=0-1"), .full)
        XCTAssertEqual(r("bytes=0-1,5-6"), .full)
        XCTAssertEqual(r("bytes=a-b"), .full)
        XCTAssertEqual(r("bytes=-"), .full)
    }

    func testZeroLengthFile() {
        XCTAssertEqual(r(nil, 0), .full)
        XCTAssertEqual(r("bytes=0-", 0), .unsatisfiable)
        XCTAssertEqual(r("bytes=0-1", 0), .unsatisfiable)
        XCTAssertEqual(r("bytes=-5", 0), .unsatisfiable)
    }

    func testContentRange() {
        XCTAssertEqual(ByteRange.contentRange(0 ... 1, length: 29164), "bytes 0-1/29164")
    }
}
