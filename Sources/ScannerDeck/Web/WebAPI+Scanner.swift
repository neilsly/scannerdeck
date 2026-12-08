import Foundation
import ScannerKit

/// Live status, scanner control, hit log and console.
extension WebAPI {
    static let keyNames: [String: ScannerKey] = {
        var m: [String: ScannerKey] = [
            "system": .system, "department": .department, "channel": .channel, "menu": .menu,
            "function": .function, "avoid": .avoid, "replay": .replay, "enter": .enter, "decimal": .decimal,
            "knobLeft": .knobLeft, "knobRight": .knobRight, "knobPush": .knobPush,
        ]
        for k in ScannerKey.allCases where k.rawValue.count == 1 && k.rawValue.first!.isNumber { m[k.rawValue] = k }
        return m
    }()

    private var notConnected: HTTPResponse {
        Self.conflict("not_connected", "The scanner isn't connected. Connect it in Serial Port mode first.")
    }

    /// A serial link is open (connected, or connecting and waiting for the first answer).
    private var hasLink: Bool { scanner.state != .disconnected }

    // MARK: Connection

    func refreshPorts() -> HTTPResponse {
        scanner.refreshPorts()
        return .json(LiveStatusDTO(scanner))
    }

    func connect(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(ConnectBody.self, req) else { return Self.badRequest("Invalid request body.") }
        guard scanner.usbSwitch == .none else {
            return Self.conflict("busy", "The scanner is switching USB mode. Try again when it finishes.")
        }
        if let port = body.port {
            if !scanner.availablePorts.contains(port) { scanner.refreshPorts() }
            guard scanner.availablePorts.contains(port) else {
                return Self.badRequest("Port \(port) isn't available.")
            }
            // Already connected (or connecting) on that port: nothing to do.
            if scanner.state != .disconnected, scanner.selectedPort == port { return .json(LiveStatusDTO(scanner)) }
            scanner.selectedPort = port
        } else {
            if scanner.state != .disconnected { return .json(LiveStatusDTO(scanner)) }
            if scanner.selectedPort == nil { scanner.refreshPorts() }
        }
        guard scanner.selectedPort != nil else {
            return Self.conflict("no_port", "No scanner found. Connect the SDS100 by USB and choose \"Serial Port\" mode on the scanner.")
        }
        scanner.connect()
        return .json(LiveStatusDTO(scanner))
    }

    func disconnect() -> HTTPResponse {
        scanner.disconnect()
        return .json(LiveStatusDTO(scanner))
    }

    // MARK: Control

    func key(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(KeyBody.self, req) else { return Self.badRequest("Send {\"key\": \"menu\"}.") }
        guard let key = Self.keyNames[body.key] else { return Self.badRequest("Unknown key \"\(body.key)\".") }
        guard hasLink else { return notConnected }
        scanner.press(key, long: body.long ?? false)
        return .noContent
    }

    func level(_ req: HTTPRequest, squelch: Bool) -> HTTPResponse {
        guard let body = body(LevelBody.self, req) else { return Self.badRequest("Send {\"value\": <integer>}.") }
        guard hasLink else { return notConnected }
        let range = squelch ? scanner.squelchRange : scanner.volumeRange
        let v = min(max(body.value, range.lowerBound), range.upperBound)
        squelch ? scanner.setSquelch(v) : scanner.setVolume(v)
        return .noContent
    }

    /// Never calls `switchToSerial(favorites:)`: that can show a modal alert on the Mac.
    /// `{"enabled": true|false}` switches ID Search for the system on screen; `{"enabled": true,
    /// "lost": true}` turns it back on for the system `idSearchLost` names; `{"keepOff": true}`
    /// stops the warning.
    func idSearch(_ req: HTTPRequest) async -> HTTPResponse {
        guard let body = body(IDSearchBody.self, req), body.enabled != nil || body.keepOff == true else {
            return Self.badRequest("Send {\"enabled\": true|false} or {\"keepOff\": true}.")
        }
        if body.keepOff == true {
            scanner.keepIDSearchOff()
            return .json(LiveStatusDTO(scanner))
        }
        guard hasLink else { return notConnected }
        let enabled = body.enabled!
        let result = enabled && body.lost == true
            ? await scanner.turnLostIDSearchBackOn() : await scanner.setIDSearch(enabled)
        switch result {
        case .done, .alreadySet: return .json(LiveStatusDTO(scanner))
        case .notConnected: return notConnected
        case .notTrunked: return Self.conflict("not_trunked", "The scanner isn't scanning a trunked system (or is in its menu).")
        case .unconfirmed: return Self.conflict("unconfirmed", "The scanner didn't confirm. Press Func then E on the scanner.")
        case .busy: return Self.conflict("busy", "ID Search is already being switched. Try again in a few seconds.")
        case .otherSystem:
            return Self.conflict("other_system", "The scanner is on another system. Try again while it shows \(scanner.idSearchLost ?? "that system"), or press Func then E on the scanner then.")
        }
    }

    func usbMode(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(USBModeBody.self, req) else { return Self.badRequest("Send {\"mode\": \"massStorage\" | \"serial\"}.") }
        switch body.mode {
        case "massStorage":
            guard scanner.canSwitchToMassStorage else {
                return Self.conflict("not_allowed", "Can't switch to SD card mode now. Connect in Serial Port mode first.")
            }
            scanner.switchToMassStorage()
        case "serial":
            guard scanner.canSwitchToSerial else {
                return Self.conflict("not_allowed", "Can't switch to Serial mode now.")
            }
            if favorites.isDirty, favorites.directory?.path.hasPrefix("/Volumes/") == true {
                return Self.conflict("favorites_unsaved",
                                     "Favorites on the SD card have unsaved changes. Save or revert them in ScannerDeck on the Mac first.")
            }
            favorites.unloadCard()
            scanner.switchToSerial()
        default:
            return Self.badRequest("mode must be \"massStorage\" or \"serial\".")
        }
        return .json(LiveStatusDTO(scanner), status: .accepted)
    }

    func dismissError() -> HTTPResponse {
        scanner.lastError = nil
        return .noContent
    }

    // MARK: Hits

    /// Parses an integer query parameter; `.failure` when present but not an integer.
    func intQuery(_ req: HTTPRequest, _ name: String, default value: Int, in range: ClosedRange<Int>) -> Int? {
        guard let raw = req.query[name]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return value }
        guard let n = Int(raw) else { return nil }
        return min(max(n, range.lowerBound), range.upperBound)
    }

    private func filteredHits(_ q: String?) -> [HitRecord] {
        guard let q = q?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { return scanner.hits }
        return scanner.hits.filter {
            TextSearch.matches(q, in: [$0.system, $0.department, $0.channel, $0.tgid, $0.frequency, $0.unitID,
                                       $0.transcript])
        }
    }

    func hits(_ req: HTTPRequest) -> HTTPResponse {
        guard let limit = intQuery(req, "limit", default: 500, in: 1 ... 5000) else {
            return Self.badRequest("limit must be an integer from 1 to 5000.")
        }
        let matched = filteredHits(req.query["q"])
        return .json(HitListDTO(total: scanner.hits.count, matched: matched.count, hits: matched.prefix(limit).map { HitDTO($0, clips: clips) }))
    }

    func hitsCSV(_ req: HTTPRequest) -> HTTPResponse {
        var r = HTTPResponse.text(ScannerController.hitsCSV(filteredHits(req.query["q"])),
                                  contentType: "text/csv; charset=utf-8")
        r.setHeader("Content-Disposition", "attachment; filename=\"scanner-hits.csv\"")
        return r
    }

    func clearHits() -> HTTPResponse {
        scanner.hits.removeAll()
        return .noContent
    }

    // MARK: Console

    func console(_ req: HTTPRequest) -> HTTPResponse {
        guard let limit = intQuery(req, "limit", default: 500, in: 1 ... 2000) else {
            return Self.badRequest("limit must be an integer from 1 to 2000.")
        }
        var lines = scanner.console[...]
        if let raw = req.query["after"]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            guard let after = Int(raw) else { return Self.badRequest("after must be an integer.") }
            lines = lines.drop { $0.seq <= after }
        }
        return .json(ConsoleDTO(lines: lines.suffix(limit).map(ConsoleLineDTO.init),
                                lastSeq: scanner.console.last?.seq ?? 0,
                                showStatusPackets: scanner.showStatusPacketsInConsole))
    }

    func sendCommand(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(CommandBody.self, req) else { return Self.badRequest("Send {\"command\": \"…\"}.") }
        let command = body.command.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return Self.badRequest("The command is empty.") }
        guard command.count <= 256 else { return Self.badRequest("The command is longer than 256 characters.") }
        guard !command.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return Self.badRequest("The command can't contain line breaks or control characters.")
        }
        guard hasLink else { return notConnected }
        scanner.send(command)
        return .noContent
    }

    func clearConsole() -> HTTPResponse {
        scanner.clearConsole()
        return .noContent
    }

    func consoleOptions(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(ConsoleOptionsBody.self, req) else { return Self.badRequest("Send {\"showStatusPackets\": true|false}.") }
        scanner.showStatusPacketsInConsole = body.showStatusPackets
        return .noContent
    }
}
