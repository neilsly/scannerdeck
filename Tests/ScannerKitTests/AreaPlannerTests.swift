import XCTest
@testable import ScannerKit

/// Backlog #2: site-first trunked programming.
final class AreaPlannerTests: XCTestCase {
    // Roughly Grand Rapids, MI.
    static let zip = ImportLocation(latitude: 42.96, longitude: -85.66, rangeMiles: 0)

    static func site(_ id: Int, _ name: String, lat: Double, lon: Double, range: Double, county: Int,
                     freqs: [(Double, String)]) -> RRSiteItem
    {
        RRImporter.siteItem(RRTrsSite(id: id, number: "\(id)", description: name, countyId: county,
                                      location: ImportLocation(latitude: lat, longitude: lon, rangeMiles: range),
                                      frequencies: freqs.enumerated().map { (mhz: $1.0, lcn: $0, use: $1.1) }))
    }

    static func tg(_ id: Int, _ tgid: Int, cat: Int, service: Int = 21, enc: RREncryption = .none) -> RRTalkgroupItem {
        RRTalkgroupItem(id: id, talkgroup: ImportTalkgroup(name: "TG\(tgid)", tgid: String(tgid), serviceType: service,
                                                           avoided: enc == .full),
                        alpha: "", description: "", categoryId: cat, encryption: enc)
    }

    static let catalog = RRTrunkCatalog(
        systemId: 1, name: "MPSCS", type: "P25Standard",
        sites: [
            site(1, "Lansing Simulcast", lat: 42.73, lon: -84.55, range: 25, county: 33,
                 freqs: [(853.1, "c"), (853.2, ""), (853.3, "a")]),
            site(2, "Grand Rapids Simulcast", lat: 42.97, lon: -85.67, range: 20, county: 41,
                 freqs: [(851.1, "c"), (851.2, ""), (851.3, ""), (851.4, "a")]),
            site(3, "Rockford", lat: 43.12, lon: -85.56, range: 15, county: 41, freqs: [(852.0, ""), (852.1, "")]),
        ],
        categories: [
            RRTalkgroupCategory(id: 10, name: "Statewide Interop", sort: 1),
            RRTalkgroupCategory(id: 20, name: "Kent County Sheriff", sort: 2),
            RRTalkgroupCategory(id: 30, name: "Ingham County", sort: 3,
                                location: ImportLocation(latitude: 42.6, longitude: -84.4, rangeMiles: 20)),
            RRTalkgroupCategory(id: 40, name: "West Michigan Regional", sort: 4,
                                location: ImportLocation(latitude: 43.0, longitude: -85.7, rangeMiles: 40)),
        ],
        talkgroups: [
            tg(100, 1, cat: 10, service: 11),
            tg(200, 1201, cat: 20, service: 2),
            tg(201, 1202, cat: 20, service: 7, enc: .partial),
            tg(202, 1203, cat: 20, service: 7, enc: .full),
            tg(300, 3001, cat: 30, service: 2),
            tg(400, 4001, cat: 40, service: 3),
        ]
    )

    var planner: AreaPlanner {
        AreaPlanner(catalog: Self.catalog, point: Self.zip, countyId: 41, countyName: "Kent County", city: "Grand Rapids")
    }

    func testControlChannelUseFlags() {
        let gr = Self.catalog.sites[1]
        XCTAssertEqual(gr.site.frequencies.count, 4)
        XCTAssertEqual(gr.controlFrequencies.map(\.hz), [851_100_000, 851_400_000])
        XCTAssertEqual(gr.importSite(controlOnly: true).frequencies.map(\.hz), [851_100_000, 851_400_000])
        XCTAssertEqual(gr.importSite(controlOnly: false).frequencies.count, 4)
        // No marked control channel: keep every frequency so the site still works.
        let rockford = Self.catalog.sites[2]
        XCTAssertFalse(rockford.hasMarkedControlChannels)
        XCTAssertEqual(rockford.importSite(controlOnly: true).frequencies.count, 2)
    }

    func testSitesRankedNearestFirstAndCoveringSiteSuggested() {
        let ranked = planner.rankedSites()
        XCTAssertEqual(ranked.map(\.id), [2, 3, 1])
        XCTAssertTrue(ranked[0].covers)
        XCTAssertTrue(ranked[0].inCounty)
        XCTAssertFalse(ranked[2].covers)
        XCTAssertEqual(planner.suggestedSiteID(), 2)
    }

    func testSuggestedCategoriesByCountyNameKeywordAndCoverage() {
        XCTAssertEqual(planner.suggestedCategoryIDs(), [10, 20, 40]) // not Ingham (other side of the state)
        XCTAssertEqual(planner.suggestionReason(for: Self.catalog.categories[1]), "Mentions Kent County")
        XCTAssertEqual(planner.suggestionReason(for: Self.catalog.categories[0]), "Statewide / interop")
        XCTAssertEqual(planner.suggestionReason(for: Self.catalog.categories[3]), "Covers this area")
    }

    func testEncryptionRules() {
        XCTAssertEqual(planner.suggestedTalkgroupIDs(includePartial: false), [100, 200, 400])
        XCTAssertEqual(planner.suggestedTalkgroupIDs(includePartial: true), [100, 200, 201, 400])
        XCTAssertEqual(planner.fullyEncryptedCount, 1)
        XCTAssertEqual(planner.partlyEncryptedCount, 1)
        // Fully encrypted never appears among eligible talkgroups, even with partial on.
        XCTAssertFalse(planner.eligibleTalkgroups(includePartial: true).contains { $0.id == 202 })
    }

    func testServiceTypeGroups() {
        let types = planner.serviceTypes(includePartial: false)
        XCTAssertEqual(types.map(\.name), ["Law Dispatch", "Fire Dispatch", "Interop"])
        XCTAssertEqual(types.first { $0.id == 2 }?.talkgroupIDs, [200, 300])
        XCTAssertNil(types.first { $0.id == 7 }) // Law Tac only has partial / full talkgroups
        XCTAssertEqual(planner.serviceTypes(includePartial: true).first { $0.id == 7 }?.talkgroupIDs, [201])
    }

    func testMakeImportDropsIneligibleAndWritesControlChannelsOnly() {
        let t = planner.makeImport(siteIDs: [2], talkgroupIDs: [100, 200, 201, 202], includePartial: false)
        XCTAssertEqual(t.name, "MPSCS")
        XCTAssertEqual(t.sites.map(\.name), ["Grand Rapids Simulcast"])
        XCTAssertEqual(t.sites[0].frequencies.map(\.hz), [851_100_000, 851_400_000])
        XCTAssertEqual(t.groups.map(\.name), ["Statewide Interop", "Kent County Sheriff"])
        XCTAssertEqual(t.groups.flatMap(\.items).map(\.tgid), ["1", "1201"])
        let withPartial = planner.makeImport(siteIDs: [2], talkgroupIDs: [201, 202], includePartial: true)
        XCTAssertEqual(withPartial.groups.flatMap(\.items).map(\.tgid), ["1202"])
    }

    func testRerunningMergesInsteadOfDuplicating() {
        var b = HPEBuilder(nextId: 1)
        var doc = FavoritesListDocument()
        for ids in [Set([100, 200]), Set([200, 400])] {
            let sys = b.build(planner.makeImport(siteIDs: [2], talkgroupIDs: ids, includePartial: false))
            if let i = doc.systems.firstIndex(where: { $0.isSameSystem(as: sys) }) {
                doc.systems[i].merge(sys)
            } else {
                doc.systems.append(sys)
            }
        }
        XCTAssertEqual(doc.systems.count, 1)
        XCTAssertEqual(doc.systems[0].sites.count, 1)
        XCTAssertEqual(doc.systems[0].departments.flatMap(\.channels).map(\.tgid).sorted(), ["1", "1201", "4001"])
    }

    func testCountyNameNormalisation() {
        XCTAssertEqual(AreaPlanner.baseCountyName("Kent County"), "kent")
        XCTAssertEqual(AreaPlanner.baseCountyName("Orleans Parish"), "orleans")
    }
}
