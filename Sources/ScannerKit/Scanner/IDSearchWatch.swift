import Foundation

/// Follows whether trunked systems are in ID Search (stop on every talkgroup) or ID Scan (only
/// favorites), from the scanner's status, and spots a system the user wants in ID Search going
/// back to ID Scan. Also confirms the Func, E/Yes toggle `ScannerController.setIDSearch` presses.
///
/// The scanner shows "ID Searching..." / "ID Scanning..." between calls and a
/// "<system> ID Search On/Off" popup right after a toggle; during a call it says neither.
/// ID Search is a setting of a system in a favorites list, so systems are keyed by both.
public struct IDSearchWatch: Equatable, Sendable {
    /// ID Scan must still be showing this long after it was first seen (with no ID Search in
    /// between) before it counts as lost, so a single stray reading can't raise a warning.
    public static let lostDelay: TimeInterval = 2
    /// While confirming a toggle, the popup counts once the key press is acknowledged (or after
    /// this long); the idle text only after `idleTextDelay`, since it still shows the old state
    /// until the popup replaces it.
    public static let popupDelay: TimeInterval = 1
    public static let idleTextDelay: TimeInterval = 1.5

    /// Systems (see `key`) the user wants in ID Search: seen in ID Search, or turned on in the app.
    public private(set) var wanted: Set<String>
    /// Name of the system that went back to ID Scan although it's wanted in ID Search.
    public private(set) var lost: String?
    /// `key` of the lost system.
    public private(set) var lostKey: String?
    /// ID Search state of the system being scanned, as last shown; nil when not known.
    public private(set) var current: Bool?
    private var currentKey: String?
    /// When ID Scan was first seen for a wanted system, by key (cleared by an ID Search reading).
    private var offSince: [String: Date] = [:]

    /// A toggle by `setIDSearch` is in progress: its readings don't change `wanted` or `lost`.
    public private(set) var toggling = false
    private var toggleKey: String?
    private var armedAt: Date?
    private var acknowledged = false
    /// The state the scanner showed after the last armed key press, once trustworthy.
    public private(set) var confirmation: Bool?

    public init(wanted: Set<String> = []) {
        self.wanted = wanted
    }

    public static func key(list: String?, system: String) -> String {
        guard let list, !list.isEmpty else { return system }
        return list + "\t" + system
    }

    public static func key(for info: ScannerInfo) -> String? {
        info.systemName.map { key(list: info.favoritesListName, system: $0) }
    }

    public enum Change: Equatable {
        case none
        /// The system (by name) went back to ID Scan.
        case lost(String)
    }

    /// Takes one status update.
    public mutating func observe(_ info: ScannerInfo, now: Date = Date()) -> Change {
        guard !info.isInMenu, let system = info.systemName else { return .none }
        let key = Self.key(list: info.favoritesListName, system: system)
        if key != currentKey {
            currentKey = key
            current = nil
        }
        if toggling, key == toggleKey, let armedAt {
            let elapsed = now.timeIntervalSince(armedAt)
            if let popup = info.idSearchPopup {
                if acknowledged || elapsed >= Self.popupDelay { confirmation = popup }
            } else if let idle = info.idSearch, elapsed >= Self.idleTextDelay {
                confirmation = idle
            }
        }
        guard let on = info.idSearch else { return .none }
        current = on
        guard !toggling else { return .none }
        if on {
            offSince[key] = nil
            wanted.insert(key)
            if lostKey == key { clearLost() }
            return .none
        }
        guard wanted.contains(key), lostKey != key else { return .none }
        guard let since = offSince[key] else {
            offSince[key] = now
            return .none
        }
        guard now.timeIntervalSince(since) >= Self.lostDelay else { return .none }
        offSince[key] = nil
        lost = system
        lostKey = key
        return .lost(system)
    }

    /// The user meant to leave ID Search off (the lost system, else the one on screen).
    public mutating func keepOff(current info: ScannerInfo?) {
        if let key = lostKey ?? info.flatMap(Self.key(for:)) {
            wanted.remove(key)
            offSince[key] = nil
        }
        clearLost()
    }

    /// The app turned ID Search on or off for `key` (or found it already so).
    public mutating func settled(_ on: Bool, key: String) {
        if on { wanted.insert(key) } else { wanted.remove(key) }
        offSince[key] = nil
        if lostKey == key { clearLost() }
    }

    /// The link to the scanner closed: what it shows is no longer known.
    public mutating func disconnected() {
        current = nil
        currentKey = nil
        offSince = [:]
    }

    // MARK: Toggle confirmation

    /// `key`: the system being toggled; readings from other systems don't confirm anything.
    public mutating func beginToggle(key: String) {
        toggling = true
        toggleKey = key
        armedAt = nil
        confirmation = nil
    }

    /// Call just before sending the key press whose result should be confirmed.
    public mutating func arm(at date: Date = Date()) {
        armedAt = date
        acknowledged = false
        confirmation = nil
        current = nil
    }

    /// The scanner answered a `KEY` command: status after this shows the press's effect.
    public mutating func keyAcknowledged() {
        if armedAt != nil { acknowledged = true }
    }

    public mutating func endToggle() {
        toggling = false
        toggleKey = nil
        armedAt = nil
        acknowledged = false
        confirmation = nil
    }

    private mutating func clearLost() {
        lost = nil
        lostKey = nil
    }
}
