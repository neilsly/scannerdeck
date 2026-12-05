import Foundation
@testable import ScannerKit
import XCTest

final class WAVInfoTests: XCTestCase {
    static func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }

    /// RIFF/WAVE with a LIST chunk (containing an odd-sized `unid` sub-chunk) before `fmt `,
    /// like the SDS100's clips.
    static func sdsClip(dataBytes: Int = 29120, includeSamples: Bool = true) -> Data {
        var list: [UInt8] = Array("INFO".utf8) + Array("unid".utf8) + le32(7) + Array("1234567".utf8) + [0]
        if list.count % 2 == 1 { list.append(0) }
        var chunks: [UInt8] = Array("LIST".utf8) + le32(list.count) + list
        // An odd-sized chunk, padded to even.
        chunks += Array("junk".utf8) + le32(3) + [1, 2, 3, 0]
        chunks += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(8000) + le32(16000) + le16(2) + le16(16)
        chunks += Array("data".utf8) + le32(dataBytes)
        if includeSamples { chunks += [UInt8](repeating: 0, count: dataBytes) }
        return Data(Array("RIFF".utf8) + le32(4 + chunks.count) + Array("WAVE".utf8) + chunks)
    }

    func testParsesSDS100Clip() throws {
        let info = try XCTUnwrap(WAVInfo.parse(Self.sdsClip()))
        XCTAssertEqual(info.formatTag, 1)
        XCTAssertEqual(info.channels, 1)
        XCTAssertEqual(info.sampleRate, 8000)
        XCTAssertEqual(info.bitsPerSample, 16)
        XCTAssertEqual(info.dataBytes, 29120)
        XCTAssertEqual(info.duration, 1.82, accuracy: 0.0001)
        XCTAssertTrue(info.isBrowserPlayablePCM)
    }

    func testHeaderOnlyIsEnough() {
        XCTAssertEqual(WAVInfo.parse(Self.sdsClip(includeSamples: false))?.dataBytes, 29120)
    }

    func testReadFromFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wavinfo-\(UUID().uuidString).wav")
        try Self.sdsClip().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(WAVInfo.read(url)?.sampleRate, 8000)
        XCTAssertNil(WAVInfo.read(url.appendingPathExtension("missing")))
    }

    func testRejectsBadInput() {
        XCTAssertNil(WAVInfo.parse(Data()))
        XCTAssertNil(WAVInfo.parse(Data("not a wav file at all, really".utf8)))
        XCTAssertNil(WAVInfo.parse(Self.sdsClip().prefix(40)))
        var noFmt = Data(Array("RIFF".utf8) + Self.le32(12) + Array("WAVE".utf8) + Array("data".utf8) + Self.le32(0))
        XCTAssertNil(WAVInfo.parse(noFmt))
        noFmt.removeAll()
    }

    func testNonPCMIsNotBrowserPlayable() {
        XCTAssertFalse(WAVInfo(formatTag: 0x11, channels: 1, sampleRate: 8000, bitsPerSample: 4, dataBytes: 10).isBrowserPlayablePCM)
    }
}
