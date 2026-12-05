import Foundation
@testable import ScannerKit
import XCTest

final class ClipCatalogTests: XCTestCase {
    let root = URL(fileURLWithPath: "/Users/x/Library/Application Support/ScannerDeck/clips", isDirectory: true)

    func clip(_ rel: String, root: URL? = nil) -> URL { (root ?? self.root).appendingPathComponent(rel) }

    func testIDsAreStableHexAndRootIndependent() {
        let rel = "MPSCS/Kent County Simulcast/3159/A_RUN0002_08-18-08_05-12-2026.wav"
        let a = ClipCatalog.id(for: clip(rel), root: root)
        XCTAssertTrue(ClipID.isValid(a))
        XCTAssertEqual(a.count, 16)
        XCTAssertEqual(a, ClipCatalog.id(for: clip(rel), root: root))
        let otherRoot = URL(fileURLWithPath: "/Volumes/Other/clips", isDirectory: true)
        XCTAssertEqual(a, ClipCatalog.id(for: clip(rel, root: otherRoot), root: otherRoot))
        XCTAssertEqual(a, ClipID.make(relativePath: rel))
        XCTAssertNotEqual(a, ClipCatalog.id(for: clip("MPSCS/Kent County Simulcast/3159/other.wav"), root: root))
    }

    func testLookup() {
        let urls = [clip("S/site/1/a.wav"), clip("S/site/1/b.wav")]
        let catalog = ClipCatalog(index: ["S|site|1": urls], root: root)
        XCTAssertEqual(catalog.count, 2)
        XCTAssertEqual(catalog.url(for: catalog.id(for: urls[1])), urls[1])
        XCTAssertNil(catalog.url(for: "ffffffffffffffff"))
        XCTAssertNil(catalog.url(for: catalog.id(for: urls[0]).uppercased()))
    }

    func testIsValid() {
        XCTAssertTrue(ClipID.isValid("0123456789abcdef"))
        XCTAssertFalse(ClipID.isValid("0123456789ABCDEF"))
        XCTAssertFalse(ClipID.isValid("0123456789abcde"))
        XCTAssertFalse(ClipID.isValid("0123456789abcdef0"))
        XCTAssertFalse(ClipID.isValid("../../etc/passwd"))
        XCTAssertFalse(ClipID.isValid("0123456789abcdeg"))
        XCTAssertFalse(ClipID.isValid(""))
    }

    func testClipRunName() {
        XCTAssertEqual(DiscoveryLog.clipRunName(URL(fileURLWithPath: "A_RUN0002_08-18-08_05-12-2026.wav")), "A_RUN0002")
        XCTAssertEqual(DiscoveryLog.clipRunName(URL(fileURLWithPath: "/x/B_RUN12_01-02-03_04-05-2026.wav")), "B_RUN12")
        XCTAssertEqual(DiscoveryLog.clipRunName(URL(fileURLWithPath: "08-18-08_05-12-2026.wav")), "")
    }

    func testMIMETypes() {
        XCTAssertEqual(MIMEType.forExtension("wav"), "audio/wav")
        XCTAssertEqual(MIMEType.forExtension("JS"), "text/javascript; charset=utf-8")
        XCTAssertEqual(MIMEType.forExtension("bin"), "application/octet-stream")
    }
}
