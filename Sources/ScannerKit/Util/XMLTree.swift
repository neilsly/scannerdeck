import Foundation

/// Small DOM used for SOAP responses. Namespace prefixes are stripped from
/// element names and SOAP-encoding `href="#id"` references are resolved.
public final class XMLTree: @unchecked Sendable {
    public let name: String
    public let attributes: [String: String]
    public internal(set) var children: [XMLTree] = []
    public internal(set) var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    public func child(_ name: String) -> XMLTree? { children.first { $0.name == name } }

    public func string(_ name: String) -> String {
        child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public func int(_ name: String) -> Int {
        let s = string(name)
        return Int(s) ?? Int(Double(s) ?? 0)
    }

    public func double(_ name: String) -> Double { Double(string(name)) ?? 0 }

    /// Pre-order descendants (excluding self) matching `predicate`.
    public func descendants(where predicate: (XMLTree) -> Bool) -> [XMLTree] {
        var out: [XMLTree] = []
        func walk(_ node: XMLTree, depth: Int) {
            guard depth < 64 else { return }
            for c in node.children {
                if predicate(c) { out.append(c) }
                walk(c, depth: depth + 1)
            }
        }
        walk(self, depth: 0)
        return out
    }

    /// Descendant nodes that have direct children with all of `names` — i.e. "records" of a given shape.
    public func records(having names: String...) -> [XMLTree] {
        descendants { node in names.allSatisfy { node.child($0) != nil } }
    }

    public func first(_ name: String) -> XMLTree? { descendants { $0.name == name }.first }

    /// Concatenated text of all leaf descendants.
    public var allText: String {
        if children.isEmpty { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return children.map(\.allText).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public static func parse(_ data: Data) -> XMLTree? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else { return nil }
        root.resolveReferences(ids: builder.ids, depth: 0)
        return root
    }

    private func resolveReferences(ids: [String: XMLTree], depth: Int) {
        guard depth < 64 else { return }
        if let href = attributes["href"], href.hasPrefix("#"), let target = ids[String(href.dropFirst())], target !== self {
            children = target.children
            text = target.text
        }
        for c in children { c.resolveReferences(ids: ids, depth: depth + 1) }
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLTree?
        var stack: [XMLTree] = []
        var ids: [String: XMLTree] = [:]

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:])
        {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            var attrs: [String: String] = [:]
            for (k, v) in attributes { attrs[k.split(separator: ":").last.map(String.init) ?? k] = v }
            let node = XMLTree(name: local, attributes: attrs)
            if let id = attrs["id"] { ids[id] = node }
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if !stack.isEmpty { stack.removeLast() }
        }
    }
}
