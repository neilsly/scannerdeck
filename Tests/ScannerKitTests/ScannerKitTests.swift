import XCTest
@testable import ScannerKit

final class ProtocolTests: XCTestCase {
    static let statusXML = """
    GSI,<XML>,\r<?xml version="1.0" encoding="utf-8"?>\r<ScannerInfo Mode="Trunk Scan" V_Screen="trunk_scan">\r\
    <MonitorList Name="Metro" Index="1" ListType="FL" Q_Key="1" N_Tag="None" DB_Counter="1" />\r\
    <System Name="Sacramento Regional" Index="22" Avoid="Off" SystemType="P25 Trunk" Q_Key="2" N_Tag="None" Hold="Off" />\r\
    <Department Name="Sheriff" Index="23" Avoid="Off" Q_Key="5" Hold="Off" />\r\
    <TGID Name="SSO Dispatch" Index="24" Avoid="Off" TGID="TGID:2101" SetSlot="Any" RecSlot="Any" N_Tag="None" Hold="On" SvcType="Law Dispatch" P_Ch="Off" LVL="0" />\r\
    <UnitID Name="" U_Id="UID:1234567" />\r\
    <Site Name="Simulcast" Index="25" Avoid="Off" Q_Key="None" Hold="Off" Mod="Auto" />\r\
    <SiteFrequency Freq=" 851.0125MHz" IFX="Off" SAS="All" SAD="None" />\r\
    <Property F="Off" VOL="12" SQL="3" Sig="4" Att="Off" Rec="Off" KeyLock="Off" P25Status="Data" Mute="Unmute" Backlight="100" A_Led="Off" Dir="Up" Rssi="-85" />\r\
    <ViewDescription><InfoArea1 Text="F0:12345678-*" /><InfoArea2 Text="S1:--------" /><PopupScreen Text="" Button="" /></ViewDescription>\r\
    </ScannerInfo>\r
    """

    func testFramerSplitsLinesAndXML() {
        var framer = ResponseFramer()
        let stream = "MDL,SDS100\rVER,Version 1.23.04\r" + Self.statusXML + "VOL,OK\r"
        // Feed in awkward chunk sizes to exercise buffering.
        var messages: [ScannerMessage] = []
        let bytes = Array(stream.utf8)
        var i = 0
        while i < bytes.count {
            let end = min(i + 7, bytes.count)
            messages += framer.feed(Data(bytes[i ..< end]))
            i = end
        }
        XCTAssertEqual(messages.count, 4)
        guard case let .response(cmd, fields, _) = messages[0] else { return XCTFail() }
        XCTAssertEqual(cmd, "MDL"); XCTAssertEqual(fields, ["SDS100"])
        guard case let .status(info, source) = messages[2] else { return XCTFail("expected status") }
        XCTAssertEqual(source, "GSI")
        XCTAssertEqual(info.mode, "Trunk Scan")
        guard case let .response(c2, f2, _) = messages[3] else { return XCTFail() }
        XCTAssertEqual(c2, "VOL"); XCTAssertEqual(f2, ["OK"])
    }

    func testScannerInfoAccessors() throws {
        let info = try XCTUnwrap(ScannerInfo(xml: Self.statusXML))
        XCTAssertEqual(info.favoritesListName, "Metro")
        XCTAssertEqual(info.systemName, "Sacramento Regional")
        XCTAssertEqual(info.departmentName, "Sheriff")
        XCTAssertEqual(info.channelName, "SSO Dispatch")
        XCTAssertEqual(info.tgid, "TGID:2101")
        XCTAssertEqual(info.unitID, "UID:1234567")
        XCTAssertEqual(info.frequency, "851.0125MHz")
        XCTAssertEqual(info.signal, 4)
        XCTAssertEqual(info.volume, 12)
        XCTAssertEqual(info.squelch, 3)
        XCTAssertTrue(info.isHold)
        XCTAssertTrue(info.isOnChannel)
        XCTAssertEqual(info.displayText, ["F0:12345678-*", "S1:--------"])
    }

    func testCommands() {
        XCTAssertEqual(ScannerCommand.key(.menu), "KEY,M,P")
        XCTAssertEqual(ScannerCommand.key(.knobRight, .longPress), "KEY,>,L")
        XCTAssertEqual(ScannerCommand.volume(99, model: "SDS100"), "VOL,15")
        XCTAssertEqual(ScannerCommand.volume(99, model: "SDS200"), "VOL,29")
        XCTAssertEqual(ScannerCommand.squelch(99, model: "SDS150GBT"), "SQL,15")
        XCTAssertEqual(ScannerCommand.squelch(99, model: "SDS200"), "SQL,19")
        XCTAssertEqual(ScannerCommand.squelch(-1), "SQL,0")
        XCTAssertEqual(ScannerCommand.volumeRange(model: ""), 0 ... 15)
        XCTAssertEqual(ScannerCommand.push(intervalMs: 10), "PSI,100")
        XCTAssertEqual(ScannerCommand.massStorage(seconds: 300), "MSM,0300")
        XCTAssertEqual(ScannerCommand.massStorage(seconds: 5), "MSM,0030")
        XCTAssertEqual(ScannerCommand.massStorage(seconds: 99_999), "MSM,9999")
        XCTAssertEqual(ScannerCommand.chooseMassStorage, "KEY,E,P")
        XCTAssertEqual(ScannerCommand.chooseSerialPort, "KEY,.,P")
        XCTAssertEqual(ScannerCommand.powerOff, "POF")
    }

    func testDetectsUSBModePrompt() throws {
        let xml = """
        <ScannerInfo Mode="Trunk Scan" V_Screen="conventional_scan">
        <PopupScreen Text="USB Cable Detected&#xD;&#xD;Select USB mode&#xD;&#xD;Mass Storage=&quot;E&quot; / Serial Port=&quot;.&quot;">
        <Button Text="&quot;E&quot; (Yes)" KeyCode="E" />
        <Button Text="&quot;.&quot; (No)" KeyCode="." />
        </PopupScreen>
        </ScannerInfo>
        """
        XCTAssertTrue(try XCTUnwrap(ScannerInfo(xml: xml)).isUSBModePrompt)
        let plain = try XCTUnwrap(ScannerInfo(xml: "<ScannerInfo Mode=\"Scan\" V_Screen=\"x\"></ScannerInfo>"))
        XCTAssertFalse(plain.isUSBModePrompt)
    }
}

final class FavoritesTests: XCTestCase {
    static let sample = [
        "TargetModel\tBCDx36HP",
        "FormatVersion\t1.00",
        "Conventional\tAgencyId=1\tCounty Fire\tOff\t\tConventional\tOff\tOff\t0\tOff\tOff\tNormal\tOff",
        "DQKs_Status\tOn\tOff\tOff",
        "C-Group\tCGroupId=2\tAgencyId=1\tFire\tOff\t38.500000\t-121.400000\t20.0\tCircle\tOff\tGlobal",
        "C-Freq\tCFreqId=3\tCGroupId=2\tDispatch\tOff\t154280000\tNFM\tTONE=C156.7\t3\tOff\t2\t0\tOff\tAuto\tOff\tOn\tOff\tOff",
        "C-Freq\tCFreqId=4\tCGroupId=2\tTac 2\tOn\t154295000\tNFM\t\t8\tOff\t2\t0\tOff\tAuto\tOff\tOn\tOff\tOff",
        "Trunk\tTrunkId=5\tSac Regional\tOff\t\tP25Standard\tOff\tOff\tAuto\tIgnore\tSrch\tOff\tOff\t0",
        "Site\tSiteId=6\tTrunkId=5\tSimulcast\tOff\t38.5\t-121.4\t25.0\tAUTO\tStandard\tEot\tCircle",
        "T-Freq\tTFreqId=7\tSiteId=6\t\tOff\t851012500\t0\tSrch",
        "T-Group\tTGroupId=8\tTrunkId=5\tSheriff\tOff\t0.000000\t0.000000\t0.0\tCircle\tOff",
        "TGID\tTid=9\tTGroupId=8\tSSO Dispatch\tOff\t2101\tALL\t2\t2\t0\tOff\tAuto\tOff\tOn\tOff\tOff\tAny",
    ].joined(separator: "\r\n") + "\r\n"

    func testParseTree() {
        let doc = FavoritesListDocument.parse(Self.sample)
        XCTAssertEqual(doc.header.count, 2)
        XCTAssertEqual(doc.systems.count, 2)
        let conv = doc.systems[0]
        XCTAssertFalse(conv.isTrunk)
        XCTAssertEqual(conv.record.name, "County Fire")
        XCTAssertEqual(conv.extras.first?.type, "DQKs_Status")
        XCTAssertEqual(conv.departments.first?.channels.count, 2)
        let ch = conv.departments[0].channels[0]
        XCTAssertEqual(ch.name, "Dispatch")
        XCTAssertEqual(ch.frequencyHz, 154_280_000)
        XCTAssertEqual(ch.frequencyMHz, 154.28, accuracy: 1e-9)
        XCTAssertEqual(ch.modulation, "NFM")
        XCTAssertEqual(ch.audioOption, "TONE=C156.7")
        XCTAssertEqual(ch.serviceType, 3)
        XCTAssertTrue(conv.departments[0].channels[1].avoided)

        let trunk = doc.systems[1]
        XCTAssertTrue(trunk.isTrunk)
        XCTAssertEqual(trunk.record.systemType, "P25Standard")
        XCTAssertEqual(trunk.sites.first?.frequencies.first?.frequencyHz, 851_012_500)
        let tg = trunk.departments[0].channels[0]
        XCTAssertEqual(tg.tgid, "2101")
        XCTAssertEqual(tg.tgidAudioType, "ALL")
        XCTAssertEqual(tg.serviceType, 2)
        XCTAssertEqual(doc.maxId, 9)
    }

    func testRoundTripIsByteIdentical() {
        let (text, format) = TextFile.decode(Data(Self.sample.utf8))
        XCTAssertEqual(format.lineEnding, .crlf)
        let doc = FavoritesListDocument.parse(text, format: format)
        XCTAssertEqual(String(decoding: doc.serialized(), as: UTF8.self), Self.sample)
    }

    func testEditingPreservesOtherColumns() {
        var doc = FavoritesListDocument.parse(Self.sample)
        doc.systems[0].departments[0].channels[0].frequencyMHz = 155.1
        doc.systems[0].departments[0].channels[0].name = "Renamed"
        let line = doc.systems[0].departments[0].channels[0].line
        XCTAssertEqual(line, "C-Freq\tCFreqId=3\tCGroupId=2\tRenamed\tOff\t155100000\tNFM\tTONE=C156.7\t3\tOff\t2\t0\tOff\tAuto\tOff\tOn\tOff\tOff")
    }

    func testBuilderUsesTemplatesAndLinksParents() {
        let doc = FavoritesListDocument.parse(Self.sample)
        var templates: [String: HPERecord] = [:]
        for r in doc.records where templates[r.type] == nil { templates[r.type] = r }
        var b = HPEBuilder(nextId: doc.maxId + 1, templates: templates)

        let system = b.build(ImportConventional(name: "Test", groups: [
            ImportGroup(name: "Grp", location: ImportLocation(latitude: 1, longitude: 2, rangeMiles: 3),
                        items: [ImportChannel(name: "Ch", frequencyHz: 460_100_000, modulation: "FM", audioOption: "NAC=293", serviceType: 2)]),
        ]))
        XCTAssertEqual(system.record.idValue("AgencyId"), 10)
        XCTAssertEqual(system.record.name, "Test")
        let group = system.departments[0].record
        XCTAssertEqual(group.idValue("CGroupId"), 11)
        XCTAssertEqual(group.idValue("AgencyId"), 10)
        XCTAssertEqual(group.latitude, "1.000000")
        let ch = system.departments[0].channels[0]
        XCTAssertEqual(ch.idValue("CFreqId"), 12)
        XCTAssertEqual(ch.idValue("CGroupId"), 11)
        XCTAssertEqual(ch.frequencyHz, 460_100_000)
        XCTAssertEqual(ch.audioOption, "NAC=293")
        XCTAssertEqual(ch.serviceType, 2)
        // Settings columns cloned from the template record.
        XCTAssertEqual(Array(ch.fields.suffix(9)), Array(templates["C-Freq"]!.fields.suffix(9)))

        let trunk = b.build(ImportTrunk(name: "T", type: "Motorola",
                                        sites: [ImportSite(name: "S", location: nil, frequencies: [(hz: 851_000_000, lcn: 1)])],
                                        groups: [ImportGroup(name: "G", items: [ImportTalkgroup(name: "TG", tgid: "100", audioType: "DIGITAL")])]))
        XCTAssertEqual(trunk.record.systemType, "Motorola")
        XCTAssertEqual(trunk.sites[0].record.idValue("TrunkId"), trunk.record.idValue("TrunkId"))
        XCTAssertEqual(trunk.sites[0].frequencies[0].idValue("SiteId"), trunk.sites[0].record.idValue("SiteId"))
        XCTAssertEqual(trunk.sites[0].frequencies[0].frequencyHz, 851_000_000)
        XCTAssertEqual(trunk.departments[0].channels[0].tgid, "100")
        XCTAssertEqual(trunk.departments[0].channels[0].tgidAudioType, "DIGITAL")
    }

    func testBuilderDefaultsWithoutTemplates() {
        var b = HPEBuilder(nextId: 1)
        let sys = b.conventionalSystem(name: "X")
        XCTAssertEqual(sys.line.components(separatedBy: "\t").prefix(3), ["Conventional", "AgencyId=1", "X"])
        let grp = b.department(name: "D", in: sys)
        XCTAssertEqual(grp.type, "C-Group")
        XCTAssertEqual(grp.idValue("AgencyId"), 1)
    }

    /// Scanner/Sentinel-written `.hpd` files leave the id columns blank.
    static let blankIdSample = [
        "TargetModel\tBCDx36HP",
        "FormatVersion\t1.00",
        "Trunk\t\t\tMPSCS\tOff\t\tP25Standard\tOff\tOff\tAuto\tIgnore\tSrch",
        "Site\t\t\tIngham County Simulcast\tOff\t42.598570\t-84.371000\t25.0\tAUTO",
        "T-Freq\t\t\t\tOff\t853962500\t0\tSrch",
        "T-Group\t\t\tEast Lansing\tOff\t0.000000\t0.000000\t0.0\tCircle\tOff",
        "TGID\t\t\t33ELMSU\tOff\t139\tALL\t2\t2\t0",
    ].joined(separator: "\r\n") + "\r\n"

    func testParsesBlankIdColumns() {
        let doc = FavoritesListDocument.parse(Self.blankIdSample)
        let trunk = doc.systems[0]
        XCTAssertEqual(trunk.record.name, "MPSCS")
        XCTAssertEqual(trunk.record.systemType, "P25Standard")
        XCTAssertEqual(trunk.sites[0].record.name, "Ingham County Simulcast")
        XCTAssertEqual(trunk.sites[0].record.latitude, "42.598570")
        XCTAssertEqual(trunk.sites[0].frequencies[0].frequencyHz, 853_962_500)
        XCTAssertEqual(trunk.departments[0].record.name, "East Lansing")
        let tg = trunk.departments[0].channels[0]
        XCTAssertEqual(tg.name, "33ELMSU")
        XCTAssertEqual(tg.tgid, "139")
        XCTAssertEqual(tg.serviceType, 2)
        XCTAssertEqual(String(decoding: doc.serialized(), as: UTF8.self), Self.blankIdSample)

        // New records cloned from blank-id templates keep blank ids (no extra columns).
        var templates: [String: HPERecord] = [:]
        for r in doc.records where templates[r.type] == nil { templates[r.type] = r }
        var b = HPEBuilder(nextId: 1, templates: templates)
        let tg2 = b.make(RecordType.tgid, parent: trunk.departments[0].record, values: [0: "New", 2: "200"])
        XCTAssertEqual(Array(tg2.fields.prefix(3)), ["", "", "New"])
        XCTAssertEqual(tg2.tgid, "200")
    }

    func testFListConfig() {
        let text = "TargetModel\tBCDx36HP\r\nFormatVersion\t1.00\r\nF-List\tPolice\tf_000001.hpe\tOff\tOn\r\nF-List\tFire\tf_000002.hpe\tOff\tOn\r\n"
        let cfg = FListConfig.parse(text)
        XCTAssertEqual(cfg.entries.map(\.listName), ["Police", "Fire"])
        XCTAssertEqual(cfg.entries.map(\.listFilename), ["f_000001.hpe", "f_000002.hpe"])
        XCTAssertEqual(String(decoding: cfg.serialized(), as: UTF8.self), text)
        let entry = FListConfig.makeEntry(name: "New", filename: "f_000003.hpe", template: cfg.entries[0])
        XCTAssertEqual(entry.line, "F-List\tNew\tf_000003.hpe\tOff\tOn")
        XCTAssertEqual(FavoritesFolder.nextFilename(existing: ["f_000001.hpe", "f_000002.hpe"]), "f_000003.hpe")
        XCTAssertEqual(FavoritesFolder.nextFilename(existing: ["f_000001.hpd", "f_000002.hpd"]), "f_000003.hpd")
        XCTAssertTrue(FListConfig.isListFilename("f_000008.hpd"))
    }
}

final class RadioReferenceTests: XCTestCase {
    func testTrunkCatalogImportsOnlyPickedItems() {
        let here = ImportLocation(latitude: 42.73, longitude: -84.55, rangeMiles: 20)
        func tg(_ id: Int, _ tgid: String, cat: Int) -> RRTalkgroupItem {
            RRTalkgroupItem(id: id, talkgroup: ImportTalkgroup(name: "TG\(tgid)", tgid: tgid), alpha: "", description: "",
                            categoryId: cat)
        }
        func site(_ id: Int, county: Int, lat: Double) -> RRSiteItem {
            RRSiteItem(id: id, site: ImportSite(name: "S\(id)", location: ImportLocation(latitude: lat, longitude: -84.55, rangeMiles: 10),
                                                frequencies: [(hz: 851_000_000, lcn: 0)]), countyId: county)
        }
        let catalog = RRTrunkCatalog(systemId: 1, name: "MPSCS", type: "P25Standard",
                                     sites: [site(10, county: 5, lat: 42.7), site(11, county: 9, lat: 42.9), site(12, county: 9, lat: 45.0)],
                                     categories: [RRTalkgroupCategory(id: 1, name: "Ingham"), RRTalkgroupCategory(id: 2, name: "Kent")],
                                     talkgroups: [tg(0, "100", cat: 1), tg(1, "101", cat: 1), tg(2, "200", cat: 2), tg(3, "999", cat: 7)])
        XCTAssertEqual(catalog.defaultSiteIDs(countyId: 5, near: here), [10])
        XCTAssertEqual(catalog.defaultSiteIDs(countyId: 0, near: here), [10, 11]) // within 30 mi
        let t = catalog.importTrunk(siteIDs: [10], talkgroupIDs: [1, 3])
        XCTAssertEqual(t.sites.map(\.name), ["S10"])
        XCTAssertEqual(t.groups.map(\.name), ["Ingham", "Other"])
        XCTAssertEqual(t.groups.flatMap(\.items).map(\.tgid), ["101", "999"])
    }

    func testImportMergesIntoExistingSystem() {
        let doc = FavoritesListDocument.parse(FavoritesTests.blankIdSample)
        var templates: [String: HPERecord] = [:]
        for r in doc.records where templates[r.type] == nil { templates[r.type] = r }
        var b = HPEBuilder(nextId: 1, templates: templates)
        let incoming = b.build(ImportTrunk(name: "mpscs", type: "P25Standard",
                                           sites: [ImportSite(name: "Ingham County Simulcast", location: nil, frequencies: [])],
                                           groups: [ImportGroup(name: "East Lansing", items: [
                                               ImportTalkgroup(name: "dup", tgid: "139"), ImportTalkgroup(name: "New", tgid: "140"),
                                           ]), ImportGroup(name: "Lansing", items: [ImportTalkgroup(name: "LPD", tgid: "200")])]))
        var system = doc.systems[0]
        XCTAssertTrue(system.isSameSystem(as: incoming))
        system.merge(incoming)
        XCTAssertEqual(system.sites.count, 1)
        XCTAssertEqual(system.departments.map(\.record.name), ["East Lansing", "Lansing"])
        XCTAssertEqual(system.departments[0].channels.map(\.tgid), ["139", "140"])
    }

    func testSOAPParsingResolvesHrefs() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/" xmlns:ns1="http://api.radioreference.com/soap2">
        <SOAP-ENV:Body><ns1:getCountyInfoResponse><return xsi:type="ns1:County">
          <countyName>Sacramento</countyName><lat>38.45</lat><lon>-121.34</lon><range>30</range>
          <cats SOAP-ENC:arrayType="ns1:Cat[1]">
            <item><cid>10</cid><cName>Fire</cName>
              <subcats><item href="#ref1"/></subcats></item>
          </cats>
          <trs><item><sid>1234</sid><sName>SRRCS</sName></item></trs>
        </return></ns1:getCountyInfoResponse>
        <multiRef id="ref1"><scid>99</scid><scName>Metro Fire</scName><lat>0</lat><lon>0</lon></multiRef>
        </SOAP-ENV:Body></SOAP-ENV:Envelope>
        """
        let tree = try XCTUnwrap(XMLTree.parse(Data(xml.utf8)))
        let ret = try XCTUnwrap(tree.first("return"))
        XCTAssertEqual(ret.string("countyName"), "Sacramento")
        let cats = ret.records(having: "cid", "cName")
        XCTAssertEqual(cats.count, 1)
        let subs = cats[0].records(having: "scid", "scName")
        XCTAssertEqual(subs.map { $0.int("scid") }, [99])
        XCTAssertEqual(ret.records(having: "sid", "sName").first?.string("sName"), "SRRCS")
    }

    func testEnvelopeEscapesCredentials() {
        let env = RRClient.envelope(method: "getCountyInfo", params: [.int("ctid", 5)],
                                    credentials: RRCredentials(username: "a&b", password: "<p>", appKey: "k"))
        XCTAssertTrue(env.contains("<ns1:getCountyInfo><ctid xsi:type=\"xsd:int\">5</ctid>"))
        XCTAssertTrue(env.contains("a&amp;b"))
        XCTAssertTrue(env.contains("&lt;p&gt;"))
    }

    func testToneMapping() {
        XCTAssertEqual(RRMapping.audioOption(fromTone: "156.7 PL"), "TONE=C156.7")
        XCTAssertEqual(RRMapping.audioOption(fromTone: "023 DPL"), "TONE=D023")
        XCTAssertEqual(RRMapping.audioOption(fromTone: "D023"), "TONE=D023")
        XCTAssertEqual(RRMapping.audioOption(fromTone: "NAC 293"), "NAC=293")
        XCTAssertEqual(RRMapping.audioOption(fromTone: "CSQ"), "")
        XCTAssertEqual(RRMapping.audioOption(fromTone: "DMR CC1"), "ColorCode=1")
        XCTAssertEqual(RRMapping.audioOption(fromTone: "RAN 3"), "RAN=3")
        XCTAssertEqual(RRMapping.audioOption(fromTone: ""), "")
    }

    func testModeAndTypeMapping() {
        XCTAssertEqual(RRMapping.modulation(fromModeName: "FMN"), "NFM")
        XCTAssertEqual(RRMapping.modulation(fromModeName: "AM"), "AM")
        XCTAssertEqual(RRMapping.modulation(fromModeName: "P25"), "AUTO")
        XCTAssertEqual(RRMapping.audioType(fromTalkgroupMode: "A"), "ANALOG")
        XCTAssertEqual(RRMapping.audioType(fromTalkgroupMode: "T"), "DIGITAL")
        XCTAssertEqual(RRMapping.encryption(fromTalkgroupMode: "DE"), .full)
        XCTAssertEqual(RRMapping.encryption(fromTalkgroupMode: "TE"), .full)
        XCTAssertEqual(RRMapping.encryption(fromTalkgroupMode: "De"), .partial)
        XCTAssertEqual(RRMapping.encryption(fromTalkgroupMode: "D"), .none)
        XCTAssertEqual(RRMapping.encryption(fromTalkgroupMode: "E"), .full)
        XCTAssertEqual(RRMapping.audioType(fromTalkgroupMode: "De"), "DIGITAL")
        XCTAssertEqual(RRMapping.trunkType(fromDescription: "Project 25 Phase II"), "P25Standard")
        XCTAssertEqual(RRMapping.trunkType(fromDescription: "Motorola Type II Smartnet"), "Motorola")
        XCTAssertEqual(RRMapping.trunkType(fromDescription: "EDACS Standard Network"), "Edacs")
        XCTAssertEqual(RRMapping.trunkType(fromDescription: "DMR Tier III"), "MotoTrbo")
        XCTAssertEqual(RRMapping.serviceType(fromTags: [999, 3]), 3)
        XCTAssertEqual(RRMapping.serviceType(fromTags: []), ServiceType.other)
    }

    // MARK: Backlog #3 — encryption and sort order

    /// Shaped exactly like the WSDL's `Talkgroup` / `TalkgroupCat` types (rpc/encoded arrays).
    /// Synthetic: no live MPSCS capture was available. `tgMode` deliberately carries no
    /// encryption flag so the test proves `enc` is what's used.
    static let talkgroupsResponse = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/" xmlns:ns1="http://api.radioreference.com/soap2">
    <SOAP-ENV:Body><ns1:getTrsTalkgroupsResponse><return SOAP-ENC:arrayType="ns1:Talkgroup[4]">
      <item><tgId>5003</tgId><tgDec>1203</tgDec><tgSubfleet/><tgLtr>false</tgLtr><tgSlot/><tgDescr>Sheriff Dispatch</tgDescr>
        <tgAlpha>KCSO Disp</tgAlpha><tgMode>D</tgMode><enc>0</enc><tags><item><tagId>2</tagId><tagDescr>Law Dispatch</tagDescr></item></tags>
        <tgCid>20</tgCid><tgSort>1</tgSort><tgDate>2024-01-01T00:00:00</tgDate></item>
      <item><tgId>5001</tgId><tgDec>1299</tgDec><tgDescr>Sheriff Tac</tgDescr><tgAlpha>KCSO Tac</tgAlpha><tgMode>D</tgMode><enc>2</enc>
        <tags><item><tagId>7</tagId></item></tags><tgCid>20</tgCid><tgSort>3</tgSort></item>
      <item><tgId>5002</tgId><tgDec>1250</tgDec><tgDescr>Sheriff Ops</tgDescr><tgAlpha>KCSO Ops</tgAlpha><tgMode>D</tgMode><enc>1</enc>
        <tags/><tgCid>20</tgCid><tgSort>2</tgSort></item>
      <item><tgId>4001</tgId><tgDec>1</tgDec><tgDescr>Statewide Interop</tgDescr><tgAlpha>SW IOP</tgAlpha><tgMode>T</tgMode><enc>0</enc>
        <tags/><tgCid>10</tgCid><tgSort>0</tgSort></item>
    </return></ns1:getTrsTalkgroupsResponse></SOAP-ENV:Body></SOAP-ENV:Envelope>
    """

    func testTalkgroupEncryptionComesFromEncField() throws {
        let tree = try XCTUnwrap(XMLTree.parse(Data(Self.talkgroupsResponse.utf8)))
        let tgs = tree.records(having: "tgDec").map(RRClient.talkgroup)
        XCTAssertEqual(tgs.map(\.decimal), [1203, 1299, 1250, 1])
        XCTAssertEqual(tgs.map(\.encryption), [.none, .full, .partial, .none])
        XCTAssertEqual(tgs.map(\.id), [5003, 5001, 5002, 4001])
        XCTAssertEqual(tgs.map(\.sort), [1, 3, 2, 0])
        XCTAssertEqual(tgs[0].tagIds, [2])
    }

    func testCatalogItemsAreSortedAndMarked() throws {
        let tree = try XCTUnwrap(XMLTree.parse(Data(Self.talkgroupsResponse.utf8)))
        let tgs = tree.records(having: "tgDec").map(RRClient.talkgroup)
        // Kent (sort 2) listed before Statewide (sort 1) by the API; RR order puts Statewide first.
        let cats = RRTrunkCatalog.sorted([RRTalkgroupCategory(id: 20, name: "Kent County", sort: 2),
                                          RRTalkgroupCategory(id: 10, name: "Statewide", sort: 1)])
        XCTAssertEqual(cats.map(\.id), [10, 20])
        let items = RRImporter.items(from: tgs, categories: cats)
        XCTAssertEqual(items.map(\.talkgroup.tgid), ["1", "1203", "1250", "1299"])
        XCTAssertEqual(items.map(\.id), [4001, 5003, 5002, 5001]) // stable RR ids, not positions
        let full = try XCTUnwrap(items.first { $0.talkgroup.tgid == "1299" })
        XCTAssertTrue(full.talkgroup.avoided)
        let partial = try XCTUnwrap(items.first { $0.talkgroup.tgid == "1250" })
        XCTAssertEqual(partial.encryption, .partial)
        XCTAssertFalse(partial.talkgroup.avoided)
    }

    func testSortFallsBackToTGIDWhenRRSortIsUnset() {
        func item(_ tgid: String) -> RRTalkgroupItem {
            RRTalkgroupItem(id: Int(tgid)!, talkgroup: ImportTalkgroup(name: tgid, tgid: tgid), alpha: "", description: "", categoryId: 1)
        }
        let sorted = RRTrunkCatalog.sorted([item("300"), item("20"), item("1000")], categories: [RRTalkgroupCategory(id: 1, name: "A")])
        XCTAssertEqual(sorted.map(\.talkgroup.tgid), ["20", "300", "1000"])
    }

    func testMissingEncFieldFallsBackToMode() throws {
        let xml = "<r><item><tgDec>5</tgDec><tgMode>De</tgMode></item><item><tgDec>6</tgDec><tgMode>DE</tgMode></item></r>"
        let tree = try XCTUnwrap(XMLTree.parse(Data(xml.utf8)))
        XCTAssertEqual(tree.records(having: "tgDec").map(RRClient.talkgroup).map(\.encryption), [.partial, .full])
    }
}

final class RRCredentialsTests: XCTestCase {
    func testSanitizedStripsPastedJunk() {
        let dirty = RRCredentials(username: " neil\n", password: "pa ss\u{0B}\r\n", appKey: "\u{200B}abc-123\t")
        let clean = dirty.sanitized
        XCTAssertEqual(clean.username, "neil")
        XCTAssertEqual(clean.password, "pa ss")
        XCTAssertEqual(clean.appKey, "abc-123")
        let xml = RRClient.envelope(method: "getCountryInfo", params: [], credentials: RRClient(credentials: dirty).credentials)
        XCTAssertFalse(xml.unicodeScalars.contains { $0.value == 0x0B })
    }
}
