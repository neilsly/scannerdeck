import Foundation

/// Parsed `<ScannerInfo>` document returned by the `GSI` / `PSI` remote commands.
public struct ScannerInfo: Equatable, Sendable {
    public struct Element: Equatable, Sendable {
        public var name: String
        public var attributes: [String: String]
    }

    public var mode: String
    public var screen: String
    public var elements: [Element]
    /// Text lines found under `<ViewDescription>` (what is drawn on the LCD).
    public var displayText: [String]

    public init?(xml: String) {
        guard let start = xml.range(of: "<ScannerInfo"),
              let end = xml.range(of: "</ScannerInfo>", options: .backwards),
              start.lowerBound < end.lowerBound
        else { return nil }
        let fragment = String(xml[start.lowerBound ..< end.upperBound])

        let collector = ScannerInfoCollector()
        let parser = XMLParser(data: Data(fragment.utf8))
        parser.delegate = collector
        guard parser.parse(), let root = collector.elements.first, root.name == "ScannerInfo" else { return nil }

        mode = root.attributes["Mode"] ?? ""
        screen = root.attributes["V_Screen"] ?? ""
        elements = collector.elements
        displayText = collector.texts
    }

    public func attributes(of element: String) -> [String: String]? {
        elements.first { $0.name == element }?.attributes
    }

    public func value(_ element: String, _ key: String) -> String? {
        guard let v = attributes(of: element)?[key]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        return v
    }

    // MARK: Convenience accessors

    /// The scanner is showing "USB Cable Detected / Select USB mode" (Mass Storage = E, Serial Port = .).
    public var isUSBModePrompt: Bool {
        let popup = elements.filter { $0.name == "PopupScreen" }.flatMap { $0.attributes.values }
        return (popup + displayText).contains { $0.localizedCaseInsensitiveContains("Select USB mode") }
    }

    /// Whether the trunked system is in ID Search (stops on every talkgroup) rather than ID Scan
    /// (only programmed ones), from the display: "ID Searching..." / "ID Scanning..." while
    /// idle, or the "<system> ID Search On/Off" popup right after toggling. nil when the
    /// display doesn't say (e.g. on a call).
    public var idSearch: Bool? {
        let popup = elements.filter { $0.name == "PopupScreen" }.flatMap { $0.attributes.values }
        for text in (popup + displayText).reversed() {
            let t = text.lowercased()
            if t.contains("id search on") || t.contains("id searching") { return true }
            if t.contains("id search off") || t.contains("id scanning") { return false }
        }
        return nil
    }

    /// Only the "<system> ID Search On/Off" popup the scanner shows right after Func, E/Yes
    /// (not the "ID Searching..." / "ID Scanning..." idle text, which lags behind a toggle).
    public var idSearchPopup: Bool? {
        let popup = elements.filter { $0.name == "PopupScreen" }.flatMap { $0.attributes.values }
        for text in (popup + displayText).reversed() {
            let t = text.lowercased()
            if t.contains("id search on") { return true }
            if t.contains("id search off") { return false }
        }
        return nil
    }

    public var isTrunked: Bool {
        mode.localizedCaseInsensitiveContains("trunk") || (systemType ?? "").localizedCaseInsensitiveContains("trunk")
    }

    public var favoritesListName: String? { value("MonitorList", "Name") }
    public var systemName: String? { value("System", "Name") }
    public var systemType: String? { value("System", "SystemType") }
    /// nil for the "Unknown" department the scanner shows with an unnamed talkgroup.
    public var departmentName: String? {
        guard let name = value("Department", "Name") else { return nil }
        return isUnnamedTalkgroup && name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Unknown") == .orderedSame
            ? nil : name
    }
    public var siteName: String? { value("Site", "Name") }

    public var channelName: String? {
        // "TGID ---" (no talkgroup yet, e.g. parked on a control channel) isn't a channel, and
        // neither is "TGID:11801", the "name" ID Search gives a talkgroup that isn't in favorites.
        (tgid != nil && !isUnnamedTalkgroup ? value("TGID", "Name") : nil) ?? value("ConvFrequency", "Name")
            ?? value("SrchFrequency", "Name") ?? value("CcHitsChannel", "Name") ?? value("WxChannel", "Name")
    }

    /// A talkgroup the scanner has no name for (ID Search outside favorites): its `Name` is
    /// just its ID, e.g. `<TGID Name="TGID:11801" TGID="TGID:11801">`.
    public var isUnnamedTalkgroup: Bool {
        guard let raw = tgid else { return false }
        guard let name = value("TGID", "Name")?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return true }
        return Self.isTalkgroupLabel(name, tgid: raw)
    }

    /// "TGID:11801", "TGID 11801", "11801" for TGID 11801.
    public static func isTalkgroupLabel(_ name: String, tgid: String) -> Bool {
        let n = name.uppercased().replacingOccurrences(of: "TGID", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: ":").union(.whitespaces))
        guard let id = Int(CallRecord.normalize(tgid: tgid)) else { return false }
        return Int(n) == id
    }

    public var frequency: String? {
        value("ConvFrequency", "Freq") ?? value("SrchFrequency", "Freq") ?? value("SiteFrequency", "Freq")
            ?? value("CcHitsChannel", "Freq") ?? value("WxChannel", "Freq")
    }

    /// The talkgroup ID, or nil when the scanner shows a placeholder such as `TGID:---`
    /// (it does that on a trunked site's control channel between calls).
    public var tgid: String? {
        guard let raw = value("TGID", "TGID"), CallRecord.isTalkgroupID(raw) else { return nil }
        return raw
    }
    public var unitID: String? { value("UnitID", "U_Id") ?? value("UnitID", "Name") }

    public func property(_ key: String) -> String? { value("Property", key) }
    public var signal: Int { Int(property("Sig") ?? "") ?? 0 }
    public var volume: Int? { property("VOL").flatMap(Int.init) }
    public var squelch: Int? { property("SQL").flatMap(Int.init) }
    public var rssi: String? { property("Rssi") }

    public var isHold: Bool {
        ["System", "Department", "Site", "TGID", "ConvFrequency", "SrchFrequency"]
            .contains { value($0, "Hold") == "On" }
    }

    /// Whether a channel (rather than a menu / search sweep) is currently shown.
    public var isOnChannel: Bool {
        (channelName != nil || tgid != nil) && !isInMenu
    }

    /// The scanner is showing its menu (`Mode="Menu tree"`). Status then only carries the
    /// menu's title; use the `MSI` command (`MenuStatus`) for the items.
    public var isInMenu: Bool { mode.localizedCaseInsensitiveContains("menu") }

    /// Title of the menu screen being shown, from `<MenuSummary name=…>`.
    public var menuTitle: String? {
        guard isInMenu, let raw = attributes(of: "MenuSummary")?["name"] else { return nil }
        let title = MenuStatus.displayTitle(raw)
        return title.isEmpty ? nil : title
    }
}

private final class ScannerInfoCollector: NSObject, XMLParserDelegate {
    var elements: [ScannerInfo.Element] = []
    var texts: [String] = []
    private var stack: [String] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:])
    {
        elements.append(.init(name: elementName, attributes: attributeDict))
        if stack.contains("ViewDescription"), let text = attributeDict["Text"] {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { texts.append(trimmed) }
        }
        stack.append(elementName)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }
}
