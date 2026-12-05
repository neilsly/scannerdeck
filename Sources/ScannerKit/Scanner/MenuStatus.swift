import Foundation

/// The scanner's current menu screen, from the `MSI` (menu status info) remote command.
///
/// While the scanner is in its menu, `GSI`/`PSI` status only carries the menu's title
/// (`<MenuSummary>`); the items and the selection come from `MSI`:
///
///     <MSI Name="Discovery" Index="4293056564" MenuType="TypeSelect" Value="Trunking Discovery" Selected="0">
///       <MenuItem Name="Trunking Discovery" Index="0" />
///       <MenuItem Name="Conventional Discovery" Index="1" />
///       <Footer No="1" EOT="1"/>
///     </MSI>
///
/// Screens that aren't a list (e.g. "Analyze") answer `<MSI MenuType="TypeError">`.
public struct MenuStatus: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public var name: String
        public var index: Int
        public var id: Int { index }

        public init(name: String, index: Int) {
            self.name = name
            self.index = index
        }
    }

    /// Raw menu title, e.g. `"    --- M E N U ---    "`.
    public var name: String
    /// `TypeSelect` for lists; `TypeError` when the screen isn't a menu list.
    public var menuType: String
    /// Name of the selected item (or the current value of a setting).
    public var value: String
    /// `Index` of the selected item, when given.
    public var selectedIndex: Int?
    /// Items in scanner order. The scanner can leave the selected item out of the list it
    /// sends (seen with "Analyze" in the main menu); `init(xml:)` adds it back from `value`.
    public var items: [Item]

    public init(name: String = "", menuType: String = "", value: String = "", selectedIndex: Int? = nil, items: [Item] = []) {
        self.name = name
        self.menuType = menuType
        self.value = value
        self.selectedIndex = selectedIndex
        self.items = items
    }

    public init?(xml: String) {
        guard let start = xml.range(of: "<MSI"), let end = xml.range(of: "</MSI>", options: .backwards),
              start.lowerBound < end.lowerBound
        else { return nil }
        let collector = MenuCollector()
        let parser = XMLParser(data: Data(xml[start.lowerBound ..< end.upperBound].utf8))
        parser.delegate = collector
        guard parser.parse(), let root = collector.root else { return nil }

        name = root["Name"] ?? ""
        menuType = root["MenuType"] ?? ""
        value = root["Value"] ?? ""
        selectedIndex = root["Selected"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        items = collector.items

        if let sel = selectedIndex, !items.contains(where: { $0.index == sel }), !value.isEmpty {
            let item = Item(name: value, index: sel)
            items.insert(item, at: items.firstIndex { $0.index > sel } ?? items.endIndex)
        }
    }

    /// Whether this screen is a list of choices (rather than `TypeError` / an empty screen).
    public var isList: Bool { !items.isEmpty }

    /// Title for display: trims padding and turns the spaced-out `- - - M E N U - - -`
    /// banner into "Menu".
    public var title: String { Self.displayTitle(name) }

    public static func displayTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let letters = trimmed.filter { $0.isLetter }
        if trimmed.contains("---"), letters.uppercased() == "MENU" { return "Menu" }
        return trimmed
    }

    public func isSelected(_ item: Item) -> Bool {
        if let selectedIndex { return item.index == selectedIndex }
        return item.name == value
    }
}

private final class MenuCollector: NSObject, XMLParserDelegate {
    var root: [String: String]?
    var items: [MenuStatus.Item] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:])
    {
        switch elementName {
        case "MSI":
            root = attributeDict
        case "MenuItem":
            let name = attributeDict["Name"] ?? ""
            let index = attributeDict["Index"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? items.count
            items.append(.init(name: name, index: index))
        default:
            break
        }
    }
}
