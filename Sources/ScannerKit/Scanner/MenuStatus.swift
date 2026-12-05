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
/// Items can carry their own setting (`<MenuItem Name="Kent County" Index="2" Value="On" />`
/// in Select Lists to Monitor), and the root `Value` is then padded: `"Kent County   :On"`.
///
/// Number entry screens (Set Time, Set Date…) are `MenuType="TypeInput"`:
///
///     <MSI Name="Set Hour" MenuType="TypeInput" Value="14">
///       <MenuInput MaxLength="2" AddedInformation="   (0 - 23)" EnableKeys="0123456789" />
///     </MSI>
///
/// Digits typed with `KEY` replace the value as you type; E accepts and moves on (Set Hour →
/// Set Minute), Menu goes back without saving.
///
/// Screens that aren't a list (e.g. "Analyze") answer `<MSI MenuType="TypeError">`.
///
/// Long lists come in several documents, one after another, each with the same header and
/// its own slice of the items: `<Footer No="1" EOT="0"/>` … `<Footer No="6" EOT="1"/>` for the
/// 100 Favorites Quick Keys. `ResponseFramer` merges them with `appending(_:)`.
public struct MenuStatus: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public var name: String
        public var index: Int
        /// The item's own setting, e.g. "On"/"Off" (nil for plain menu entries).
        public var value: String?
        public var id: Int { index }

        public init(name: String, index: Int, value: String? = nil) {
            self.name = name
            self.index = index
            self.value = value
        }
    }

    /// Number / text entry details for `TypeInput` screens.
    public struct Input: Equatable, Sendable {
        public var maxLength: Int?
        /// Hint shown by the scanner, e.g. "(0 - 23)".
        public var hint: String
        /// Keys the scanner accepts on this screen, e.g. "0123456789".
        public var enabledKeys: String

        public init(maxLength: Int? = nil, hint: String = "", enabledKeys: String = "") {
            self.maxLength = maxLength
            self.hint = hint
            self.enabledKeys = enabledKeys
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
    /// Present on `TypeInput` screens.
    public var input: Input?
    /// Part number from `<Footer No=…>` (nil when there is no footer).
    public var part: Int?
    /// `<Footer EOT="1">`: this is the last (or only) part of the list.
    public var isLastPart: Bool

    public init(name: String = "", menuType: String = "", value: String = "", selectedIndex: Int? = nil,
                items: [Item] = [], input: Input? = nil, part: Int? = nil, isLastPart: Bool = true)
    {
        self.name = name
        self.menuType = menuType
        self.value = value
        self.selectedIndex = selectedIndex
        self.items = items
        self.input = input
        self.part = part
        self.isLastPart = isLastPart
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
        input = collector.input
        part = collector.footer?["No"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        isLastPart = collector.footer?["EOT"].map { $0.trimmingCharacters(in: .whitespaces) != "0" } ?? true

        // A part of a longer list only has a slice of the items; wait for the whole list.
        if isComplete { restoreSelectedItem() }
    }

    /// Whether this is a whole list rather than one part of several.
    public var isComplete: Bool { isLastPart && (part ?? 1) <= 1 }

    /// Adds the next part of a multi-part list (see the type's notes).
    public func appending(_ next: MenuStatus) -> MenuStatus {
        var merged = next
        let known = Set(items.map(\.index))
        merged.items = items + next.items.filter { !known.contains($0.index) }
        if merged.isLastPart { merged.restoreSelectedItem() }
        return merged
    }

    /// The scanner can report a selected item that isn't in the list; add it back from `value`.
    mutating func restoreSelectedItem() {
        guard let sel = selectedIndex, !items.contains(where: { $0.index == sel }), !value.isEmpty else { return }
        let item = Item(name: Self.itemName(fromValue: value), index: sel)
        items.insert(item, at: items.firstIndex { $0.index > sel } ?? items.endIndex)
    }

    /// Whether this screen is a list of choices (rather than `TypeError` / an empty screen).
    public var isList: Bool { !items.isEmpty }

    /// Whether this screen asks for a typed value (Set Hour, Set Year…).
    public var isInput: Bool { menuType == "TypeInput" || input != nil }

    /// `"Kent County   :On"` → `"Kent County"` (the root Value of a list with item settings).
    static func itemName(fromValue value: String) -> String {
        guard let colon = value.lastIndex(of: ":") else { return value }
        let head = value[..<colon]
        guard head.hasSuffix(" ") else { return value }
        return head.trimmingCharacters(in: .whitespaces)
    }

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
    var input: MenuStatus.Input?
    var footer: [String: String]?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:])
    {
        switch elementName {
        case "MSI":
            root = attributeDict
        case "MenuItem":
            let name = attributeDict["Name"] ?? ""
            let index = attributeDict["Index"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? items.count
            let value = attributeDict["Value"]?.trimmingCharacters(in: .whitespaces)
            items.append(.init(name: name, index: index, value: value?.isEmpty == true ? nil : value))
        case "MenuInput":
            input = MenuStatus.Input(
                maxLength: attributeDict["MaxLength"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) },
                hint: (attributeDict["AddedInformation"] ?? "").trimmingCharacters(in: .whitespaces),
                enabledKeys: attributeDict["EnableKeys"] ?? ""
            )
        case "Footer":
            footer = attributeDict
        default:
            break
        }
    }
}
