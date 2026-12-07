import XCTest
@testable import ScannerKit

/// Captured from an SDS100 (firmware 1.23.x) while navigating its menu over USB serial.
final class MenuStatusTests: XCTestCase {
    static let mainMenu = "MSI,<XML>,\r<?xml version=\"1.0\" encoding=\"utf-8\"?>\r"
        + "<MSI Name=\"    --- M E N U ---    \" Index=\"4293037864\" MenuType=\"TypeSelect\" Value=\"Manage Favorites\" Selected=\"2\" >\r"
        + "  <MenuItem Name=\"Set Scan Selection\" Index=\"0\"  />\r"
        + "  <MenuItem Name=\"Manage Full Database\" Index=\"1\"  />\r"
        + "  <MenuItem Name=\"Manage Favorites\" Index=\"2\"  />\r"
        + "  <MenuItem Name=\"Close Call\" Index=\"7\"  />\r"
        + "  <MenuItem Name=\"Discovery\" Index=\"9\"  />\r"
        + "  <MenuItem Name=\"Settings\" Index=\"15\"  />\r"
        + "  <Footer No=\"1\" EOT=\"1\"/>\r</MSI>\r"

    func testParsesMenuAndSelection() throws {
        var framer = ResponseFramer()
        let messages = framer.feed(Data(Self.mainMenu.utf8))
        XCTAssertEqual(messages.count, 1)
        guard case let .menu(menu) = messages[0] else { return XCTFail("expected menu, got \(messages)") }
        XCTAssertEqual(menu.title, "Menu")
        XCTAssertEqual(menu.menuType, "TypeSelect")
        XCTAssertEqual(menu.items.map(\.name), ["Set Scan Selection", "Manage Full Database", "Manage Favorites",
                                                "Close Call", "Discovery", "Settings"])
        XCTAssertEqual(menu.selectedIndex, 2)
        XCTAssertEqual(menu.items.filter(menu.isSelected).map(\.name), ["Manage Favorites"])
    }

    func testSingleLineMenuAndChunkedFeed() {
        let oneLine = Self.mainMenu.replacingOccurrences(of: "\r", with: "") + "\rKEY,OK\r"
        var framer = ResponseFramer()
        var messages: [ScannerMessage] = []
        let bytes = Array(oneLine.utf8)
        var i = 0
        while i < bytes.count {
            let end = min(i + 5, bytes.count)
            messages += framer.feed(Data(bytes[i ..< end]))
            i = end
        }
        XCTAssertEqual(messages.count, 2)
        guard case .menu = messages[0], case let .response(cmd, _, _) = messages[1] else { return XCTFail("\(messages)") }
        XCTAssertEqual(cmd, "KEY")
    }

    /// The scanner reported "Analyze" (Index 8) as selected but left it out of the item list.
    func testSelectedItemMissingFromListIsInserted() throws {
        let xml = """
        <MSI Name="    --- M E N U ---    " MenuType="TypeSelect" Value="Analyze" Selected="8" >
          <MenuItem Name="Close Call" Index="7" /><MenuItem Name="Discovery" Index="9" />
        </MSI>
        """
        let menu = try XCTUnwrap(MenuStatus(xml: xml))
        XCTAssertEqual(menu.items.map(\.name), ["Close Call", "Analyze", "Discovery"])
        XCTAssertEqual(menu.items.filter(menu.isSelected).map(\.name), ["Analyze"])
    }

    func testTypeErrorScreenHasNoList() throws {
        var framer = ResponseFramer()
        let messages = framer.feed(Data("MSI,<XML>,\r<?xml version=\"1.0\" encoding=\"utf-8\"?>\r<MSI MenuType=\"TypeError\" >\r  <Footer No=\"1\" EOT=\"1\"/>\r</MSI>\r".utf8))
        guard case let .menu(menu) = messages.first else { return XCTFail("\(messages)") }
        XCTAssertEqual(menu.menuType, "TypeError")
        XCTAssertFalse(menu.isList)
    }

    func testMenuStatusPacketExposesTitle() throws {
        let xml = """
        <ScannerInfo Mode="Menu tree" V_Screen="menu_selection">
          <MenuSummary name="Trunking Discovery" index="4293054496" />
          <ViewDescription>
          </ViewDescription>
        </ScannerInfo>
        """
        let info = try XCTUnwrap(ScannerInfo(xml: xml))
        XCTAssertTrue(info.isInMenu)
        XCTAssertEqual(info.menuTitle, "Trunking Discovery")
        XCTAssertFalse(info.isOnChannel)
    }

    func testDisplayTitle() {
        XCTAssertEqual(MenuStatus.displayTitle("    --- M E N U ---    "), "Menu")
        XCTAssertEqual(MenuStatus.displayTitle("  Set Delay "), "Set Delay")
    }

    /// "Select Lists to Monitor": each item carries On/Off, and the root Value is padded.
    func testItemValues() throws {
        let xml = """
        <MSI Name="Select Lists to Monitor" Index="4293074228" MenuType="TypeSelect" Value="Search with Scan    :Off" Selected="1" >
          <MenuItem Name="Full Database" Index="0" Value="Off" />
          <MenuItem Name="Search with Scan" Index="1" Value="Off" />
          <MenuItem Name="Kent County" Index="2" Value="On" />
          <Footer No="1" EOT="1"/>
        </MSI>
        """
        let menu = try XCTUnwrap(MenuStatus(xml: xml))
        XCTAssertEqual(menu.items.map(\.value), ["Off", "Off", "On"])
        XCTAssertEqual(menu.items.filter(menu.isSelected).map(\.name), ["Search with Scan"])
        XCTAssertFalse(menu.isInput)
        XCTAssertEqual(MenuStatus.itemName(fromValue: "Kent County       :On"), "Kent County")
        XCTAssertEqual(MenuStatus.itemName(fromValue: "12:30"), "12:30")
    }

    /// "Set Time" starts with Set Hour, a number entry screen.
    func testInputScreen() throws {
        var framer = ResponseFramer()
        let raw = "MSI,<XML>,\r<?xml version=\"1.0\" encoding=\"utf-8\"?>\r<MSI Name=\"Set Hour\" Index=\"4293035956\" MenuType=\"TypeInput\" Value=\"14\" >\r"
            + "  <MenuInput MaxLength=\"2\" AddedInformation=\"   (0 - 23)\" EnableKeys=\"0123456789\" />\r  <Footer No=\"1\" EOT=\"1\"/>\r</MSI>\r"
        guard case let .menu(menu) = framer.feed(Data(raw.utf8)).first else { return XCTFail() }
        XCTAssertTrue(menu.isInput)
        XCTAssertFalse(menu.isList)
        XCTAssertEqual(menu.title, "Set Hour")
        XCTAssertEqual(menu.value, "14")
        XCTAssertEqual(menu.input, MenuStatus.Input(maxLength: 2, hint: "(0 - 23)", enabledKeys: "0123456789"))
    }
    /// "Favorites Quick Key" (Set Quick Key Status): 100 keys sent as six MSI documents,
    /// Footer No 1…6 with EOT="1" on the last. They must come out as one menu, not six.
    static func quickKeyParts() -> String {
        let header = "MSI,<XML>,\r<?xml version=\"1.0\" encoding=\"utf-8\"?>\r"
            + "<MSI Name=\"Set Quick Key Status\" Index=\"4293073888\" MenuType=\"TypeSelect\" Value=\"00:--------         :---\" Selected=\"0\" >\r"
        let names = [1: "Kent County", 5: "New Kent", 6: "East Lansing"]
        let values = [1: "On", 5: "Off", 6: "Off"]
        var out = ""
        let parts = stride(from: 0, to: 100, by: 19).map { $0 ..< min($0 + 19, 100) }
        for (n, range) in parts.enumerated() {
            out += header
            for i in range {
                let label = String(format: "%02d:%@", i, names[i] ?? "--------")
                out += "  <MenuItem Name=\"\(label)\" Index=\"\(i)\" Value=\"\(values[i] ?? "---")\" />\r"
            }
            out += "  <Footer No=\"\(n + 1)\" EOT=\"\(n == parts.count - 1 ? 1 : 0)\"/>\r</MSI>\r"
        }
        return out
    }

    func testMultiPartMenuIsMerged() throws {
        var framer = ResponseFramer()
        let messages = framer.feed(Data((Self.quickKeyParts() + "KEY,OK\r").utf8))
        XCTAssertEqual(messages.count, 2, "one merged menu, then the KEY reply")
        guard case let .menu(menu) = messages.first else { return XCTFail("\(messages)") }
        XCTAssertEqual(menu.items.count, 100)
        XCTAssertEqual(menu.items.map(\.index), Array(0 ..< 100))
        XCTAssertEqual(menu.items.filter(menu.isSelected).map(\.name), ["00:--------"])
        XCTAssertEqual(menu.items[1].name, "01:Kent County")
        XCTAssertEqual(menu.items[1].value, "On")
        XCTAssertTrue(menu.isLastPart)

        // A second request gives the same single, complete menu (no leftovers from the first).
        guard case let .menu(again) = framer.feed(Data(Self.quickKeyParts().utf8)).first else { return XCTFail() }
        XCTAssertEqual(again, menu)
    }

    /// If the first part is lost (e.g. garbled by a status push), what did arrive is still
    /// shown once, and the next full reply replaces it.
    func testMultiPartWithMissingFirstPart() throws {
        let full = Self.quickKeyParts()
        let secondStart = full.range(of: "MSI,<XML>", range: full.index(after: full.startIndex) ..< full.endIndex)!
        var framer = ResponseFramer()
        let messages = framer.feed(Data(String(full[secondStart.lowerBound...]).utf8))
        XCTAssertEqual(messages.count, 1)
        guard case let .menu(menu) = messages.first else { return XCTFail() }
        XCTAssertEqual(menu.items.first?.index, 0, "selected item restored from Value")
        XCTAssertEqual(menu.items.count, 100 - 19 + 1)
        guard case let .menu(next) = framer.feed(Data(full.utf8)).first else { return XCTFail() }
        XCTAssertEqual(next.items.count, 100)
    }

    /// ID Search state from the display, as the SDS100 showed it after Func, E/Yes.
    func testIDSearchFromDisplay() throws {
        func info(_ text: String) throws -> ScannerInfo {
            try XCTUnwrap(ScannerInfo(xml: """
            <ScannerInfo Mode="Trunk Scan" V_Screen="trunk_scan">
              <System Name="MPSCS" SystemType="P25 Trunk" />
              <ViewDescription><InfoArea1 Text="\(text)" /></ViewDescription>
            </ScannerInfo>
            """))
        }
        XCTAssertEqual(try info("ID Scanning...").idSearch, false)
        XCTAssertEqual(try info("ID Searching...").idSearch, true)
        XCTAssertEqual(try info("Michigan's Public Safety Communications System (MPSCS)&#13;ID Search On").idSearch, true)
        XCTAssertEqual(try info("MPSCS&#13;ID Search Off").idSearch, false)
        XCTAssertNil(try info("Fire East").idSearch)
        XCTAssertTrue(try info("x").isTrunked)
    }

    /// ID Search on a talkgroup outside favorites: the scanner gives the TGID as its name and
    /// "Unknown" as its department. Neither is a real name, so RadioReference's can be used.
    func testUnnamedTalkgroupInIDSearch() throws {
        func info(_ name: String, dept: String = "Unknown") throws -> ScannerInfo {
            try XCTUnwrap(ScannerInfo(xml: """
            <ScannerInfo Mode="Trunk Scan" V_Screen="trunk_scan">
              <System Name="MPSCS" SystemType="P25 Trunk" />
              <Department Name="\(dept)" />
              <TGID Name="\(name)" TGID="TGID:11801" />
            </ScannerInfo>
            """))
        }
        let unnamed = try info("TGID:11801")
        XCTAssertTrue(unnamed.isUnnamedTalkgroup)
        XCTAssertNil(unnamed.channelName)
        XCTAssertNil(unnamed.departmentName)
        XCTAssertEqual(unnamed.tgid, "TGID:11801")
        XCTAssertTrue(unnamed.isOnChannel)
        XCTAssertNil(try info("11801").channelName)

        let named = try info("Fire West", dept: "Kent County (41) Fire Operations")
        XCTAssertFalse(named.isUnnamedTalkgroup)
        XCTAssertEqual(named.channelName, "Fire West")
        XCTAssertEqual(named.departmentName, "Kent County (41) Fire Operations")
        XCTAssertEqual(try info("Fire West").departmentName, "Unknown", "only dropped for unnamed talkgroups")
        XCTAssertFalse(ScannerInfo.isTalkgroupLabel("TGID:11802", tgid: "TGID:11801"))
        XCTAssertTrue(ScannerInfo.isTalkgroupLabel("TGID 11801", tgid: "TGID:011801"))
    }
}
