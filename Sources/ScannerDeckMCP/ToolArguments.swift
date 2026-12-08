import Foundation

/// A tool's `arguments`, with typed getters that turn bad input into a `ToolError` the model
/// can correct. Lenient where models commonly differ: numbers and booleans may arrive as strings.
public struct ToolArguments: Sendable {
    public let values: [String: JSONValue]

    public init(_ json: JSONValue?) throws {
        switch json {
        case nil, .null?: values = [:]
        case let .object(pairs)?: values = Dictionary(pairs, uniquingKeysWith: { a, _ in a })
        default: throw ToolError("arguments must be a JSON object.")
        }
    }

    /// Rejects argument names the tool doesn't know, so typos don't silently do nothing.
    func checkKnown(_ allowed: [String]) throws {
        let unknown = values.keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            let list = allowed.isEmpty ? "none" : allowed.joined(separator: ", ")
            throw ToolError("Unknown argument\(unknown.count > 1 ? "s" : "") \(unknown.joined(separator: ", ")). Valid arguments: \(list).")
        }
    }

    private func present(_ name: String) -> JSONValue? {
        guard let v = values[name], !v.isNull else { return nil }
        return v
    }

    public func string(_ name: String) throws -> String? {
        guard let v = present(name) else { return nil }
        switch v {
        case let .string(s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case let .int(i): return String(i)
        default: throw ToolError("\(name) must be a string.")
        }
    }

    public func requiredString(_ name: String) throws -> String {
        guard let s = try string(name) else { throw ToolError("\(name) is required.") }
        return s
    }

    /// A string that may be empty (e.g. a site name of ""), distinguishing absent from empty.
    public func rawString(_ name: String) throws -> String? {
        guard let v = present(name) else { return nil }
        guard case let .string(s) = v else { throw ToolError("\(name) must be a string.") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func int(_ name: String) throws -> Int? {
        guard let v = present(name) else { return nil }
        if let i = v.intValue { return i }
        if case let .string(s) = v, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
        throw ToolError("\(name) must be an integer.")
    }

    /// Clamped to `range`; `fallback` when absent.
    public func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let i = try int(name) else { return fallback }
        return min(max(i, range.lowerBound), range.upperBound)
    }

    public func double(_ name: String) throws -> Double? {
        guard let v = present(name) else { return nil }
        if let d = v.doubleValue { return d }
        if case let .string(s) = v, let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
        throw ToolError("\(name) must be a number.")
    }

    public func bool(_ name: String) throws -> Bool? {
        guard let v = present(name) else { return nil }
        if let b = v.boolValue { return b }
        if case let .string(s) = v {
            switch s.lowercased() {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: break
            }
        }
        throw ToolError("\(name) must be true or false.")
    }

    public func bool(_ name: String, default fallback: Bool) throws -> Bool { try bool(name) ?? fallback }
}
