import Foundation

/// Remembers how a file was encoded so it can be written back the same way.
public struct TextFormat: Hashable, Sendable {
    public enum LineEnding: String, Sendable { case crlf = "\r\n", lf = "\n" }

    public var lineEnding: LineEnding = .crlf
    public var encoding: String.Encoding = .utf8
    public var hasBOM = false

    public init(lineEnding: LineEnding = .crlf, encoding: String.Encoding = .utf8, hasBOM: Bool = false) {
        self.lineEnding = lineEnding
        self.encoding = encoding
        self.hasBOM = hasBOM
    }
}

public enum TextFile {
    public static func decode(_ data: Data) -> (String, TextFormat) {
        var format = TextFormat()
        var body = data
        if body.starts(with: [0xEF, 0xBB, 0xBF]) {
            format.hasBOM = true
            body = body.dropFirst(3)
        }
        let text: String
        if let utf8 = String(data: body, encoding: .utf8) {
            text = utf8
        } else {
            format.encoding = .windowsCP1252
            text = String(data: body, encoding: .windowsCP1252) ?? String(decoding: body, as: UTF8.self)
        }
        format.lineEnding = text.contains("\r\n") || !text.contains("\n") ? .crlf : .lf
        return (text, format)
    }

    public static func read(_ url: URL) throws -> (String, TextFormat) {
        decode(try Data(contentsOf: url))
    }

    public static func encode(lines: [String], format: TextFormat) -> Data {
        let text = lines.joined(separator: format.lineEnding.rawValue) + format.lineEnding.rawValue
        var data = Data()
        if format.hasBOM, format.encoding == .utf8 { data.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        data.append(text.data(using: format.encoding, allowLossyConversion: true) ?? Data(text.utf8))
        return data
    }

    public static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
    }
}
