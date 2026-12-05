import Foundation

/// One Server-Sent Event.
public struct SSEEvent: Sendable, Equatable {
    public var name: String
    public var data: String

    public init(name: String, data: String) {
        self.name = name
        self.data = data
    }

    /// `event: <name>\ndata: <line>\n…\n\n`. Multi-line data becomes several `data:` lines.
    public func encoded() -> Data {
        var out = ""
        let cleanName = name.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        if !cleanName.isEmpty { out += "event: \(cleanName)\n" }
        let normalized = data.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            out += "data: \(line)\n"
        }
        out += "\n"
        return Data(out.utf8)
    }

    /// Tells `EventSource` to reconnect after 3 s.
    public static let retry = Data("retry: 3000\n\n".utf8)
    /// Keep-alive comment.
    public static let ping = Data(": ping\n\n".utf8)
}
