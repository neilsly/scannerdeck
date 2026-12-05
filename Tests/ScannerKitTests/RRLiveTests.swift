import Foundation
@testable import ScannerKit
import XCTest

/// Hits the real RadioReference API. Skipped unless `RR_CREDENTIALS` holds the
/// credentials JSON (`{"username":…,"password":…,"appKey":…}`).
final class RRLiveTests: XCTestCase {
    func testMPSCSCatalogResolvesDiscoveredTalkgroups() async throws {
        guard let json = ProcessInfo.processInfo.environment["RR_CREDENTIALS"] else { throw XCTSkip("RR_CREDENTIALS not set") }
        let creds = try JSONDecoder().decode(RRCredentials.self, from: Data(json.utf8))
        let catalog = try await RRImporter(client: RRClient(credentials: creds)).trunkCatalog(systemId: 100)
        let byTGID = Dictionary(catalog.talkgroups.map { ($0.talkgroup.tgid, $0) }) { a, _ in a }
        print("Live MPSCS: name=\(catalog.name) talkgroups=\(catalog.talkgroups.count) categories=\(catalog.categories.count)")
        XCTAssertEqual(byTGID["11801"]?.alpha, "41SPHLSEC1")
        XCTAssertEqual(byTGID["13494"]?.encryption, .full)
        XCTAssertEqual(byTGID["1397"]?.encryption, .partial)
        XCTAssertEqual(RRSystemMatcher.normalize(catalog.name),
                       RRSystemMatcher.normalize("Michigan's Public Safety Communications System (MPSCS)"))
    }
}

final class RRSystemMatcherTests: XCTestCase {
    let systems = [
        RRSystemRef(id: 2523, name: "General Communications (Grand Rapids)"),
        RRSystemRef(id: 12222, name: "Grand Rapids Public Schools"),
        RRSystemRef(id: 100, name: "Michigan&apos;s Public Safety Communications System (MPSCS)"),
    ]

    func testExactNameIgnoringPunctuationAndEntities() {
        XCTAssertEqual(RRSystemMatcher.bestMatch(for: "Michigan's Public Safety Communications System (MPSCS)", in: systems)?.id, 100)
    }

    func testAbbreviation() {
        XCTAssertEqual(RRSystemMatcher.bestMatch(for: "MI Statewide (MPSCS)", in: systems)?.id, 100)
    }

    func testNoGuessWhenAmbiguousOrUnknown() {
        XCTAssertNil(RRSystemMatcher.bestMatch(for: "Kent County Simulcast", in: systems))
        XCTAssertNil(RRSystemMatcher.bestMatch(for: "Grand Rapids", in: systems), "two systems contain it")
    }
}

final class RRLiveAutoMatchTests: XCTestCase {
    func testZipFindsMPSCS() async throws {
        guard let json = ProcessInfo.processInfo.environment["RR_CREDENTIALS"] else { throw XCTSkip("RR_CREDENTIALS not set") }
        let client = RRClient(credentials: try JSONDecoder().decode(RRCredentials.self, from: Data(json.utf8)))
        let zip = try await client.zipcode("49506")
        let county = try await client.county(zip.countyId)
        print("ZIP 49506 → county \(zip.countyId), \(county.systems.count) systems: \(county.systems.map(\.name))")
        let hit = RRSystemMatcher.bestMatch(for: "Michigan's Public Safety Communications System (MPSCS)", in: county.systems)
        XCTAssertEqual(hit?.id, 100)
    }
}
