import Foundation

public struct HTTPStatus: Sendable, Equatable, CustomStringConvertible {
    public var code: Int
    public var reason: String

    public init(_ code: Int, _ reason: String) {
        self.code = code
        self.reason = reason
    }

    public var description: String { "\(code) \(reason)" }

    public static let ok = HTTPStatus(200, "OK")
    public static let accepted = HTTPStatus(202, "Accepted")
    public static let noContent = HTTPStatus(204, "No Content")
    public static let partialContent = HTTPStatus(206, "Partial Content")
    public static let found = HTTPStatus(302, "Found")
    public static let notModified = HTTPStatus(304, "Not Modified")
    public static let badRequest = HTTPStatus(400, "Bad Request")
    public static let unauthorized = HTTPStatus(401, "Unauthorized")
    public static let forbidden = HTTPStatus(403, "Forbidden")
    public static let notFound = HTTPStatus(404, "Not Found")
    public static let methodNotAllowed = HTTPStatus(405, "Method Not Allowed")
    public static let conflict = HTTPStatus(409, "Conflict")
    public static let payloadTooLarge = HTTPStatus(413, "Payload Too Large")
    public static let unsupportedMediaType = HTTPStatus(415, "Unsupported Media Type")
    public static let rangeNotSatisfiable = HTTPStatus(416, "Range Not Satisfiable")
    public static let tooManyRequests = HTTPStatus(429, "Too Many Requests")
    public static let requestHeaderFieldsTooLarge = HTTPStatus(431, "Request Header Fields Too Large")
    public static let internalServerError = HTTPStatus(500, "Internal Server Error")
    public static let notImplemented = HTTPStatus(501, "Not Implemented")
    public static let serviceUnavailable = HTTPStatus(503, "Service Unavailable")
    public static let httpVersionNotSupported = HTTPStatus(505, "HTTP Version Not Supported")

    /// The API error code used for a status when nothing more specific applies.
    public var defaultErrorCode: String {
        switch code {
        case 401: return "unauthorized"
        case 403: return "forbidden"
        case 404: return "not_found"
        case 405: return "method_not_allowed"
        case 413: return "payload_too_large"
        case 415: return "unsupported_media_type"
        case 429: return "too_many_requests"
        case 503: return "unavailable"
        case 500 ... 599 where code != 501 && code != 505: return "internal"
        default: return "bad_request"
        }
    }
}

public struct HTTPResponse: Sendable {
    public enum Body: Sendable {
        case empty
        case data(Data)
        /// A file streamed by the server, which also applies any `Range` header (206/416).
        case file(URL, contentType: String)
        /// A Server-Sent Events stream. `initial` events are sent right after `retry:`.
        case eventStream(initial: [SSEEvent])
        /// A long-lived body produced by an async source (e.g. live audio), sent with
        /// `Transfer-Encoding: chunked`. See `HTTPStreamBody`.
        case stream(HTTPStreamBody)
    }

    public var status: HTTPStatus
    public var headers: [(String, String)]
    public var body: Body

    public init(status: HTTPStatus = .ok, headers: [(String, String)] = [], body: Body = .empty) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }

    /// Replaces every header of that name with one value.
    public mutating func setHeader(_ name: String, _ value: String) {
        headers.removeAll { $0.0.caseInsensitiveCompare(name) == .orderedSame }
        headers.append((name, value))
    }

    public mutating func addHeader(_ name: String, _ value: String) {
        headers.append((name, value))
    }

    public var isEventStream: Bool {
        if case .eventStream = body { return true }
        return false
    }

    public var isStream: Bool {
        if case .stream = body { return true }
        return false
    }

    /// A long-lived streaming response. `source` is only called for a GET that passes the
    /// concurrency cap; see `HTTPStreamBody`.
    public static func stream(contentType: String, group: String = "default", maxConcurrent: Int? = nil,
                              busyMessage: String = HTTPStreamBody.defaultBusyMessage,
                              headers: [(String, String)] = [],
                              source: @escaping @Sendable () -> AsyncStream<Data>) -> HTTPResponse
    {
        HTTPResponse(status: .ok, headers: [("Content-Type", contentType)] + headers,
                     body: .stream(HTTPStreamBody(contentType: contentType, group: group, maxConcurrent: maxConcurrent,
                                                  busyMessage: busyMessage, makeSource: source)))
    }

    // MARK: Helpers

    public static let jsonContentType = "application/json; charset=utf-8"

    public static func json<T: Encodable>(_ value: T, status: HTTPStatus = .ok) -> HTTPResponse {
        do {
            let data = try WebJSON.encoder.encode(value)
            return HTTPResponse(status: status, headers: [("Content-Type", jsonContentType)], body: .data(data))
        } catch {
            return .error(.internalServerError, code: "internal", message: "Couldn't encode the response.")
        }
    }

    private struct ErrorEnvelope: Encodable {
        struct Inner: Encodable { var code: String; var message: String }
        var error: Inner
    }

    /// `{"error":{"code":…,"message":…}}`
    public static func error(_ status: HTTPStatus, code: String? = nil, message: String) -> HTTPResponse {
        let envelope = ErrorEnvelope(error: .init(code: code ?? status.defaultErrorCode, message: message))
        let data = (try? WebJSON.encoder.encode(envelope)) ?? Data("{\"error\":{\"code\":\"internal\",\"message\":\"\"}}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", jsonContentType)], body: .data(data))
    }

    public static func text(_ text: String, status: HTTPStatus = .ok, contentType: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", contentType)], body: .data(Data(text.utf8)))
    }

    public static func redirect(to location: String, headers extra: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(status: .found, headers: [("Location", location)] + extra, body: .empty)
    }

    public static var noContent: HTTPResponse { HTTPResponse(status: .noContent) }

    // MARK: Wire format

    /// Status line and headers, ending with the blank line. Adds `Content-Length` when given,
    /// `Connection: close` (keep-alive for event streams) and the default security headers.
    public func headerBlock(contentLength: Int?) -> Data {
        var out = "HTTP/1.1 \(status.code) \(status.reason)\r\n"
        func has(_ name: String) -> Bool { header(name) != nil }
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        for (name, value) in headers { out += "\(clean(name)): \(clean(value))\r\n" }
        if let contentLength, !has("Content-Length") { out += "Content-Length: \(contentLength)\r\n" }
        if isStream, contentLength == nil, !has("Transfer-Encoding") { out += "Transfer-Encoding: chunked\r\n" }
        if !has("Connection") { out += isEventStream ? "Connection: keep-alive\r\n" : "Connection: close\r\n" }
        if !has("X-Content-Type-Options") { out += "X-Content-Type-Options: nosniff\r\n" }
        if !has("Referrer-Policy") { out += "Referrer-Policy: no-referrer\r\n" }
        if !has("Cache-Control") { out += "Cache-Control: no-store\r\n" }
        out += "\r\n"
        return Data(out.utf8)
    }

    /// Whether this status may carry a `Content-Length` / body.
    public var allowsBody: Bool { status.code != 204 && status.code != 304 && !(100 ... 199).contains(status.code) }

    /// The full bytes of a `.empty` or `.data` response.
    public func serialized(headOnly: Bool = false) -> Data {
        let body: Data
        switch self.body {
        case let .data(d): body = d
        default: body = Data()
        }
        var out = headerBlock(contentLength: allowsBody ? body.count : nil)
        if !headOnly, allowsBody { out.append(body) }
        return out
    }
}

/// The body of a long-lived streaming response (`HTTPResponse.Body.stream`).
///
/// The server sends the headers at once, then each non-empty `Data` the source yields as one
/// HTTP/1.1 chunk, and a final zero-length chunk when the source finishes. When the client
/// disconnects (or the server stops) the task reading the source is cancelled, which ends the
/// `AsyncStream` and runs its `onTermination`, so producers can unsubscribe there. Sends are
/// awaited one at a time, so a slow client applies back-pressure to the stream's buffering
/// policy (use `.bufferingNewest(n)` to drop old data rather than queue it), and a client that
/// accepts nothing for the server's `writeTimeout` is disconnected.
///
/// HEAD gets the headers only and never calls `makeSource`.
public struct HTTPStreamBody: Sendable {
    public static let defaultBusyMessage = "Too many listeners. Close another ScannerDeck tab and try again."

    public var contentType: String
    /// Streams in the same group share `maxConcurrent`; see `HTTPServer.streamCount(group:)`.
    public var group: String
    /// More open streams than this in the group get 503 `unavailable` with `busyMessage`.
    public var maxConcurrent: Int?
    public var busyMessage: String
    public var makeSource: @Sendable () -> AsyncStream<Data>

    public init(contentType: String, group: String = "default", maxConcurrent: Int? = nil,
                busyMessage: String = HTTPStreamBody.defaultBusyMessage,
                makeSource: @escaping @Sendable () -> AsyncStream<Data>)
    {
        self.contentType = contentType
        self.group = group
        self.maxConcurrent = maxConcurrent
        self.busyMessage = busyMessage
        self.makeSource = makeSource
    }

    /// One HTTP/1.1 chunk: hex size, CRLF, bytes, CRLF.
    static func chunk(_ data: Data) -> Data {
        var out = Data(String(data.count, radix: 16).utf8)
        out.append(contentsOf: [13, 10])
        out.append(data)
        out.append(contentsOf: [13, 10])
        return out
    }

    static let lastChunk = Data("0\r\n\r\n".utf8)
}
