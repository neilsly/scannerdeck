import Foundation

/// A message decoded from the scanner's serial stream.
public enum ScannerMessage: Sendable {
    /// A `GSI` or `PSI` status document.
    case status(ScannerInfo, command: String)
    /// Any other `CMD,field,field...` response line.
    case response(command: String, fields: [String], raw: String)
}

/// Splits the raw byte stream into messages. Normal responses are a single
/// `\r`-terminated line; `GSI`/`PSI` responses are a `GSI,<XML>,` header
/// followed by a multi-line XML document.
public struct ResponseFramer: Sendable {
    private var pending = Data()
    private var xmlBuffer: String?
    private var xmlCommand = ""

    public init() {}

    public mutating func feed(_ data: Data) -> [ScannerMessage] {
        pending.append(data)
        var messages: [ScannerMessage] = []
        while let idx = pending.firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
            let lineData = pending[pending.startIndex ..< idx]
            let line = String(decoding: lineData, as: UTF8.self)
            pending.removeSubrange(pending.startIndex ... idx)
            if let message = consume(line: line) { messages.append(message) }
        }
        if pending.count > 1_000_000 { pending.removeAll() }
        return messages
    }

    private mutating func consume(line: String) -> ScannerMessage? {
        if var buffer = xmlBuffer {
            buffer += line + "\n"
            if line.contains("</ScannerInfo>") {
                xmlBuffer = nil
                return finishXML(buffer)
            }
            xmlBuffer = buffer.count > 512_000 ? nil : buffer
            return nil
        }

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("GSI,<XML>") || trimmed.hasPrefix("PSI,<XML>") {
            xmlCommand = String(trimmed.prefix(3))
            var rest = String(trimmed.dropFirst("GSI,<XML>".count))
            if rest.hasPrefix(",") { rest.removeFirst() }
            if rest.contains("</ScannerInfo>") { return finishXML(rest) }
            xmlBuffer = rest + "\n"
            return nil
        }

        let parts = trimmed.components(separatedBy: ",")
        return .response(command: parts[0], fields: Array(parts.dropFirst()), raw: trimmed)
    }

    private func finishXML(_ xml: String) -> ScannerMessage {
        if let info = ScannerInfo(xml: xml) {
            return .status(info, command: xmlCommand)
        }
        return .response(command: xmlCommand, fields: ["<unparsed XML>"], raw: xml)
    }
}

/// Front-panel keys addressable with the `KEY` remote command.
public enum ScannerKey: String, CaseIterable, Sendable {
    case system = "A", department = "B", channel = "C"
    case menu = "M", function = "F", avoid = "L", replay = "R"
    case enter = "E", decimal = "."
    case knobLeft = "<", knobRight = ">", knobPush = "^"
    case zero = "0", one = "1", two = "2", three = "3", four = "4"
    case five = "5", six = "6", seven = "7", eight = "8", nine = "9"
}

public enum KeyAction: String, Sendable {
    case press = "P", longPress = "L"
}

/// Remote command strings (BCDx36HP / SDS100 remote command spec).
public enum ScannerCommand {
    public static let model = "MDL"
    public static let firmware = "VER"
    public static let status = "GSI"
    public static let stopPush = "PSI,0"

    public static func push(intervalMs: Int) -> String { "PSI,\(max(100, intervalMs))" }
    public static func key(_ key: ScannerKey, _ action: KeyAction = .press) -> String { "KEY,\(key.rawValue),\(action.rawValue)" }
    public static func volume(_ v: Int, model: String = "") -> String {
        let r = volumeRange(model: model)
        return "VOL,\(min(max(v, r.lowerBound), r.upperBound))"
    }

    public static func squelch(_ v: Int, model: String = "") -> String {
        let r = squelchRange(model: model)
        return "SQL,\(min(max(v, r.lowerBound), r.upperBound))"
    }

    /// `MSM,nnnn`: drop the serial link and mount the SD card over USB (Mass Storage)
    /// for `seconds`, then reboot back into Serial Port mode. Ejecting the card on the
    /// computer also ends Mass Storage mode early. Not in Uniden's published spec but
    /// supported by SDS100/SDS200 firmware (used by ProScan).
    public static func massStorage(seconds: Int) -> String {
        String(format: "MSM,%04d", min(max(seconds, 30), 9999))
    }

    public static let massStorageSecondsRange = 30 ... 9999

    /// Answers to the boot-time "USB Cable Detected / Select USB mode" popup.
    public static let chooseMassStorage = key(.enter)
    public static let chooseSerialPort = key(.decimal)

    /// `POF`: power the scanner off (replies `POF,OK`).
    public static let powerOff = "POF"

    /// Volume levels: 0-29 on the SDS200, 0-15 on the SDS100/SDS150 (and unknown models).
    public static func volumeRange(model: String) -> ClosedRange<Int> {
        isSDS200(model) ? 0 ... 29 : 0 ... 15
    }

    /// Squelch levels: 0-19 on the SDS200, 0-15 on the SDS100/SDS150 (and unknown models).
    public static func squelchRange(model: String) -> ClosedRange<Int> {
        isSDS200(model) ? 0 ... 19 : 0 ... 15
    }

    private static func isSDS200(_ model: String) -> Bool {
        model.uppercased().hasPrefix("SDS200")
    }
}
