import Foundation
import Network

/// A small HTTP/1.1 server on `NWListener`: one request per connection (`Connection: close`),
/// file streaming with `Range` support, Server-Sent Events, and long-lived chunked streams
/// (`HTTPResponse.Body.stream`).
///
/// All mutable state lives on one private serial queue. The request handler runs in a `Task`
/// (the app hops to the main actor) and the response is written back on the queue.
public final class HTTPServer: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case ready(port: UInt16)
        case failed(String, addressInUse: Bool)
        case stopped
    }

    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    public let requestedPort: UInt16
    public let loopbackOnly: Bool
    public let maxConnections: Int
    public let maxEventStreams: Int
    /// Time allowed for a complete request to arrive.
    public let idleTimeout: TimeInterval
    /// Interval between `: ping` comments on event streams.
    public let pingInterval: TimeInterval
    /// A response (or event stream) whose client accepts no data for this long is closed, so
    /// clients that stop reading can't hold connection slots forever.
    public let writeTimeout: TimeInterval
    /// Simultaneous connections from one non-loopback address.
    public let maxConnectionsPerIP: Int
    /// Connection slots only loopback clients may use, so this Mac can always get in.
    public let reservedLoopbackConnections: Int
    /// Whether loopback clients are exempt from `maxConnectionsPerIP`.
    public let exemptLoopbackFromPerIPLimit: Bool
    /// Extra attempts (200 ms apart) when the port is still in use, e.g. right after a restart.
    public let bindRetries: Int

    private let handler: Handler
    let queue = DispatchQueue(label: "ScannerDeck.web")

    // Queue-confined state.
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var streams: [ObjectIdentifier: Connection] = [:]
    /// Open `.stream` responses, by connection, with their group.
    private var dataStreams: [ObjectIdentifier: (connection: Connection, group: String)] = [:]
    private var pingTimer: DispatchSourceTimer?
    private var stateHandler: (@Sendable (State) -> Void)?
    private var isStopped = false
    private var streamCountHandler: (@Sendable (Int) -> Void)?
    private var bindAttempts = 0

    private let countLock = NSLock()
    private var _eventStreamCount = 0
    private var _dataStreamCounts: [String: Int] = [:]

    public init(port: UInt16, loopbackOnly: Bool, maxConnections: Int = 32, maxEventStreams: Int = 8,
                idleTimeout: TimeInterval = 10, pingInterval: TimeInterval = 15, writeTimeout: TimeInterval = 30,
                maxConnectionsPerIP: Int = 8, reservedLoopbackConnections: Int = 4,
                exemptLoopbackFromPerIPLimit: Bool = true, bindRetries: Int = 2,
                handler: @escaping Handler)
    {
        self.writeTimeout = writeTimeout
        self.maxConnectionsPerIP = maxConnectionsPerIP
        self.reservedLoopbackConnections = reservedLoopbackConnections
        self.exemptLoopbackFromPerIPLimit = exemptLoopbackFromPerIPLimit
        self.bindRetries = bindRetries
        requestedPort = port
        self.loopbackOnly = loopbackOnly
        self.maxConnections = maxConnections
        self.maxEventStreams = maxEventStreams
        self.idleTimeout = idleTimeout
        self.pingInterval = pingInterval
        self.handler = handler
    }

    /// Number of open event streams. Safe from any thread.
    public var eventStreamCount: Int {
        countLock.lock(); defer { countLock.unlock() }
        return _eventStreamCount
    }

    /// Number of open `.stream` responses in a group (see `HTTPStreamBody.group`). Safe from any thread.
    public func streamCount(group: String) -> Int {
        countLock.lock(); defer { countLock.unlock() }
        return _dataStreamCounts[group] ?? 0
    }

    /// Called (on the server queue) whenever the number of event streams changes.
    public func onEventStreamCountChange(_ handler: @escaping @Sendable (Int) -> Void) {
        queue.async { self.streamCountHandler = handler }
    }

    // MARK: Lifecycle

    public func start(stateHandler: @escaping @Sendable (State) -> Void) {
        queue.async { [self] in
            self.stateHandler = stateHandler
            createListener()
        }
    }

    private func createListener() {
        guard !isStopped else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        let port = NWEndpoint.Port(rawValue: requestedPort) ?? .any
        do {
            let listener: NWListener
            if loopbackOnly {
                params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
                listener = try NWListener(using: params)
            } else {
                listener = try NWListener(using: params, on: port)
            }
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                self.listenerStateChanged(state, listener)
            }
            listener.start(queue: queue)
        } catch {
            listenerFailed(error)
        }
    }

    /// Reports a failure, or retries shortly when the port is still in use.
    private func listenerFailed(_ error: Error) {
        let inUse = Self.isAddressInUse(error)
        if inUse, bindAttempts < bindRetries, !isStopped {
            bindAttempts += 1
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.createListener() }
            return
        }
        report(.failed(Self.describe(error), addressInUse: inUse))
    }

    /// Stops listening and closes every connection, including event streams. `completion`
    /// runs (on the server queue) once the listener has released the port.
    public func stop(completion: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            guard !isStopped else { completion?(); return }
            isStopped = true
            pingTimer?.cancel()
            pingTimer = nil
            for c in Array(connections.values) { c.close() }
            report(.stopped)
            stateHandler = nil
            guard let l = listener else { completion?(); return }
            listener = nil
            var done = false
            let finish: () -> Void = {
                guard !done else { return }
                done = true
                completion?()
            }
            l.stateUpdateHandler = { state in
                if case .cancelled = state { finish() }
            }
            l.cancel()
            // Don't wait forever if .cancelled never arrives.
            queue.asyncAfter(deadline: .now() + 1, execute: finish)
        }
    }

    /// Closes every event stream (e.g. after the access code changes). Browsers reconnect and
    /// must authenticate again. Also closes `.stream` responses (live audio), for the same reason.
    public func closeEventStreams() {
        queue.async { [self] in
            for c in Array(streams.values) { c.close() }
            for entry in Array(dataStreams.values) { entry.connection.close() }
        }
    }

    /// Closes the open `.stream` responses of one group.
    public func closeStreams(group: String) {
        queue.async { [self] in
            for entry in Array(dataStreams.values) where entry.group == group { entry.connection.close() }
        }
    }

    private func report(_ state: State) {
        stateHandler?(state)
    }

    private func listenerStateChanged(_ state: NWListener.State, _ l: NWListener) {
        guard l === listener else { return }
        switch state {
        case .ready:
            bindAttempts = 0
            report(.ready(port: l.port?.rawValue ?? requestedPort))
            startPing()
        case let .failed(error), let .waiting(error):
            l.cancel()
            listener = nil
            listenerFailed(error)
        default:
            break
        }
    }

    static func isAddressInUse(_ error: Error) -> Bool {
        if let nw = error as? NWError, case let .posix(code) = nw { return code == .EADDRINUSE }
        return (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EADDRINUSE)
    }

    static func describe(_ error: Error) -> String {
        if let nw = error as? NWError {
            switch nw {
            case let .posix(code): return String(cString: strerror(code.rawValue))
            default: return nw.debugDescription
            }
        }
        return error.localizedDescription
    }

    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + pingInterval, repeating: pingInterval)
        timer.setEventHandler { [weak self] in self?.sendToStreams(SSEEvent.ping) }
        timer.resume()
        pingTimer = timer
    }

    // MARK: Event streams

    /// Sends an event to every open event stream. Safe from any thread.
    public func broadcast(_ event: SSEEvent) {
        let data = event.encoded()
        queue.async { [self] in sendToStreams(data) }
    }

    private func sendToStreams(_ data: Data) {
        for c in Array(streams.values) { c.sendStreamData(data) }
    }

    private func updateStreamCount() {
        let n = streams.count
        countLock.lock(); _eventStreamCount = n; countLock.unlock()
        streamCountHandler?(n)
    }

    // MARK: Connections

    static func host(of endpoint: NWEndpoint) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        var s = "\(host)"
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) } // drop IPv6 zone
        return s
    }

    static func isLoopback(_ ip: String?) -> Bool {
        guard let ip else { return false }
        return ip.hasPrefix("127.") || ip == "::1" || ip == "::ffff:127.0.0.1"
    }

    private func accept(_ nw: NWConnection) {
        let ip = Self.host(of: nw.endpoint)
        let loopback = Self.isLoopback(ip)
        let limit = loopback ? maxConnections : max(1, maxConnections - reservedLoopbackConnections)
        var allowed = !isStopped && listener != nil && connections.count < limit
        if allowed, !(loopback && exemptLoopbackFromPerIPLimit) {
            allowed = connections.values.filter { $0.remoteAddress == ip }.count < maxConnectionsPerIP
        }
        guard allowed else {
            nw.cancel()
            return
        }
        let c = Connection(nw: nw, server: self, remoteAddress: ip)
        connections[ObjectIdentifier(c)] = c
        c.start()
    }

    fileprivate func connectionClosed(_ c: Connection) {
        connections[ObjectIdentifier(c)] = nil
        if streams.removeValue(forKey: ObjectIdentifier(c)) != nil { updateStreamCount() }
        if dataStreams.removeValue(forKey: ObjectIdentifier(c)) != nil { updateDataStreamCounts() }
    }

    private func updateDataStreamCounts() {
        var counts: [String: Int] = [:]
        for entry in dataStreams.values { counts[entry.group, default: 0] += 1 }
        countLock.lock(); _dataStreamCounts = counts; countLock.unlock()
    }

    fileprivate func dispatch(_ request: HTTPRequest, on c: Connection) {
        let handler = handler
        Task {
            let response = await handler(request)
            self.queue.async { self.respond(response, to: request, on: c) }
        }
    }

    private func respond(_ response: HTTPResponse, to request: HTTPRequest, on c: Connection) {
        guard !c.isClosed else { return }
        let headOnly = request.method == "HEAD"
        switch response.body {
        case .empty, .data:
            c.sendFinal(response.serialized(headOnly: headOnly))
        case let .file(url, contentType):
            sendFile(url, contentType: contentType, response: response, request: request, on: c)
        case let .eventStream(initial):
            guard !headOnly else {
                c.sendFinal(response.headerBlock(contentLength: nil))
                return
            }
            guard streams.count < maxEventStreams else {
                c.sendFinal(HTTPResponse.error(.serviceUnavailable, code: "unavailable",
                                               message: "Too many live connections. Close another ScannerDeck tab and try again.")
                        .serialized())
                return
            }
            var out = response.headerBlock(contentLength: nil)
            out.append(SSEEvent.retry)
            for e in initial { out.append(e.encoded()) }
            c.isStream = true
            streams[ObjectIdentifier(c)] = c
            updateStreamCount()
            c.sendStreamData(out)
        case let .stream(body):
            startStream(body, response: response, headOnly: headOnly, on: c)
        }
    }

    // MARK: Long-lived streams

    private func startStream(_ body: HTTPStreamBody, response: HTTPResponse, headOnly: Bool, on c: Connection) {
        var r = response
        if r.header("Content-Type") == nil { r.setHeader("Content-Type", body.contentType) }
        let open = dataStreams.values.filter { $0.group == body.group }.count
        if !headOnly, r.status == .ok, let cap = body.maxConcurrent, open >= cap {
            c.sendFinal(HTTPResponse.error(.serviceUnavailable, code: "unavailable", message: body.busyMessage).serialized())
            return
        }
        guard !headOnly, r.allowsBody else {
            c.sendFinal(r.headerBlock(contentLength: nil))
            return
        }
        c.isStream = true
        dataStreams[ObjectIdentifier(c)] = (c, body.group)
        updateDataStreamCounts()
        c.send(r.headerBlock(contentLength: nil))
        let makeSource = body.makeSource
        let queue = queue
        c.streamTask = Task { [weak c] in
            let source = makeSource()
            var chunks = source.makeAsyncIterator()
            while let data = await chunks.next() {
                guard !data.isEmpty else { continue }
                var ok = false
                if let conn = c {
                    ok = await withCheckedContinuation { cont in
                        queue.async { conn.send(HTTPStreamBody.chunk(data)) { ok in cont.resume(returning: ok) } }
                    }
                }
                if !ok || Task.isCancelled {
                    // Leaving early. An AsyncStream only runs its `onTermination` when it's
                    // finished or its reader is cancelled *inside* `next()`; just dropping the
                    // iterator would leave the producer (e.g. a LiveAudioHub listener) subscribed
                    // forever. Cancel and ask once more so it terminates.
                    withUnsafeCurrentTask { $0?.cancel() }
                    _ = await chunks.next()
                    break
                }
            }
            // Source finished (or the client went away): end the chunked body.
            queue.async { [weak c] in
                guard let c, !c.isClosed else { return }
                c.sendFinal(HTTPStreamBody.lastChunk)
            }
        }
    }

    private func sendFile(_ url: URL, contentType: String, response: HTTPResponse, request: HTTPRequest, on c: Connection) {
        guard let handle = try? FileHandle(forReadingFrom: url), let end = try? handle.seekToEnd() else {
            c.sendFinal(HTTPResponse.text("Not found", status: .notFound).serialized())
            return
        }
        let length = Int(end)
        var r = response
        if r.header("Content-Type") == nil { r.setHeader("Content-Type", contentType) }
        r.setHeader("Accept-Ranges", "bytes")
        var start = 0, count = length
        if r.status == .ok {
            switch ByteRange.resolve(header: request.header("range"), length: length) {
            case .full:
                break
            case let .partial(range):
                r.status = .partialContent
                r.setHeader("Content-Range", ByteRange.contentRange(range, length: length))
                start = range.lowerBound
                count = range.count
            case .unsatisfiable:
                try? handle.close()
                var e = HTTPResponse(status: .rangeNotSatisfiable, headers: r.headers.filter {
                    $0.0.caseInsensitiveCompare("Content-Type") != .orderedSame
                })
                e.setHeader("Content-Range", "bytes */\(length)")
                c.sendFinal(e.headerBlock(contentLength: 0))
                return
            }
        }
        let head = r.headerBlock(contentLength: count)
        if request.method == "HEAD" || count == 0 {
            try? handle.close()
            c.sendFinal(head)
            return
        }
        c.send(head)
        do { try handle.seek(toOffset: UInt64(start)) } catch {
            try? handle.close()
            c.close()
            return
        }
        streamChunk(handle, remaining: count, on: c)
    }

    private func streamChunk(_ handle: FileHandle, remaining: Int, on c: Connection) {
        guard !c.isClosed else { try? handle.close(); return }
        let n = min(65536, remaining)
        guard n > 0, let chunk = try? handle.read(upToCount: n), !chunk.isEmpty else {
            try? handle.close()
            c.sendFinal(nil)
            return
        }
        let left = remaining - chunk.count
        c.send(chunk) { [weak self] ok in
            guard let self else { try? handle.close(); return }
            guard ok else { try? handle.close(); c.close(); return }
            if left > 0 {
                self.streamChunk(handle, remaining: left, on: c)
            } else {
                try? handle.close()
                c.sendFinal(nil)
            }
        }
    }

    // MARK: Connection

    fileprivate final class Connection: @unchecked Sendable {
        let nw: NWConnection
        weak var server: HTTPServer?
        private var parser = HTTPRequestParser()
        private var idleTimer: DispatchSourceTimer?
        private var sentContinue = false
        private var gotRequest = false
        private(set) var isClosed = false
        var isStream = false
        /// Reads the source of a `.stream` response; cancelled when the connection closes.
        var streamTask: Task<Void, Never>?
        private var pendingStreamBytes = 0
        private static let maxPendingStreamBytes = 2 * 1024 * 1024
        let remoteAddress: String?
        /// Sends not yet taken by the network stack, and a deadline for the next one to be.
        private var outstandingSends = 0
        private var writeTimer: DispatchSourceTimer?

        init(nw: NWConnection, server: HTTPServer, remoteAddress: String?) {
            self.nw = nw
            self.server = server
            self.remoteAddress = remoteAddress
        }

        /// (Re)arms the write deadline while sends are outstanding; closes if the client
        /// accepts nothing for `writeTimeout`.
        private func armWriteTimer() {
            guard let server, !isClosed else { return }
            if writeTimer == nil {
                let t = DispatchSource.makeTimerSource(queue: server.queue)
                t.setEventHandler { [weak self] in self?.close() }
                t.schedule(deadline: .now() + server.writeTimeout)
                t.resume()
                writeTimer = t
            } else {
                writeTimer?.schedule(deadline: .now() + server.writeTimeout)
            }
        }

        private func willSend() {
            outstandingSends += 1
            if outstandingSends == 1 { armWriteTimer() }
        }

        private func didSend() {
            outstandingSends -= 1
            if outstandingSends <= 0 {
                outstandingSends = 0
                writeTimer?.cancel()
                writeTimer = nil
            } else {
                armWriteTimer() // progress: push the deadline out
            }
        }

        private var queue: DispatchQueue? { server?.queue }

        func start() {
            guard let server else { return }
            nw.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
            nw.start(queue: server.queue)
            let timer = DispatchSource.makeTimerSource(queue: server.queue)
            timer.schedule(deadline: .now() + server.idleTimeout)
            timer.setEventHandler { [weak self] in
                guard let self, !self.gotRequest else { return }
                self.close()
            }
            timer.resume()
            idleTimer = timer
            receive()
        }

        private func receive() {
            nw.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self, !self.isClosed else { return }
                if self.gotRequest {
                    // After the request: only watch for the client going away.
                    if error != nil || (isComplete && self.isStream) { self.close(); return }
                    if isComplete { return }
                    self.receive()
                    return
                }
                if let data, !data.isEmpty {
                    switch self.parser.feed(data) {
                    case .needMore:
                        if self.parser.expectsContinue, !self.sentContinue {
                            self.sentContinue = true
                            self.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                        }
                    case var .request(req):
                        self.gotRequest = true
                        self.idleTimer?.cancel()
                        self.idleTimer = nil
                        req.remoteAddress = self.remoteAddress
                        self.server?.dispatch(req, on: self)
                        self.receive()
                        return
                    case let .failure(status):
                        self.gotRequest = true
                        let message: String
                        switch status.code {
                        case 413: message = "Request body too large."
                        case 431: message = "Request headers too large."
                        case 501: message = "Chunked request bodies aren't supported."
                        case 505: message = "Only HTTP/1.1 is supported."
                        default: message = "Malformed request."
                        }
                        self.sendFinal(HTTPResponse.error(status, message: message).serialized())
                        return
                    }
                }
                if isComplete || error != nil { self.close(); return }
                self.receive()
            }
        }

        func send(_ data: Data, completion: (@Sendable (Bool) -> Void)? = nil) {
            guard !isClosed else { completion?(false); return }
            willSend()
            nw.send(content: data, completion: .contentProcessed { [weak self] error in
                self?.didSend()
                completion?(error == nil)
            })
        }

        /// Sends the last bytes, half-closes, then cancels the connection.
        func sendFinal(_ data: Data?) {
            guard !isClosed else { return }
            willSend()
            nw.send(content: data, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { [weak self] _ in self?.close() })
        }

        func sendStreamData(_ data: Data) {
            guard !isClosed else { return }
            pendingStreamBytes += data.count
            if pendingStreamBytes > Self.maxPendingStreamBytes { close(); return } // client stopped reading
            let n = data.count
            willSend()
            nw.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.didSend()
                self.pendingStreamBytes -= n
                if error != nil { self.close() }
            })
        }

        func close() {
            guard !isClosed else { return }
            isClosed = true
            idleTimer?.cancel()
            idleTimer = nil
            writeTimer?.cancel()
            writeTimer = nil
            streamTask?.cancel()
            streamTask = nil
            nw.cancel()
            server?.connectionClosed(self)
        }
    }
}
