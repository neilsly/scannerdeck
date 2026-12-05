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
}
