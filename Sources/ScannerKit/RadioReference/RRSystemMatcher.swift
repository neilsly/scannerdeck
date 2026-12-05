import Foundation

/// Matches a scanner system name (from favorites or a Discovery run) to a RadioReference system.
public enum RRSystemMatcher {
    /// Lowercased letters and digits only, with entities decoded:
    /// "Michigan&apos;s … (MPSCS)" → "michigans … mpscs".
    public static func normalize(_ s: String) -> String {
        let decoded = s.replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
        let words = decoded.lowercased().unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) && $0 != "'" }
        return words.map { String(String.UnicodeScalarView($0)).replacingOccurrences(of: "'", with: "") }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Text inside the last parentheses, e.g. "MPSCS".
    static func abbreviation(_ s: String) -> String? {
        guard let open = s.lastIndex(of: "("), let close = s[open...].firstIndex(of: ")") else { return nil }
        let inner = normalize(String(s[s.index(after: open) ..< close]))
        return inner.count >= 3 ? inner : nil
    }

    /// Exact name match first, then a shared "(ABBREV)", then one name containing the other.
    public static func bestMatch(for name: String, in systems: [RRSystemRef]) -> RRSystemRef? {
        let target = normalize(name)
        guard !target.isEmpty else { return nil }
        if let exact = systems.first(where: { normalize($0.name) == target }) { return exact }
        if let abbr = abbreviation(name), let hit = systems.first(where: { abbreviation($0.name) == abbr }) { return hit }
        let containing = systems.filter {
            let n = normalize($0.name)
            return n.count >= 6 && (n.contains(target) || target.contains(n))
        }
        return containing.count == 1 ? containing[0] : nil
    }
}
