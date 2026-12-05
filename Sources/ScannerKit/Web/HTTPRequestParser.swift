import Foundation

/// Incremental HTTP/1.x request parser. Feed it bytes as they arrive; it returns a complete
/// request, asks for more, or fails with the status to send back.
public struct HTTPRequestParser: Sendable {
    public enum ParseResult: Sendable {
        case needMore
        case request(HTTPRequest)
        case failure(HTTPStatus)
    }

    public static let defaultMaxHeaderBytes = 16_384
    public static let defaultMaxBodyBytes = 65_536

    public let maxHeaderBytes: Int
    public let maxBodyBytes: Int

    private struct Head: Sendable {
        var method: String
        var target: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var version: String
        var contentLength: Int
    }

    private var buffer = Data()
    private var head: Head?
    /// The client sent `Expect: 100-continue` and is waiting before sending the body.
    public private(set) var expectsContinue = false

    public init(maxHeaderBytes: Int = HTTPRequestParser.defaultMaxHeaderBytes,
                maxBodyBytes: Int = HTTPRequestParser.defaultMaxBodyBytes)
    {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
    }

    private static let headerTerminator = Data([13, 10, 13, 10])

    public mutating func feed(_ data: Data) -> ParseResult {
        buffer.append(data)
        if head == nil {
            // RFC 9112 §2.2: ignore empty lines (bare CRLFs) before the request line.
            if let first = buffer.firstIndex(where: { $0 != 13 && $0 != 10 }) {
                if first != buffer.startIndex { buffer = Data(buffer[first...]) }
            } else {
                if buffer.count > maxHeaderBytes { return .failure(.requestHeaderFieldsTooLarge) }
                return .needMore
            }
            guard let end = buffer.range(of: Self.headerTerminator) else {
                return buffer.count > maxHeaderBytes ? .failure(.requestHeaderFieldsTooLarge) : .needMore
            }
            let headBytes = buffer[buffer.startIndex ..< end.lowerBound]
            if headBytes.count > maxHeaderBytes { return .failure(.requestHeaderFieldsTooLarge) }
            switch Self.parseHead(Data(headBytes), maxBodyBytes: maxBodyBytes) {
            case let .failure(status): return .failure(status)
            case let .success(h):
                head = h
                buffer = Data(buffer[end.upperBound...])
                expectsContinue = h.contentLength > 0 && h.headers["expect"]?.lowercased() == "100-continue"
            }
        }
        guard let head else { return .needMore }
        guard buffer.count >= head.contentLength else { return .needMore }
        let body = Data(buffer.prefix(head.contentLength))
        expectsContinue = false
        return .request(HTTPRequest(method: head.method, path: head.path, rawTarget: head.target, query: head.query,
                                    headers: head.headers, body: body, version: head.version))
    }

    private enum HeadResult { case success(Head), failure(HTTPStatus) }

    private static func parseHead(_ data: Data, maxBodyBytes: Int) -> HeadResult {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return .failure(.badRequest)
        }
        var lines = text.components(separatedBy: "\r\n")
        // Tolerate (and skip) empty lines before the request line, as RFC 9112 allows.
        while lines.first == "" { lines.removeFirst() }
        guard let requestLine = lines.first else { return .failure(.badRequest) }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else {
            if parts.last?.hasPrefix("HTTP/") == true, parts.last != "HTTP/1.1", parts.last != "HTTP/1.0" {
                return .failure(.httpVersionNotSupported)
            }
            return .failure(.badRequest)
        }
        let (method, target, version) = (parts[0], parts[1], parts[2])
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .failure(version.hasPrefix("HTTP/") ? .httpVersionNotSupported : .badRequest)
        }
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-" || $0 == "_") }) else {
            return .failure(.badRequest)
        }
        guard target.hasPrefix("/"), !target.contains(where: { $0.isWhitespace }) else { return .failure(.badRequest) }

        let rawPath: Substring, rawQuery: Substring
        if let q = target.firstIndex(of: "?") {
            rawPath = target[..<q]; rawQuery = target[target.index(after: q)...]
        } else {
            rawPath = target[...]; rawQuery = ""
        }
        guard !rawPath.lowercased().contains("%00"), !rawPath.contains("\\"),
              let path = rawPath.removingPercentEncoding,
              !path.contains("\0"), !path.contains("\\")
        else { return .failure(.badRequest) }
        if path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." }) {
            return .failure(.badRequest)
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            if line.first == " " || line.first == "\t" { return .failure(.badRequest) } // obsolete line folding
            guard let colon = line.firstIndex(of: ":") else { return .failure(.badRequest) }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, !name.contains(where: { $0.isWhitespace }) else { return .failure(.badRequest) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let existing = headers[name] {
                headers[name] = existing + (name == "cookie" ? "; " : ", ") + value
            } else {
                headers[name] = value
            }
        }

        if headers["transfer-encoding"] != nil { return .failure(.notImplemented) }
        var length = 0
        if let raw = headers["content-length"] {
            let values = Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            guard values.count == 1, let v = values.first, !v.isEmpty, v.allSatisfy(\.isASCIIDigit), v.count <= 12,
                  let n = Int(v) else { return .failure(.badRequest) }
            length = n
        }
        if length > maxBodyBytes { return .failure(.payloadTooLarge) }

        return .success(Head(method: method.uppercased(), target: target, path: path,
                             query: HTTPRequest.parseQuery(rawQuery), headers: headers, version: version,
                             contentLength: length))
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
