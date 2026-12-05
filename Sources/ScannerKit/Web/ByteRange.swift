import Foundation

/// `Range: bytes=…` handling for file responses (single ranges only).
public enum ByteRange {
    public enum Resolution: Equatable, Sendable {
        case full
        case partial(ClosedRange<Int>)
        case unsatisfiable
    }

    /// Supports `bytes=a-b`, `bytes=a-` and `bytes=-n`. An end past EOF is clamped; a start at
    /// or past EOF is unsatisfiable. Multiple ranges or anything unparseable fall back to the
    /// whole file, which RFC 9110 allows.
    public static func resolve(header: String?, length: Int) -> Resolution {
        guard let header = header?.trimmingCharacters(in: .whitespaces) else { return .full }
        guard header.lowercased().hasPrefix("bytes=") else { return .full }
        let spec = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .full }
        let first = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let last = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        func number(_ s: String) -> Int? {
            guard !s.isEmpty, s.count <= 18, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(s)
        }
        if first.isEmpty {
            // Suffix range: the last n bytes.
            guard let n = number(last) else { return .full }
            guard n > 0, length > 0 else { return .unsatisfiable }
            return .partial(max(0, length - n) ... length - 1)
        }
        guard let start = number(first) else { return .full }
        var end = length - 1
        if !last.isEmpty {
            guard let e = number(last) else { return .full }
            guard e >= start else { return .full }
            end = min(e, length - 1)
        }
        guard start < length else { return .unsatisfiable }
        return .partial(start ... end)
    }

    /// `bytes a-b/len`
    public static func contentRange(_ r: ClosedRange<Int>, length: Int) -> String {
        "bytes \(r.lowerBound)-\(r.upperBound)/\(length)"
    }
}
