import AppKit
import Foundation
import ScannerKit
import UniformTypeIdentifiers

struct HitRecord: Identifiable, Hashable {
    let id = UUID()
    let start: Date
    var end: Date
    var system: String
    var department: String
    var channel: String
    var frequency: String
    var tgid: String
    var unitID: String
    var site: String
    /// Channel/department came from RadioReference (the scanner only gave a TGID).
    var nameFromRR = false
    /// The live recording of this transmission (`LIVE_….wav`), once its clip is finished.
    var clip: URL?
    /// When `clip`'s first sample was recorded, to find this hit's part of its transcript.
    var clipStart: Date?
    /// What was said, from the clip's on-device transcript (see `TranscriptionStore`).
    var transcript: String?

    var duration: TimeInterval { end.timeIntervalSince(start) }
}

struct ConsoleLine: Identifiable, Hashable {
    enum Direction { case sent, received, info }
    let id = UUID()
    /// Increases by one per line for the life of the app (not reset by clearing), so web
    /// clients can fetch new lines incrementally.
    let seq: Int
    let date = Date()
    let direction: Direction
    let text: String
}

@MainActor
final class ScannerController: ObservableObject {
    enum State: Equatable { case disconnected, connecting, connected }

    @Published var availablePorts: [String] = []
    @Published var selectedPort: String?
    @Published private(set) var state: State = .disconnected
    @Published private(set) var model = ""
    @Published private(set) var firmware = ""
    @Published private(set) var info: ScannerInfo?
    /// The menu screen (items + selection) while the scanner is in its menu; nil otherwise.
    @Published private(set) var menu: MenuStatus?
    /// ID Search (true) or ID Scan (false) for the trunked system, as last shown on the display.
    @Published private(set) var idSearch: Bool?
    /// The trunked system that went back to ID Scan although it was in ID Search: talkgroups
    /// outside favorites stop showing up. Cleared when it's back on or the user keeps it off.
    @Published private(set) var idSearchLost: String?
    /// Which trunked systems the user wants in ID Search (persisted), the lost one, and the
    /// confirmation of `setIDSearch`'s key presses. Publishes `idSearch` / `idSearchLost`.
    private var idSearchWatch = IDSearchWatch(wanted: Set(UserDefaults.standard.stringArray(forKey: "scanner.idSearchSystems") ?? [])) {
        didSet {
            if idSearchWatch.wanted != oldValue.wanted {
                UserDefaults.standard.set(idSearchWatch.wanted.sorted(), forKey: "scanner.idSearchSystems")
            }
            if idSearch != idSearchWatch.current { idSearch = idSearchWatch.current }
            if idSearchLost != idSearchWatch.lost { idSearchLost = idSearchWatch.lost }
        }
    }
    @Published private(set) var lastUpdate: Date?
    @Published var hits: [HitRecord] = []
    @Published private(set) var console: [ConsoleLine] = []
    @Published var lastError: String?
    @Published var showStatusPacketsInConsole = false

    @Published var pushIntervalMs: Int = UserDefaults.standard.object(forKey: "pushIntervalMs") as? Int ?? 500 {
        didSet { UserDefaults.standard.set(pushIntervalMs, forKey: "pushIntervalMs") }
    }

    /// Minutes the scanner stays in Mass Storage (SD card) mode before rebooting to serial.
    @Published var massStorageMinutes: Int = UserDefaults.standard.object(forKey: "massStorageMinutes") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(massStorageMinutes, forKey: "massStorageMinutes") }
    }

    enum USBSwitch: Equatable { case none, toMassStorage, toSerial }
    /// A USB mode switch that is in progress.
    @Published private(set) var usbSwitch: USBSwitch = .none
    /// When the scanner will reboot back to serial on its own (after `MSM`).
    @Published private(set) var massStorageUntil: Date?
    /// Set each time the scanner's SD card appears after a switch to Mass Storage mode.
    @Published private(set) var cardMountedAt: Date?

    private var link: ScannerLink?
    private var switchTimer: Timer?
    private var switchDeadline = Date.distantPast
    private var pollTimer: Timer?
    private var activeHitKey: String?
    /// Receives finished trunked calls for site activity discovery.
    weak var activity: ActivityStore?
    /// Called when the scanner starts scanning a trunked system (by name), so its
    /// RadioReference talkgroup names can be fetched ahead of ID Search hits.
    var onTrunkedSystemSeen: ((String) -> Void)?
    private var lastTrunkedSystem: (name: String, at: Date)?
    /// Records live audio of trunked calls (start/end of each hit). Also how the web layer can
    /// reach the audio store.
    weak var audio: AudioStore?
    private var watchdog: Timer?
    private var consoleSeq = 0
    /// Restarts push status if the scanner stops sending it while connected.
    private var stallTimer: Timer?
    private var stallRestarts = 0
    /// When the last `MSI` was sent (nil when none is outstanding).
    private var menuRequestedAt: Date?

    init() {
        refreshPorts()
    }

    var isConnected: Bool { state == .connected }

    func refreshPorts() {
        availablePorts = SerialPort.availablePorts()
        if selectedPort == nil || !availablePorts.contains(selectedPort ?? "") {
            selectedPort = availablePorts.first
        }
    }

    func connect() {
        guard let path = selectedPort else {
            lastError = "No scanner found. Connect the SDS100 by USB and choose \"Serial Port\" mode on the scanner."
            return
        }
        disconnect()
        lastUpdate = nil
        let link = ScannerLink(path: path)
        link.onMessages = { [weak self] in self?.handle($0) }
        link.onDisconnect = { [weak self] error in
            guard let self else { return }
            self.log(.info, "Disconnected\(error.map { ": \($0.localizedDescription)" } ?? "")")
            self.teardown()
        }
        do {
            state = .connecting
            try link.open()
            self.link = link
            log(.info, "Opened \(path)")
            send(ScannerCommand.model)
            send(ScannerCommand.firmware)
            send(ScannerCommand.status)
            send(ScannerCommand.push(intervalMs: pushIntervalMs))
            startWatchdog()
            startStallTimer()
        } catch {
            state = .disconnected
            lastError = error.localizedDescription
        }
    }

    func disconnect() {
        guard let link else { return }
        link.send(ScannerCommand.stopPush)
        link.close()
        log(.info, "Closed \(link.path)")
        teardown()
    }

    private func teardown() {
        link = nil
        pollTimer?.invalidate(); pollTimer = nil
        watchdog?.invalidate(); watchdog = nil
        stallTimer?.invalidate(); stallTimer = nil
        stallRestarts = 0
        menu = nil
        menuRequestedAt = nil
        idSearchWatch.disconnected()
        lastTrunkedSystem = nil
        state = .disconnected
        closeOpenHit() // must run before clearing the key, or the in-progress call is lost
        activeHitKey = nil
    }

    func send(_ command: String) {
        guard let link else { return }
        link.send(command)
        if showStatusPacketsInConsole || !(command == "GSI" || command.hasPrefix("PSI") || command == ScannerCommand.menuStatus) {
            log(.sent, command)
        }
    }

    func press(_ key: ScannerKey, long: Bool = false) {
        send(ScannerCommand.key(key, long ? .longPress : .press))
        // In the menu the selection can move without the status packet changing, so ask
        // for the menu again straight after the key is handled.
        if info?.isInMenu == true || key == .menu {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                MainActor.assumeIsolated { self?.requestMenu(force: true) }
            }
        }
    }

    /// Names hits that only have a TGID ("TGID 11806") once RadioReference names arrive.
    /// The open hit keeps its key, so it carries on as the same transmission.
    func applyTalkgroupNames() {
        guard let activity else { return }
        var changed = false
        var updated = hits
        for i in updated.indices where !updated[i].nameFromRR {
            let h = updated[i]
            guard CallRecord.isTalkgroupID(h.tgid), ScannerInfo.isTalkgroupLabel(h.channel, tgid: h.tgid),
                  let rr = activity.talkgroupName(system: h.system, tgid: h.tgid) else { continue }
            updated[i].channel = rr.name
            if updated[i].department.isEmpty || updated[i].department == "Unknown" {
                updated[i].department = rr.description
            }
            updated[i].nameFromRR = true
            changed = true
        }
        if changed { hits = updated }
    }

    /// The user meant to leave ID Search off: stop warning about it.
    func keepIDSearchOff() {
        idSearchWatch.keepOff(current: info)
    }

    enum IDSearchResult: Equatable { case done, alreadySet, notTrunked, notConnected, unconfirmed, busy, otherSystem }

    /// Turns ID Search back on for the system the warning is about. Func, E toggles the system
    /// on screen, so when the scanner is scanning several systems wait (up to 3 s) for it to
    /// show that one rather than toggle another.
    func turnLostIDSearchBackOn() async -> IDSearchResult {
        guard let key = idSearchWatch.lostKey else { return await setIDSearch(true) }
        for _ in 0 ..< 30 {
            guard isConnected else { return .notConnected }
            if let info, !info.isInMenu, IDSearchWatch.key(for: info) == key { return await setIDSearch(true) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return .otherSystem
    }

    /// Switches the trunked system being scanned to ID Search (stop on every talkgroup) or ID
    /// Scan. The scanner toggles it with Func then E/Yes and shows "<system> ID Search On/Off",
    /// so press, read the popup, and press again if it landed the wrong way.
    func setIDSearch(_ on: Bool) async -> IDSearchResult {
        guard isConnected else { return .notConnected }
        guard let info, info.isTrunked, !info.isInMenu, let key = IDSearchWatch.key(for: info) else { return .notTrunked }
        // Two toggles at once (the Mac app and a web page) would undo each other.
        guard !idSearchWatch.toggling else { return .busy }
        if idSearch == on { idSearchWatch.settled(on, key: key); return .alreadySet }
        idSearchWatch.beginToggle(key: key)
        defer { idSearchWatch.endToggle() }
        for _ in 0 ..< 2 {
            press(.function)
            try? await Task.sleep(for: .milliseconds(300))
            // Only what the scanner shows after this press counts: the display still says
            // "ID Scanning..." / "ID Searching..." (or an earlier popup) until it handles it.
            idSearchWatch.arm()
            press(.enter)
            for _ in 0 ..< 30 { // up to 3 s for the popup
                try? await Task.sleep(for: .milliseconds(100))
                if let s = idSearchWatch.confirmation {
                    if s == on {
                        idSearchWatch.settled(on, key: key)
                        log(.info, "ID Search \(on ? "on" : "off") for \(info.systemName ?? "the system")")
                        return .done
                    }
                    break
                }
            }
        }
        return .unconfirmed
    }

    /// Sends `MSI` unless one is already waiting for an answer (answers can be lost while
    /// the scanner is busy, so a request older than 2 s no longer counts).
    private func requestMenu(force: Bool = false) {
        guard link != nil, info?.isInMenu == true || force else { return }
        if !force, let at = menuRequestedAt, Date().timeIntervalSince(at) < 2 { return }
        menuRequestedAt = Date()
        send(ScannerCommand.menuStatus)
    }

    var volumeRange: ClosedRange<Int> { ScannerCommand.volumeRange(model: model) }
    var squelchRange: ClosedRange<Int> { ScannerCommand.squelchRange(model: model) }

    func setVolume(_ v: Int) { send(ScannerCommand.volume(v, model: model)) }
    func setSquelch(_ v: Int) { send(ScannerCommand.squelch(v, model: model)) }

    func restartPush() {
        guard isConnected else { return }
        pollTimer?.invalidate(); pollTimer = nil
        send(ScannerCommand.push(intervalMs: pushIntervalMs))
    }

    func clearConsole() { console.removeAll() }

    // MARK: USB mode switching

    /// Scanner SD card volumes currently mounted (scanner in Mass Storage mode or a card reader).
    var mountedCardVolumes: [URL] {
        FavoritesFolder.mountedCards().compactMap {
            try? $0.resourceValues(forKeys: [.volumeURLKey]).volume
        }
    }

    var canSwitchToMassStorage: Bool { isConnected && usbSwitch == .none }
    /// Disabled only while a switch is running or when already talking to the scanner over serial.
    var canSwitchToSerial: Bool {
        usbSwitch == .none && (!isConnected || info?.isUSBModePrompt == true)
    }

    /// Offers to save unsaved favorites, forgets the card, then switches to serial.
    func switchToSerial(favorites: FavoritesStore) {
        guard favorites.confirmLeavingCard() else { return }
        favorites.unloadCard()
        switchToSerial()
    }

    /// Reboots the scanner into Mass Storage mode so its SD card mounts on this Mac.
    func switchToMassStorage() {
        guard isConnected, let link else {
            lastError = "Connect to the scanner in Serial Port mode first."
            return
        }
        let seconds = min(max(massStorageMinutes * 60, ScannerCommand.massStorageSecondsRange.lowerBound),
                          ScannerCommand.massStorageSecondsRange.upperBound)
        if info?.isUSBModePrompt == true {
            send(ScannerCommand.chooseMassStorage)
            massStorageUntil = nil
        } else {
            link.send(ScannerCommand.stopPush)
            send(ScannerCommand.massStorage(seconds: seconds))
            massStorageUntil = Date().addingTimeInterval(TimeInterval(seconds))
        }
        log(.info, "Switching scanner to SD card (Mass Storage) mode…")
        beginSwitch(.toMassStorage, timeout: 60)
        // The scanner drops the serial port as it re-enumerates; let the command flush first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.usbSwitch == .toMassStorage, let link = self.link else { return }
            link.close()
            self.teardown()
        }
    }

    /// Ejects the scanner's SD card (ending Mass Storage mode) and reconnects over serial.
    func switchToSerial() {
        if isConnected, info?.isUSBModePrompt == true {
            send(ScannerCommand.chooseSerialPort)
            return
        }
        let volumes = mountedCardVolumes
        log(.info, volumes.isEmpty ? "Waiting for the scanner's serial port…" : "Ejecting SD card to return the scanner to Serial Port mode…")
        beginSwitch(.toSerial, timeout: 120)
        guard !volumes.isEmpty else { return }
        Task.detached {
            var failure: String?
            for volume in volumes {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) } catch {
                    failure = "Could not eject \(volume.lastPathComponent): \(error.localizedDescription)"
                }
            }
            await MainActor.run { [failure] in
                guard let failure else { return }
                self.lastError = failure + " Close any files open on the card and try again."
                self.endSwitch()
            }
        }
    }

    private func beginSwitch(_ kind: USBSwitch, timeout: TimeInterval) {
        usbSwitch = kind
        switchDeadline = Date().addingTimeInterval(timeout)
        switchTimer?.invalidate()
        switchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkSwitch() }
        }
    }

    private func endSwitch() {
        usbSwitch = .none
        switchTimer?.invalidate(); switchTimer = nil
    }

    private func checkSwitch() {
        switch usbSwitch {
        case .none:
            endSwitch()
        case .toMassStorage:
            if !mountedCardVolumes.isEmpty {
                log(.info, "Scanner SD card mounted")
                cardMountedAt = Date()
                endSwitch()
            } else if Date() > switchDeadline {
                lastError = "The scanner's SD card didn't appear. Check the scanner's screen; it may be asking you to choose Mass Storage."
                endSwitch()
            }
        case .toSerial:
            massStorageUntil = nil
            if isConnected, lastUpdate != nil {
                endSwitch()
                return
            }
            if state == .disconnected, mountedCardVolumes.isEmpty {
                refreshPorts()
                if selectedPort != nil { connect() }
            }
            if Date() > switchDeadline {
                lastError = "The scanner didn't come back in Serial Port mode. If it's showing \"Select USB mode\", press . (decimal) on the scanner."
                endSwitch()
            }
        }
    }

    // MARK: Incoming

    private func handle(_ messages: [ScannerMessage]) {
        for message in messages {
            switch message {
            case let .status(info, command):
                if state != .connected { state = .connected }
                if usbSwitch == .toSerial, info.isUSBModePrompt {
                    send(ScannerCommand.chooseSerialPort) // answer the boot-time USB prompt
                }
                self.info = info
                if case let .lost(system) = idSearchWatch.observe(info) {
                    log(.info, "ID Search switched off on \(system): only favorites will be heard")
                }
                // Again every 10 minutes on the same system, so a fetch that failed (offline,
                // no RadioReference login yet) or a table gone stale is retried.
                if info.isTrunked, let system = info.systemName,
                   system != lastTrunkedSystem?.name || Date().timeIntervalSince(lastTrunkedSystem?.at ?? .distantPast) > 600 {
                    lastTrunkedSystem = (system, Date())
                    onTrunkedSystemSeen?(system)
                }
                lastUpdate = Date()
                stallRestarts = 0
                updateHits(with: info)
                if info.isInMenu {
                    requestMenu()
                } else if menu != nil {
                    menu = nil
                }
                if showStatusPacketsInConsole { log(.received, "\(command) \(info.mode) – \(info.channelName ?? "")") }

            case let .menu(menu):
                if state != .connected { state = .connected }
                menuRequestedAt = nil
                // A late answer after leaving the menu would show a stale menu.
                self.menu = info?.isInMenu == true ? menu : nil
                if showStatusPacketsInConsole {
                    log(.received, "MSI \(menu.title.isEmpty ? menu.menuType : menu.title) – \(menu.value)")
                }

            case let .response(command, fields, raw):
                if state != .connected { state = .connected }
                switch command {
                case "MDL": model = fields.first ?? ""
                case "VER": firmware = fields.joined(separator: " ")
                case "PSI" where fields.first == "NG" || fields.first == "ERR":
                    startPolling() // older firmware: fall back to polling GSI
                case ScannerCommand.menuStatus:
                    menuRequestedAt = nil // MSI,ERR / NG: not available on this screen
                case "KEY":
                    if idSearchWatch.toggling { idSearchWatch.keyAcknowledged() }
                default: break
                }
                if command != "PSI" || showStatusPacketsInConsole { log(.received, raw) }
            }
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        log(.info, "Push mode unavailable – polling GSI every \(pushIntervalMs) ms")
        pollTimer = Timer.scheduledTimer(withTimeInterval: Double(pushIntervalMs) / 1000, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(ScannerCommand.status) }
        }
    }

    /// If status stops arriving while connected (seen after using the scanner's menu), ask
    /// for push status again; after two attempts that change nothing, poll with GSI instead.
    private func startStallTimer() {
        stallTimer?.invalidate()
        stallTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForStall() }
        }
    }

    private func checkForStall() {
        guard link != nil, state == .connected, usbSwitch == .none, pollTimer == nil,
              let last = lastUpdate else { return }
        let limit = max(5, Double(pushIntervalMs) / 1000 * 10)
        guard Date().timeIntervalSince(last) > limit else { return }
        stallRestarts += 1
        if stallRestarts > 2 {
            startPolling()
            return
        }
        log(.info, "No status from the scanner for \(Int(Date().timeIntervalSince(last))) s – restarting status updates")
        send(ScannerCommand.push(intervalMs: pushIntervalMs))
        send(ScannerCommand.status)
    }

    /// If no status arrives within 3s of connecting, fall back to polling.
    private func startWatchdog() {
        watchdog = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.link != nil else { return }
                if self.lastUpdate == nil { self.startPolling() }
            }
        }
    }

    /// RadioReference's name for the talkgroup on screen when the scanner has none (ID Search).
    var liveRRName: RRTalkgroupNames.Entry? {
        guard let info, info.channelName == nil, let tgid = info.tgid, let system = info.systemName else { return nil }
        return activity?.talkgroupName(system: system, tgid: tgid)
    }

    private func updateHits(with info: ScannerInfo) {
        // In ID Search, talkgroups that aren't in favorites have no name, only a TGID: name
        // them from the cached RadioReference table when possible.
        let rr = info.channelName == nil
            ? info.tgid.flatMap { tg in info.systemName.flatMap { activity?.talkgroupName(system: $0, tgid: tg) } }
            : nil
        let channel = info.channelName ?? rr.map(\.name) ?? info.tgid.map { "TGID \(CallRecord.normalize(tgid: $0))" }
        guard info.signal > 0, info.isOnChannel, let channel else {
            if activeHitKey != nil { closeOpenHit() }
            activeHitKey = nil
            return
        }
        // Trunked hits are identified by TGID, not by name: a RadioReference name can arrive
        // mid-call and mustn't split it into two hits.
        let key = [info.systemName, info.departmentName, info.tgid == nil ? channel : nil, info.tgid, info.frequency]
            .map { $0 ?? "" }.joined(separator: "|")
        let now = Date()
        if key == activeHitKey, let last = hits.indices.first {
            hits[last].end = now
            if let unit = info.unitID { hits[last].unitID = unit }
            return
        }
        if activeHitKey != nil { finishHit() }
        activeHitKey = key
        var hit = HitRecord(start: now, end: now,
                            system: info.systemName ?? "", department: info.departmentName ?? rr.map(\.description) ?? "",
                            channel: channel, frequency: info.frequency ?? "", tgid: info.tgid ?? "",
                            unitID: info.unitID ?? "", site: info.siteName ?? "")
        hit.nameFromRR = rr != nil
        hits.insert(hit, at: 0)
        if hits.count > 5000 { hits.removeLast(hits.count - 5000) }
        if CallRecord.isTalkgroupID(hit.tgid) { audio?.callStarted(hit) }
    }

    private func closeOpenHit() {
        if let first = hits.indices.first, activeHitKey != nil {
            hits[first].end = Date()
            finishHit()
        }
    }

    /// Passes the current (most recent) hit to the activity history if it's a trunked call.
    private func finishHit() {
        guard let hit = hits.first, CallRecord.isTalkgroupID(hit.tgid) else { return }
        audio?.callEnded(hit)
        // The history keeps what the scanner called the talkgroup: a RadioReference name would
        // pass for one the scanner gave (and stay if the system is matched to RR differently).
        let rr = hit.nameFromRR
        activity?.record(CallRecord(start: hit.start, end: hit.end, system: hit.system, site: hit.site,
                                    tgid: hit.tgid, name: rr ? "TGID \(CallRecord.normalize(tgid: hit.tgid))" : hit.channel,
                                    department: rr ? "" : hit.department,
                                    unitID: hit.unitID, frequency: hit.frequency))
    }

    /// Fills in `clip` on the hits a finished live recording covers (see `ClipHitMatcher`).
    func attachClip(_ clip: CallClipRecorder.FinishedClip) {
        for i in ClipHitMatcher.indices(for: clip, in: hits, system: \.system, tgid: \.tgid, start: \.start,
                                        end: \.end, hasClip: { $0.clip != nil }) {
            hits[i].clip = clip.url
            hits[i].clipStart = clip.start
        }
    }

    /// Clears `clip` on hits whose recording was deleted (by standardized path), so the Hit
    /// Log and the web don't offer a file that's gone.
    func detachClips(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        var updated = hits
        var changed = false
        for i in updated.indices {
            if let clip = updated[i].clip, paths.contains(clip.standardizedFileURL.path) {
                updated[i].clip = nil
                updated[i].clipStart = nil
                updated[i].transcript = nil
                changed = true
            }
        }
        if changed { hits = updated }
    }

    /// Sets `transcript` on the hits recorded in `clip`. Back-to-back transmissions on one
    /// talkgroup share a clip, so each hit gets only the words spoken during it.
    func attachTranscript(_ t: ClipTranscript, clip: URL) {
        let idx = hits.indices.filter { hits[$0].clip == clip }
        guard !idx.isEmpty else { return }
        // Hits from before the clip start was kept: the earliest hit minus the default pre-roll.
        let origin = idx.compactMap { hits[$0].clipStart }.min()
            ?? (idx.map { hits[$0].start }.min()!.addingTimeInterval(-CallClipRecorder.Configuration().preRoll))
        let spans = idx.map { TranscriptSplit.Span(start: hits[$0].start.timeIntervalSince(origin),
                                                   end: hits[$0].end.timeIntervalSince(origin)) }
        for (i, text) in zip(idx, TranscriptSplit.assign(t, to: spans)) where hits[i].transcript != text {
            hits[i].transcript = text
        }
    }

    func log(_ direction: ConsoleLine.Direction, _ text: String) {
        consoleSeq += 1
        console.append(ConsoleLine(seq: consoleSeq, direction: direction, text: text))
        if console.count > 2000 { console.removeFirst(console.count - 2000) }
    }

    // MARK: Export

    func exportHitsCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "scanner-hits.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let csv = Self.hitsCSV(hits)
        do { try csv.write(to: url, atomically: true, encoding: .utf8) } catch { lastError = error.localizedDescription }
    }

    /// CSV of `hits` (newest first, as stored), written oldest first.
    nonisolated static func hitsCSV(_ hits: [HitRecord]) -> String {
        let fmt = ISO8601DateFormatter()
        func q(_ s: String) -> String { "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        var csv = "start,duration_s,system,department,channel,frequency,tgid,unit_id,site,transcript\n"
        for h in hits.reversed() {
            csv += [fmt.string(from: h.start), String(format: "%.1f", h.duration), q(h.system), q(h.department),
                    q(h.channel), q(h.frequency), q(h.tgid), q(h.unitID), q(h.site), q(h.transcript ?? "")].joined(separator: ",") + "\n"
        }
        return csv
    }
}
