import Foundation

/// The hit log's filter: a query matches when it appears in any field, ignoring case,
/// diacritics and punctuation, so "10-4" finds a transcript that says "10 4" and
/// "28th st" finds "28th St.". The web UI's `hitMatches` in app.js does the same.
public enum TextSearch {
    /// Lowercased, diacritics folded, every run of non-alphanumerics turned into one space,
    /// trimmed. "10-4, Copy." → "10 4 copy"
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = ""
        out.reserveCapacity(folded.count)
        var pendingSpace = false
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(ch)
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    /// True when `query` is blank, or appears in any of `fields`. A query that is only
    /// punctuation ("#", "-") is matched literally instead.
    public static func matches(_ query: String, in fields: [String?]) -> Bool {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return true }
        let needle = normalize(raw)
        if needle.isEmpty {
            return fields.contains { $0?.localizedCaseInsensitiveContains(raw) == true }
        }
        return fields.contains { field in
            guard let field, !field.isEmpty else { return false }
            return normalize(field).contains(needle)
        }
    }
}
