import Foundation
import ScannerKit

// JSON shapes of the web API (docs/WEB_PLAN.md §2). Optional fields are omitted when nil.

// MARK: Session

struct SessionDTO: Encodable {
    var authenticated: Bool
    var authRequired: Bool
    var scope: String
    var appVersion: String
}

// MARK: Live status

struct LiveStatusDTO: Encodable {
    struct Connection: Encodable {
        var state: String
        var port: String?
        var ports: [String]
        var model: String
        var firmware: String
        var lastUpdate: Date?
        var usbSwitch: String
        var massStorageUntil: Date?
        var canSwitchToMassStorage: Bool
        var canSwitchToSerial: Bool
    }

    struct Range: Encodable { var min: Int; var max: Int }
    struct Ranges: Encodable { var volume: Range; var squelch: Range }

    var serverTime: Date
    var connection: Connection
    var ranges: Ranges
    var scanner: ScannerStatusDTO?
    var lastError: String?
    /// A trunked system that went back from ID Search to ID Scan on its own (see the Mac app).
    var idSearchLost: String?

    @MainActor
    init(_ s: ScannerController) {
        serverTime = Date()
        let state: String
        switch s.state {
        case .disconnected: state = "disconnected"
        case .connecting: state = "connecting"
        case .connected: state = "connected"
        }
        let usb: String
        switch s.usbSwitch {
        case .none: usb = "none"
        case .toMassStorage: usb = "toMassStorage"
        case .toSerial: usb = "toSerial"
        }
        connection = Connection(state: state, port: s.selectedPort, ports: s.availablePorts, model: s.model,
                                firmware: s.firmware, lastUpdate: s.lastUpdate, usbSwitch: usb,
                                massStorageUntil: s.massStorageUntil, canSwitchToMassStorage: s.canSwitchToMassStorage,
                                canSwitchToSerial: s.canSwitchToSerial)
        ranges = Ranges(volume: Range(min: s.volumeRange.lowerBound, max: s.volumeRange.upperBound),
                        squelch: Range(min: s.squelchRange.lowerBound, max: s.squelchRange.upperBound))
        scanner = s.info.map { ScannerStatusDTO($0, menu: s.menu, rrName: s.liveRRName) }
        idSearchLost = s.idSearchLost
        lastError = s.lastError
    }
}

struct ScannerStatusDTO: Encodable {
    struct Flags: Encodable {
        var att: Bool
        var rec: Bool
        var mute: Bool
        var p25: String?
    }

    var mode: String
    var screen: String
    var favoritesList: String?
    var system: String?
    var systemType: String?
    var department: String?
    var site: String?
    var channel: String?
    /// `channel` (and `department` if the scanner had none) come from RadioReference.
    var nameFromRR: Bool
    var frequency: String?
    var tgid: String?
    var unitID: String?
    var rssi: String?
    var signal: Int
    var volume: Int?
    var squelch: Int?
    var hold: Bool
    var onChannel: Bool
    var usbModePrompt: Bool
    var flags: Flags
    var displayText: [String]
    /// Present only while the scanner is in its menu (`inMenu`).
    var inMenu: Bool
    var menu: MenuDTO?

    init(_ info: ScannerInfo, menu: MenuStatus? = nil, rrName: RRTalkgroupNames.Entry? = nil) {
        mode = info.mode
        screen = info.screen
        favoritesList = info.favoritesListName
        system = info.systemName
        systemType = info.systemType
        department = info.departmentName ?? rrName?.description
        site = info.siteName
        channel = info.channelName ?? rrName?.name
        nameFromRR = info.channelName == nil && rrName != nil
        frequency = info.frequency
        tgid = info.tgid
        unitID = info.unitID
        rssi = info.rssi
        signal = min(max(info.signal, 0), 5)
        volume = info.volume
        squelch = info.squelch
        hold = info.isHold
        onChannel = info.isOnChannel
        usbModePrompt = info.isUSBModePrompt
        let p25 = info.property("P25Status")
        flags = Flags(att: info.property("Att") == "On", rec: info.property("Rec") == "On",
                      mute: info.property("Mute") == "Mute", p25: p25 == "None" ? nil : p25)
        displayText = info.displayText
        inMenu = info.isInMenu
        self.menu = info.isInMenu ? MenuDTO(title: menu?.title.isEmpty == false ? menu!.title : (info.menuTitle ?? "Menu"),
                                            status: menu) : nil
    }
}

/// The scanner's menu screen. `loaded` is false until the scanner has answered `MSI`;
/// `items` is empty for screens that aren't a list.
struct MenuDTO: Encodable {
    struct Item: Encodable {
        var name: String
        var index: Int
        var selected: Bool
        /// The item's own setting, e.g. "On"/"Off".
        var value: String?
    }

    /// Number entry screens (Set Hour, Set Year…).
    struct Input: Encodable {
        var maxLength: Int?
        var hint: String?
        var keys: String
    }

    var title: String
    var loaded: Bool
    var menuType: String?
    var value: String?
    var items: [Item]
    var input: Input?

    init(title: String, status: MenuStatus?) {
        self.title = title
        loaded = status != nil
        menuType = status?.menuType
        value = status.map(\.value).flatMap { $0.isEmpty ? nil : $0 }
        items = status.map { m in m.items.map { Item(name: $0.name, index: $0.index, selected: m.isSelected($0), value: $0.value) } } ?? []
        input = status.flatMap { m in
            guard m.isInput else { return nil }
            let keys = m.input?.enabledKeys ?? ""
            return Input(maxLength: m.input?.maxLength, hint: m.input?.hint.isEmpty == false ? m.input?.hint : nil,
                         keys: keys.isEmpty ? "0123456789" : keys)
        }
    }
}

// MARK: Hits

struct HitDTO: Encodable {
    var id: String
    var start: Date
    var end: Date
    var durationSeconds: Double
    var system: String
    var department: String
    var channel: String
    var frequency: String
    var tgid: String
    var unitID: String
    var site: String
    /// `/clips/<id>.wav` when the call was recorded from the live audio input.
    var clipURL: String?
    /// Channel/department came from RadioReference (the talkgroup isn't in favorites).
    var nameFromRR: Bool
    /// What was said, from the clip's on-device transcript; absent until transcribed.
    var transcript: String?

    init(_ h: HitRecord, clips: ClipCatalog? = nil) {
        nameFromRR = h.nameFromRR
        transcript = h.transcript
        if let clip = h.clip, let clips {
            let id = clips.id(for: clip)
            if clips.url(for: id) != nil { clipURL = "/clips/\(id).wav" }
        }
        id = h.id.uuidString
        start = h.start
        end = h.end
        durationSeconds = (max(0, h.duration) * 1000).rounded() / 1000
        system = h.system
        department = h.department
        channel = h.channel
        frequency = h.frequency
        tgid = h.tgid
        unitID = h.unitID
        site = h.site
    }
}

struct HitListDTO: Encodable {
    var total: Int
    var matched: Int
    var hits: [HitDTO]
}

struct HitEventDTO: Encodable {
    var op: String
    var hit: HitDTO
}

// MARK: Console

struct ConsoleLineDTO: Encodable {
    var seq: Int
    var time: Date
    var direction: String
    var text: String

    init(_ l: ConsoleLine) {
        seq = l.seq
        time = l.date
        switch l.direction {
        case .sent: direction = "sent"
        case .received: direction = "received"
        case .info: direction = "info"
        }
        text = l.text
    }
}

struct ConsoleDTO: Encodable {
    var lines: [ConsoleLineDTO]
    var lastSeq: Int
    var showStatusPackets: Bool
}

struct ConsoleEventDTO: Encodable {
    var lines: [ConsoleLineDTO]
}

struct EmptyDTO: Encodable {}

// MARK: Activity

struct ActivityOverviewDTO: Encodable {
    struct RRRef: Encodable { var systemId: Int; var name: String }
    struct Site: Encodable { var name: String; var calls: Int; var loggedSince: Date? }
    struct System: Encodable {
        var name: String
        var rr: RRRef?
        var rrProblem: String?
        var sites: [Site]
    }

    var recording: Bool
    var busy: String?
    var systems: [System]

    @MainActor
    init(_ a: ActivityStore) {
        recording = a.recording
        busy = a.busy
        // One pass over the history: calls and first call per system/site.
        var counts: [String: [String: (calls: Int, since: Date)]] = [:]
        for c in a.calls where !c.system.isEmpty {
            if let existing = counts[c.system]?[c.site] {
                counts[c.system]![c.site] = (existing.calls + 1, existing.since)
            } else {
                counts[c.system, default: [:]][c.site] = (1, c.start)
            }
        }
        systems = counts.keys.sorted().map { name in
            let sites = (counts[name] ?? [:]).sorted { $0.key < $1.key }
                .map { Site(name: $0.key, calls: $0.value.calls, loggedSince: $0.value.since) }
            return System(name: name, rr: a.catalog(for: name).map { RRRef(systemId: $0.systemId, name: $0.name) },
                          rrProblem: a.matchProblems[name], sites: sites)
        }
    }
}

struct TalkgroupRowDTO: Encodable {
    var tgid: String
    var name: String
    var nameSource: String
    var category: String
    var encryption: String
    var encryptionSource: String
    var pattern: String
    var patternExplanation: String
    var calls: Int
    var airtimeSeconds: Double
    var firstHeard: Date
    var lastHeard: Date
    var distinctDays: Int
    var unitCount: Int
    var hourCounts: [Int]
    var busiestHours: String?
    var clipCount: Int
    var inFavorites: Bool?

    init(_ r: TalkgroupRow, clipCount: Int) {
        let a = r.activity
        tgid = a.tgid
        name = r.name
        nameSource = r.rr != nil ? "radioreference" : (a.heardName.isEmpty ? "none" : "scanner")
        category = r.categoryName
        encryption = TalkgroupRowDTO.encryptionName(r.encryption)
        encryptionSource = r.rr != nil ? "radioreference" : (a.heardEncryption != nil ? "scanner" : "unknown")
        pattern = a.pattern.rawValue
        patternExplanation = a.pattern.explanation
        calls = a.calls
        airtimeSeconds = (a.airtime * 10).rounded() / 10
        firstHeard = a.firstHeard
        lastHeard = a.lastHeard
        distinctDays = a.distinctDays
        unitCount = a.unitIDs.count
        hourCounts = a.hourCounts.count == 24 ? a.hourCounts : Array((a.hourCounts + Array(repeating: 0, count: 24)).prefix(24))
        busiestHours = a.busiestHours
        self.clipCount = clipCount
        inFavorites = r.inFavorites
    }

    static func encryptionName(_ e: RREncryption) -> String {
        switch e {
        case .none: return "none"
        case .partial: return "partial"
        case .full: return "full"
        }
    }
}

struct TalkgroupListDTO: Encodable {
    var system: String
    var site: String
    var favoritesLoaded: Bool
    var talkgroups: [TalkgroupRowDTO]
}

// MARK: Discovery

struct DiscoveryRunDTO: Encodable {
    struct HourCount: Encodable { var hour: Date; var count: Int }

    var key: String
    var runName: String
    var system: String
    var site: String
    var systemType: String
    var start: Date?
    var end: Date?
    var calls: Int
    var talkgroups: Int
    var clearTalkgroups: Int
    var encryptedTalkgroups: Int
    var partlyEncryptedTalkgroups: Int
    var clips: Int
    var callsPerHour: [HourCount]

    init(_ r: DiscoveryRun) {
        key = r.key
        runName = r.runName
        system = r.system
        site = r.site
        systemType = r.systemType
        start = r.start
        end = r.end
        calls = r.calls.count
        let tgs = r.talkgroups.count
        let encrypted = r.encryptedOnly.count
        talkgroups = tgs
        clearTalkgroups = tgs - encrypted
        encryptedTalkgroups = encrypted
        partlyEncryptedTalkgroups = r.partlyEncrypted.count
        clips = r.clips.values.reduce(0) { $0 + $1.count }
        callsPerHour = r.callsPerHour().map { HourCount(hour: $0.hour, count: $0.count) }
    }
}

struct DiscoveryStateDTO: Encodable {
    var cardMounted: Bool
    var busy: String?
    var conventionalRunCount: Int
    var lastError: String?
    var runs: [DiscoveryRunDTO]

    @MainActor
    init(_ a: ActivityStore) {
        cardMounted = !DiscoveryLog.mountedCardRoots().isEmpty
        busy = a.busy
        conventionalRunCount = a.conventionalRunCount
        lastError = a.errorMessage
        runs = a.pendingRuns.map(DiscoveryRunDTO.init)
    }
}

struct ImportResultDTO: Encodable {
    struct Place: Encodable { var system: String; var site: String }
    var imported: [String]
    var notFound: [String]
    var errors: [String]
    var lastImported: Place?
    var state: DiscoveryStateDTO
}

// MARK: Clips

struct ClipDTO: Encodable {
    var id: String
    var url: String
    var time: Date?
    var durationSeconds: Double?
    var run: String
    var sizeBytes: Int
    var mime: String
}

struct ClipListDTO: Encodable {
    var system: String
    var site: String
    var tgid: String
    var name: String
    var clips: [ClipDTO]
}

// MARK: Favorites

struct FavoritesDTO: Encodable {
    struct List: Encodable {
        var id: String
        var name: String
        var filename: String
        var systems: [FavSystemSummaryDTO]
    }

    var loaded: Bool
    var directory: String?
    var isDirty: Bool
    var lists: [List]

    @MainActor
    init(_ f: FavoritesStore) {
        loaded = f.directory != nil
        directory = f.directory?.path
        isDirty = f.isDirty
        lists = f.lists.map { l in
            List(id: l.id.uuidString, name: l.name, filename: l.filename,
                 systems: l.document.systems.map(FavSystemSummaryDTO.init))
        }
    }
}

struct FavoritesEventDTO: Encodable {
    var loaded: Bool
    var isDirty: Bool
    var directory: String?
}

struct FavSystemSummaryDTO: Encodable {
    var id: String
    var name: String
    var kind: String
    var systemType: String
    var avoided: Bool
    var siteCount: Int
    var departmentCount: Int
    var channelCount: Int

    init(_ s: FavSystem) {
        id = s.id.uuidString
        name = s.record.name
        kind = s.isTrunk ? "trunk" : "conventional"
        systemType = s.isTrunk ? s.record.systemType : "Conventional"
        avoided = s.record.avoided
        siteCount = s.sites.count
        departmentCount = s.departments.count
        channelCount = s.channelCount
    }
}

struct FavSystemDetailDTO: Encodable {
    struct Frequency: Encodable { var frequencyMHz: Double; var lcn: String }
    struct Site: Encodable {
        var id: String
        var name: String
        var avoided: Bool
        var latitude: String
        var longitude: String
        var rangeMiles: String
        var frequencies: [Frequency]
    }

    struct Channel: Encodable {
        var id: String
        var name: String
        var avoided: Bool
        var kind: String
        var tgid: String?
        var audioType: String?
        var frequencyMHz: Double?
        var modulation: String?
        var tone: String?
        var serviceType: Int
        var serviceTypeName: String
    }

    struct Department: Encodable {
        var id: String
        var name: String
        var avoided: Bool
        var channels: [Channel]
    }

    // FavSystemSummary fields
    var id: String
    var name: String
    var kind: String
    var systemType: String
    var avoided: Bool
    var siteCount: Int
    var departmentCount: Int
    var channelCount: Int
    // Detail
    var sites: [Site]
    var departments: [Department]

    init(_ s: FavSystem) {
        let summary = FavSystemSummaryDTO(s)
        id = summary.id
        name = summary.name
        kind = summary.kind
        systemType = summary.systemType
        avoided = summary.avoided
        siteCount = summary.siteCount
        departmentCount = summary.departmentCount
        channelCount = summary.channelCount
        sites = s.isTrunk ? s.sites.map { site in
            Site(id: site.id.uuidString, name: site.record.name, avoided: site.record.avoided,
                 latitude: site.record.latitude, longitude: site.record.longitude, rangeMiles: site.record.range,
                 frequencies: site.frequencies.map { Frequency(frequencyMHz: $0.frequencyMHz, lcn: $0.lcn) })
        } : []
        departments = s.departments.map { d in
            Department(id: d.id.uuidString, name: d.record.name, avoided: d.record.avoided,
                       channels: d.channels.map(Self.channel))
        }
    }

    private static func channel(_ r: HPERecord) -> Channel {
        func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }
        let isTG = r.type == RecordType.tgid
        return Channel(id: r.id.uuidString, name: r.name, avoided: r.avoided, kind: isTG ? "talkgroup" : "channel",
                       tgid: isTG ? r.tgid : nil, audioType: isTG ? nonEmpty(r.tgidAudioType) : nil,
                       frequencyMHz: isTG ? nil : r.frequencyMHz, modulation: isTG ? nil : nonEmpty(r.modulation),
                       tone: isTG ? nil : nonEmpty(r.audioOption),
                       serviceType: r.serviceType, serviceTypeName: ServiceType.name(for: r.serviceType))
    }
}

// MARK: Request bodies

struct SessionBody: Decodable { var code: String }
struct ConnectBody: Decodable { var port: String? }
struct KeyBody: Decodable { var key: String; var long: Bool? }
struct LevelBody: Decodable { var value: Int }
struct USBModeBody: Decodable { var mode: String }
struct CommandBody: Decodable { var command: String }
struct ConsoleOptionsBody: Decodable { var showStatusPackets: Bool }
struct IDSearchBody: Decodable { var enabled: Bool?; var lost: Bool?; var keepOff: Bool? }
struct RecordingBody: Decodable { var enabled: Bool }
struct ImportBody: Decodable { var keys: [String] }
