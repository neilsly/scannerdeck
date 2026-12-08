import XCTest
@testable import ScannerKit

/// "Program From What I Heard": planning favorites from ID Search activity.
/// The fixture is a trimmed copy of a real MPSCS / Kent County Simulcast log (unit IDs removed,
/// at most 25 calls per talkgroup) plus the matching rows of the cached RadioReference table.
final class HeardPlannerTests: XCTestCase {
    static let system = "Michigan's Public Safety Communications System (MPSCS)"
    static let site = "Kent County Simulcast"

    static let fixtureDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/heard", isDirectory: true)

    static let calls: [CallRecord] = ActivityLogFile(url: fixtureDir.appendingPathComponent("activity.jsonl")).load()

    static let names: RRTalkgroupNames = {
        let data = try! Data(contentsOf: fixtureDir.appendingPathComponent("rr-100.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try! decoder.decode(RRTalkgroupNames.self, from: data)
    }()

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Detroit")!
        return c
    }()

    func plan(rules: HeardPlanRules = .standard, favorites: Set<String>? = nil, since: Date? = nil,
              calls: [CallRecord] = HeardPlannerTests.calls) -> [String: HeardCandidate]
    {
        let list = HeardPlanner.candidates(calls: calls, system: Self.system, site: Self.site, since: since,
                                           info: { Self.names.entry(tgid: $0).map(HeardTalkgroupInfo.init) },
                                           favoritesTGIDs: favorites, rules: rules, calendar: Self.calendar)
        return Dictionary(uniqueKeysWithValues: list.map { ($0.tgid, $0) })
    }

    func testFixtureLoads() {
        XCTAssertEqual(Self.calls.count, 338)
        XCTAssertTrue(Self.calls.allSatisfy { $0.unitID.isEmpty }, "fixture must not contain unit IDs")
        XCTAssertEqual(Self.names.systemId, 100)
    }

    func testDefaultVerdictsOnRealData() {
        let p = plan()
        XCTAssertEqual(p.count, 16)
        // Clear, heard every day.
        XCTAssertEqual(p["11801"]?.verdict, .regular)
        XCTAssertEqual(p["3187"]?.verdict, .regular)
        XCTAssertEqual(p["13744"]?.verdict, .regular) // fire paging, 2 days
        // RadioReference: fully encrypted.
        XCTAssertEqual(p["3359"]?.verdict, .fullyEncrypted)
        XCTAssertEqual(p["23404"]?.verdict, .fullyEncrypted)
        // Not on RR and every call reported encrypted.
        XCTAssertEqual(p["32873"]?.verdict, .heardEncrypted)
        // Not on RR, encryption unknown: left for the user to tick.
        XCTAssertEqual(p["11084"]?.verdict, .notOnRadioReference)
        // Only ever heard once.
        XCTAssertEqual(p["13572"]?.verdict, .tooQuiet)
        XCTAssertEqual(p["13572"]?.activity.calls, 1)
    }

    func testOneDayTalkgroupsNeedCallsAndMustNotBeABurst() {
        let p = plan()
        // 13626 (fire paging): 10 calls on one day, spread out → busy.
        let paging = try! XCTUnwrap(p["13626"])
        XCTAssertEqual(paging.activity.distinctDays, 1)
        XCTAssertEqual(paging.verdict, paging.activity.pattern == .visiting ? .visiting : .busy)
        // 12627 (a Macomb County EMS talkgroup, far away): one burst → visiting.
        let far = try! XCTUnwrap(p["12627"])
        XCTAssertEqual(far.activity.distinctDays, 1)
        XCTAssertEqual(far.activity.pattern, .visiting)
        XCTAssertEqual(far.verdict, .visiting)
        var rules = HeardPlanRules.standard
        rules.includeVisiting = true
        XCTAssertEqual(plan(rules: rules)["12627"]?.verdict, .busy)
        // Raising the call threshold drops one-day talkgroups to quiet.
        rules = .standard
        rules.minCalls = 100
        XCTAssertEqual(plan(rules: rules)["13626"]?.verdict, paging.activity.pattern == .visiting ? .visiting : .tooQuiet)
    }

    func testPartlyEncryptedRule() {
        // 1397 is RR encryption 1 and the scanner heard some clear calls.
        let c = try! XCTUnwrap(plan()["1397"])
        XCTAssertEqual(c.info?.encryption, .partial)
        XCTAssertTrue(c.verdict.isSuggested || c.verdict == .visiting)
        var rules = HeardPlanRules.standard
        rules.includePartlyEncrypted = false
        XCTAssertEqual(plan(rules: rules)["1397"]?.verdict, .partlyEncrypted)
    }

    func testUnlistedRule() {
        var rules = HeardPlanRules.standard
        rules.includeUnlisted = true
        let c = try! XCTUnwrap(plan(rules: rules)["11084"])
        XCTAssertNotEqual(c.verdict, .notOnRadioReference)
        XCTAssertEqual(c.channelName, "TGID 11084")
        XCTAssertEqual(c.departmentName, HeardPlanner.unlistedDepartment)
        // Heard encrypted stays out even when unlisted ones are allowed.
        XCTAssertEqual(plan(rules: rules)["32873"]?.verdict, .heardEncrypted)
    }

    func testAlreadyInFavoritesWinsAndNilMeansUnknown() {
        let p = plan(favorites: ["11801", "3359"])
        XCTAssertEqual(p["11801"]?.verdict, .alreadyInFavorites)
        XCTAssertEqual(p["11801"]?.inFavorites, true)
        XCTAssertEqual(p["3359"]?.verdict, .alreadyInFavorites)
        XCTAssertEqual(p["3187"]?.inFavorites, false)
        XCTAssertNil(plan()["3187"]?.inFavorites)
    }

    func testNamesAndDepartmentsComeFromRadioReferenceNotTheLog() {
        let c = try! XCTUnwrap(plan()["11801"])
        // The log calls it "TGID:11801" / "Unknown" for ID Search hits before RR naming.
        XCTAssertEqual(c.channelName, "41SPHLSEC1")
        XCTAssertEqual(c.departmentName, "Spectrum Health")
        XCTAssertEqual(plan()["13532"]?.departmentName, "Kent County (41) Fire Operations")
    }

    func testTGIDNormalisationMergesSpellings() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let calls = [
            CallRecord(start: t0, end: t0 + 5, system: Self.system, site: Self.site, tgid: "TGID:03187", name: "TGID:3187", department: "Unknown"),
            CallRecord(start: t0 + 60, end: t0 + 70, system: Self.system, site: Self.site, tgid: "3187"),
            CallRecord(start: t0 + 90, end: t0 + 95, system: Self.system, site: Self.site, tgid: " 03187 "),
            CallRecord(start: t0 + 99, end: t0 + 100, system: Self.system, site: Self.site, tgid: "TGID:---"),
            CallRecord(start: t0 + 99, end: t0 + 100, system: "Other", site: Self.site, tgid: "3187"),
            CallRecord(start: t0 + 99, end: t0 + 100, system: Self.system, site: "Other Site", tgid: "3187"),
        ]
        let p = plan(calls: calls)
        XCTAssertEqual(Array(p.keys), ["3187"])
        XCTAssertEqual(p["3187"]?.activity.calls, 3)
        XCTAssertEqual(p["3187"]?.channelName, "08P911")
        // Favorites spelled with leading zeros still count.
        let fav = HeardPlanner.programmedTGIDs(in: [Self.favSystem(tgids: ["03187"])], systemName: Self.system.uppercased())
        XCTAssertEqual(fav, ["3187"])
        XCTAssertEqual(plan(favorites: fav, calls: calls)["3187"]?.verdict, .alreadyInFavorites)
        // All sites merged.
        let all = HeardPlanner.candidates(calls: calls, system: Self.system, site: nil, since: nil,
                                          info: { _ in nil }, favoritesTGIDs: nil, calendar: Self.calendar)
        XCTAssertEqual(all.first?.activity.calls, 4)
        XCTAssertEqual(all.first?.activity.site, HeardPlanner.allSites)
    }

    func testTimeWindow() {
        let last = Self.calls.map(\.start).max()!
        let since = last.addingTimeInterval(-24 * 3600)
        let p = plan(since: since)
        XCTAssertTrue(p.values.allSatisfy { $0.activity.firstHeard >= since })
        XCTAssertLessThan(p.count, 16)
        XCTAssertTrue(p.values.allSatisfy { $0.activity.distinctDays <= 2 })
    }

    func testServiceTypeGuess() {
        func guess(_ a: String, _ d: String, _ c: String) -> Int {
            HeardPlanner.guessServiceType(HeardTalkgroupInfo(alpha: a, description: d, category: c))
        }
        XCTAssertEqual(guess("41FDN", "Fire North Dispatch", "Kent County (41) Fire Operations"), 3)
        XCTAssertEqual(guess("41FG2", "Fireground 2", "Kent County (41) Fire Operations"), 8)
        XCTAssertEqual(guess("08P911", "Law Dispatch", "Barry County (08) Law Enforcement"), 2)
        XCTAssertEqual(guess("41AMRDISP", "Kent County Dispatch", "AMR EMS"), 4)
        XCTAssertEqual(guess("GRANDCFP1", "Grand Region", "MDOT - Grand Region"), 26)
        XCTAssertEqual(guess("X", "Y", "Z"), ServiceType.other)
        XCTAssertEqual(HeardPlanner.guessServiceType(nil), ServiceType.other)
        // A full catalog's service type wins over the guess.
        let item = RRTalkgroupItem(id: 1, talkgroup: ImportTalkgroup(name: "A", tgid: "5", audioType: "DIGITAL", serviceType: 23),
                                   alpha: "A", description: "Fire", categoryId: 1)
        let info = HeardTalkgroupInfo(item, category: "Cat")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let c = HeardPlanner.candidates(calls: [CallRecord(start: t0, end: t0, system: "S", site: "X", tgid: "5")],
                                        system: "S", site: "X", since: nil, info: { _ in info }, favoritesTGIDs: nil)
        XCTAssertEqual(c.first?.serviceType, 23)
        XCTAssertEqual(c.first?.audioType, "DIGITAL")
    }

    // MARK: Import, preview and writing

    static func favSystem(tgids: [String], department: String = "Kent County (41) Fire Operations") -> FavSystem {
        var b = HPEBuilder(nextId: 1)
        let trunk = ImportTrunk(name: system, type: "P25Standard",
                                sites: [ImportSite(name: site, location: nil, frequencies: [(hz: 851_000_000, lcn: 1)])],
                                groups: [ImportGroup(name: department, items: tgids.map { ImportTalkgroup(name: "TG\($0)", tgid: $0) })])
        return b.build(trunk)
    }

    func testImportGroupsByCategoryAndExcludesEncryptedAndDuplicates() {
        let p = plan()
        let picked = Array(p.values) // everything, even blocked ones: makeImport must filter
        let trunk = HeardPlanner.makeImport(picked, systemName: Self.system, systemType: "P25Standard",
                                            renames: ["11801": "  Spectrum Sec 1 "], excluding: ["3187"])
        let tgids = trunk.groups.flatMap(\.items).map(\.tgid)
        XCTAssertFalse(tgids.contains("3359"), "fully encrypted never written")
        XCTAssertFalse(tgids.contains("23404"))
        XCTAssertFalse(tgids.contains("32873"), "heard encrypted never written")
        XCTAssertFalse(tgids.contains("3187"), "already in the target system")
        XCTAssertEqual(Set(tgids).count, tgids.count)
        XCTAssertTrue(trunk.groups.flatMap(\.items).allSatisfy { !$0.avoided })
        let names = trunk.groups.map(\.name)
        XCTAssertEqual(names, names.sorted { a, b in
            if (a == HeardPlanner.unlistedDepartment) != (b == HeardPlanner.unlistedDepartment) { return b == HeardPlanner.unlistedDepartment }
            return a.localizedStandardCompare(b) == .orderedAscending
        })
        XCTAssertEqual(names.last, HeardPlanner.unlistedDepartment) // 11084
        let spectrum = try! XCTUnwrap(trunk.groups.first { $0.name == "Spectrum Health" })
        XCTAssertEqual(spectrum.items.map(\.name), ["Spectrum Sec 1"])
        let fire = try! XCTUnwrap(trunk.groups.first { $0.name == "Kent County (41) Fire Operations" })
        XCTAssertEqual(fire.items.map(\.tgid), fire.items.map(\.tgid).sorted { Int($0)! < Int($1)! })
        // Everything into one renamed department.
        let one = HeardPlanner.makeImport([p["11801"]!, p["3069"]!], systemName: Self.system, systemType: "P25Standard",
                                          departments: ["11801": "Heard", "3069": "Heard"])
        XCTAssertEqual(one.groups.map(\.name), ["Heard"])
        XCTAssertEqual(one.groups[0].items.map(\.tgid), ["3069", "11801"])
    }

    func testPreviewAndMergeIntoExistingSystem() {
        let existing = Self.favSystem(tgids: ["13532", "13552"])
        // Favorites as seen when the plan was made (13552 was added to the list since).
        let p = plan(favorites: ["13532"])
        XCTAssertEqual(p["13532"]?.verdict, .alreadyInFavorites)
        let picked = [p["13552"]!, p["13572"]!, p["11801"]!, p["13532"]!]
        let trunk = HeardPlanner.makeImport(picked, systemName: Self.system, systemType: "P25Standard")
        let preview = HeardPlanner.preview(trunk, into: existing)
        XCTAssertFalse(preview.systemIsNew)
        XCTAssertEqual(preview.skippedDuplicates, ["13552"])
        let fire = try! XCTUnwrap(preview.departments.first { $0.name == "Kent County (41) Fire Operations" })
        XCTAssertFalse(fire.isNew)
        XCTAssertEqual(fire.talkgroups.map(\.tgid), ["13572"])
        XCTAssertEqual(preview.departments.first { $0.name == "Spectrum Health" }?.isNew, true)
        XCTAssertEqual(preview.talkgroupCount, 2)
        // The real merge does what the preview said.
        var merged = existing
        var b = HPEBuilder(nextId: 100)
        let built = b.build(HeardPlanner.makeImport(picked, systemName: Self.system, systemType: "P25Standard",
                                                    excluding: HeardPlanner.programmedTGIDs(in: [existing], systemName: Self.system)))
        merged.merge(built)
        XCTAssertEqual(merged.sites.count, 1)
        XCTAssertEqual(merged.departments.count, 2)
        let all = merged.departments.flatMap(\.channels).map(\.tgid)
        XCTAssertEqual(all.sorted(), ["11801", "13532", "13552", "13572"].sorted())
        let fireDept = merged.departments.first { $0.record.name == "Kent County (41) Fire Operations" }!
        let parentId = HPEBuilder.ownId(of: fireDept.record)
        XCTAssertTrue(fireDept.channels.allSatisfy { $0.idValue("TGroupId") == parentId })
    }

    func testNewSystemCopiesSitesFromExistingFavorites() {
        let source = Self.favSystem(tgids: ["13532"])
        let sites = HeardPlanner.sitesToCopy(from: [source], systemName: Self.system, heardSite: "kent county simulcast")
        XCTAssertEqual(sites.count, 1)
        XCTAssertTrue(HeardPlanner.sitesToCopy(from: [source], systemName: "Other", heardSite: nil).isEmpty)
        let p = plan()
        let trunk = HeardPlanner.makeImport([p["11801"]!], systemName: Self.system, systemType: "P25Standard")
        XCTAssertTrue(HeardPlanner.preview(trunk, into: nil).systemIsNew)

        var b = HPEBuilder(nextId: 500)
        var sys = b.build(trunk)
        sys.sites = b.copySites(sites, into: sys.record)
        let site = sys.sites[0]
        XCTAssertEqual(site.record.name, Self.site)
        XCTAssertEqual(site.record.idValue("TrunkId"), HPEBuilder.ownId(of: sys.record))
        XCTAssertNotEqual(HPEBuilder.ownId(of: site.record), HPEBuilder.ownId(of: sites[0].record))
        XCTAssertEqual(site.frequencies.map(\.frequencyHz), [851_000_000])
        XCTAssertEqual(site.frequencies[0].idValue("SiteId"), HPEBuilder.ownId(of: site.record))
        // Ids stay unique in the written document.
        let doc = FavoritesListDocument(systems: [sys])
        let ids = doc.records.compactMap(HPEBuilder.ownId(of:))
        XCTAssertEqual(Set(ids).count, ids.count)
        // Round-trips through the file format.
        let text = String(decoding: doc.serialized(), as: UTF8.self)
        let reparsed = FavoritesListDocument.parse(text)
        XCTAssertEqual(reparsed.systems.first?.sites.first?.frequencies.count, 1)
        XCTAssertEqual(reparsed.systems.first?.departments.first?.channels.first?.tgid, "11801")
    }

    func testCopyKeepsBlankIdRecordsAsIs() {
        // Scanner/Sentinel files leave id columns blank.
        let site = HPERecord(type: RecordType.site, fields: ["", "", "Kent", "Off", "42.9", "-85.6", "20.0", "AUTO"])
        let freq = HPERecord(type: RecordType.tFreq, fields: ["", "", "", "Off", "851000000", "1", "Srch"])
        let sys = HPERecord(type: RecordType.trunk, fields: ["", "", "MPSCS", "Off"])
        var b = HPEBuilder(nextId: 1)
        let copied = b.copySites([FavSite(record: site, frequencies: [freq])], into: sys)
        XCTAssertEqual(copied[0].record.fields, site.fields)
        XCTAssertEqual(copied[0].frequencies[0].fields, freq.fields)
        XCTAssertNotEqual(copied[0].record.id, site.id)
    }
}
