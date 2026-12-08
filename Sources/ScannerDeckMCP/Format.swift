import Foundation

/// Time parsing and formatting, and other small helpers shared by the tools.
public enum Format {
    /// Local time with offset, e.g. `2026-12-07T23:51:30-05:00` (unambiguous and short).
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// `HH:mm:ss` in local time (console lines).
    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    /// Parses an API timestamp (ISO 8601, UTC, optionally with fractional seconds).
    public static func apiDate(_ value: JSONValue?) -> Date? {
        guard let s = value?.stringValue else { return nil }
        return iso(s)
    }

    static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    static let timeHelp = "Use an ISO 8601 time (2026-12-07T21:30:00-05:00 or 2026-12-07T21:30, local), "
        + "a date (2026-12-07, local midnight), or a duration back from now (90s, 15m, 2h, 3d, 1w)."

    /// ISO 8601 (with or without offset; without means local time), `yyyy-MM-dd`, or a
    /// relative duration back from `now` such as `15m`, `2h`, `3d`, `1w`, `90s` ("ago" optional).
    public static func parseTime(_ raw: String, now: Date = Date(), timeZone: TimeZone = .current) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasSuffix(" ago") { s = String(s.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        if s == "now" { return now }
        if let unit = s.last, let n = Double(s.dropLast().trimmingCharacters(in: .whitespaces)), n >= 0 {
            let seconds: Double? = switch unit {
            case "s": 1
            case "m": 60
            case "h": 3600
            case "d": 86400
            case "w": 7 * 86400
            default: nil
            }
            if let seconds { return now.addingTimeInterval(-n * seconds) }
        }
        let upper = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T")
        if let d = iso(upper) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: upper) { return d }
        }
        return nil
    }

    /// `TGID:13494`, `tgid 13494` and `13494` all become `13494`.
    public static func normalizeTGID(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("tgid") {
            t = String(t.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
        }
        return t.lowercased()
    }

    /// Shortens long text for the model.
    public static func truncate(_ s: String, _ max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max)) + "…"
    }

    /// nil for empty strings, so they are left out of output.
    static func nonEmpty(_ v: JSONValue?) -> JSONValue? {
        guard let v else { return nil }
        if case let .string(s) = v, s.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        if v.isNull { return nil }
        return v
    }

    static func contains(_ haystack: String?, _ needle: String) -> Bool {
        guard let haystack else { return false }
        return haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// Picks one name from a list: exact (case-insensitive) match first, then a unique substring.
enum NameMatch {
    static func pick(_ query: String, from names: [String], what: String) throws -> String {
        if let exact = names.first(where: { $0 == query }) { return exact }
        let ci = names.filter { $0.caseInsensitiveCompare(query) == .orderedSame }
        if ci.count == 1 { return ci[0] }
        let partial = names.filter { Format.contains($0, query) }
        if partial.count == 1 { return partial[0] }
        let shown = (partial.isEmpty ? names : partial).prefix(20).map { $0.isEmpty ? "\"\" (no site)" : "\"\($0)\"" }
        if partial.isEmpty {
            throw ToolError("No \(what) matches \"\(query)\". Known: \(shown.isEmpty ? "none" : shown.joined(separator: ", ")).")
        }
        throw ToolError("\"\(query)\" matches several \(what)s: \(shown.joined(separator: ", ")). Be more specific.")
    }
}
