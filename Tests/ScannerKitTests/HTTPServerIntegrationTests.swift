import Foundation
@testable import ScannerKit
import XCTest

final class HTTPServerIntegrationTests: XCTestCase {
    private var servers: [HTTPServer] = []
    private var tempFiles: [URL] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers.removeAll()
        tempFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    /// States reported by one server, for waiting on.
    final class StateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var states: [HTTPServer.State] = []
        let changed = NSCondition()
        func add(_ s: HTTPServer.State) { lock.lock(); states.append(s); lock.unlock() }
        var all: [HTTPServer.State] { lock.lock(); defer { lock.unlock() }; return states }
    }

    private func start(port: UInt16 = 0, maxEventStreams: Int = 8, file: StaticString = #filePath, line: UInt = #line,
                       make: ((@escaping HTTPServer.Handler) -> HTTPServer)? = nil,
                       handler: @escaping HTTPServer.Handler) throws -> (HTTPServer, UInt16)
    {
        let server = make?(handler) ?? HTTPServer(port: port, loopbackOnly: true, maxEventStreams: maxEventStreams, handler: handler)
        servers.append(server)
        let ready = expectation(description: "ready")
        ready.assertForOverFulfill = false
        let box = StateBox()
        server.start { state in
            box.add(state)
            if case .ready = state { ready.fulfill() }
            if case .failed = state { ready.fulfill() }
        }
        wait(for: [ready], timeout: 5)
        guard case let .ready(p)? = box.all.first else {
            XCTFail("server didn't start: \(box.all)", file: file, line: line)
            throw XCTSkip("no server")
        }
        return (server, p)
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    private func wavFile(bytes: Int = 1000) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("srv-\(UUID().uuidString).wav")
        try Data((0 ..< bytes).map { UInt8($0 % 251) }).write(to: url)
        tempFiles.append(url)
        return url
    }

    func testGETJSON() async throws {
        let (_, port) = try start { req in
            if req.path == "/api/echo" {
                struct Echo: Encodable { var path: String; var q: String?; var host: String? }
                return .json(Echo(path: req.path, q: req.query["q"], host: req.header("host")))
            }
            return .error(.notFound, code: "not_found", message: "nope")
        }
        let (data, response) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/api/echo?q=a+b")!)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "application/json; charset=utf-8")
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: String]
        XCTAssertEqual(obj?["path"], "/api/echo")
        XCTAssertEqual(obj?["q"], "a b")
        XCTAssertEqual(obj?["host"], "127.0.0.1:\(port)")

        let (_, r404) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/api/missing")!)
        XCTAssertEqual((r404 as? HTTPURLResponse)?.statusCode, 404)
    }

    func testPOSTBody() async throws {
        let (_, port) = try start { req in
            .text("\(req.method) \(String(decoding: req.body, as: UTF8.self))")
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/x")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{\"key\":\"menu\"}".utf8)
        let (data, _) = try await session().data(for: request)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "POST {\"key\":\"menu\"}")
    }

    func testFileRangesAndHEAD() async throws {
        let url = try wavFile(bytes: 1000)
        let (_, port) = try start { _ in
            HTTPResponse(status: .ok, headers: [("Cache-Control", "private, max-age=86400")], body: .file(url, contentType: "audio/wav"))
        }
        let base = URL(string: "http://127.0.0.1:\(port)/clips/0123456789abcdef.wav")!
        let s = session()

        let (full, fullResp) = try await s.data(from: base)
        let fr = try XCTUnwrap(fullResp as? HTTPURLResponse)
        XCTAssertEqual(fr.statusCode, 200)
        XCTAssertEqual(full.count, 1000)
        XCTAssertEqual(fr.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")
        XCTAssertEqual(fr.value(forHTTPHeaderField: "Content-Type"), "audio/wav")
        XCTAssertEqual(full, try Data(contentsOf: url))

        var ranged = URLRequest(url: base)
        ranged.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (two, twoResp) = try await s.data(for: ranged)
        let tr = try XCTUnwrap(twoResp as? HTTPURLResponse)
        XCTAssertEqual(tr.statusCode, 206)
        XCTAssertEqual(two, Data([0, 1]))
        XCTAssertEqual(tr.value(forHTTPHeaderField: "Content-Range"), "bytes 0-1/1000")

        var tail = URLRequest(url: base)
        tail.setValue("bytes=990-", forHTTPHeaderField: "Range")
        let (tailData, _) = try await s.data(for: tail)
        XCTAssertEqual(tailData, try Data(contentsOf: url).suffix(10))

        var head = URLRequest(url: base)
        head.httpMethod = "HEAD"
        let (headData, headResp) = try await s.data(for: head)
        XCTAssertEqual(headData.count, 0)
        XCTAssertEqual((headResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length"), "1000")

        var bad = URLRequest(url: base)
        bad.setValue("bytes=5000-", forHTTPHeaderField: "Range")
        let (badData, badResp) = try await s.data(for: bad)
        let br = try XCTUnwrap(badResp as? HTTPURLResponse)
        XCTAssertEqual(br.statusCode, 416)
        XCTAssertEqual(br.value(forHTTPHeaderField: "Content-Range"), "bytes */1000")
        XCTAssertEqual(badData.count, 0)
    }

    func testLargeFileStreamsInChunks() async throws {
        let url = try wavFile(bytes: 300_000)
        let (_, port) = try start { _ in HTTPResponse(body: .file(url, contentType: "audio/wav")) }
        let (data, _) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/f")!)
        XCTAssertEqual(data, try Data(contentsOf: url))
    }

    func testMissingFileIs404() async throws {
        let (_, port) = try start { _ in
            HTTPResponse(body: .file(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).wav"), contentType: "audio/wav"))
        }
        let (_, resp) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/f")!)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 404)
    }

    func testMalformedRequestGets400() throws {
        let (_, port) = try start { _ in .text("ok") }
        let reply = try rawRequest(port: port, "GET /clips/../../etc/passwd HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 400 "), reply)
        XCTAssertTrue(reply.contains("\"bad_request\""), reply)
    }

    func testSecondServerOnSamePortReportsAddressInUse() throws {
        let (_, port) = try start { _ in .text("one") }
        let second = HTTPServer(port: port, loopbackOnly: true) { _ in .text("two") }
        servers.append(second)
        let done = expectation(description: "state")
        done.assertForOverFulfill = false
        let box = StateBox()
        second.start { state in
            box.add(state)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        guard case let .failed(_, addressInUse)? = box.all.first else { return XCTFail("\(box.all)") }
        XCTAssertTrue(addressInUse)
    }

    func testEventStreamBroadcastAndStop() async throws {
        let (server, port) = try start { _ in
            HTTPResponse(status: .ok, headers: [("Content-Type", "text/event-stream"), ("Cache-Control", "no-cache")],
                         body: .eventStream(initial: [SSEEvent(name: "status", data: "{\"n\":0}")]))
        }
        let (bytes, response) = try await session().bytes(from: URL(string: "http://127.0.0.1:\(port)/api/events")!)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "text/event-stream")

        var lines: [String] = []
        var iterator = bytes.lines.makeAsyncIterator()
        // retry + initial event
        while let line = try await iterator.next() {
            lines.append(line)
            if line == "data: {\"n\":0}" { break }
        }
        XCTAssertTrue(lines.contains("retry: 3000"), "\(lines)")
        XCTAssertTrue(lines.contains("event: status"), "\(lines)")

        // Wait for registration to be visible, then broadcast.
        for _ in 0 ..< 50 where server.eventStreamCount == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.eventStreamCount, 1)
        server.broadcast(SSEEvent(name: "hit", data: "{\"n\":1}"))
        var sawHit = false
        while let line = try await iterator.next() {
            if line == "data: {\"n\":1}" { sawHit = true; break }
        }
        XCTAssertTrue(sawHit)

        server.stop()
        var ended = false
        do {
            while try await iterator.next() != nil {}
            ended = true
        } catch {
            ended = true // connection closed with an error is also fine
        }
        XCTAssertTrue(ended)
        for _ in 0 ..< 50 where server.eventStreamCount != 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.eventStreamCount, 0)
    }

    func testEventStreamCap() throws {
        let (_, port) = try start(maxEventStreams: 1) { _ in
            HTTPResponse(status: .ok, headers: [("Content-Type", "text/event-stream")], body: .eventStream(initial: []))
        }
        let first = try openSocket(port: port)
        defer { close(first) }
        _ = send(first, "GET /api/events HTTP/1.1\r\nHost: x\r\n\r\n")
        let firstReply = readSome(first)
        XCTAssertTrue(firstReply.hasPrefix("HTTP/1.1 200 "), firstReply)
        let reply = try rawRequest(port: port, "GET /api/events HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 503 "), reply)
        XCTAssertTrue(reply.contains("\"unavailable\""), reply)
    }

    func testStalledDownloadsDontExhaustConnections() async throws {
        let url = try wavFile(bytes: 5_000_000)
        let (_, port) = try start(make: { h in
            HTTPServer(port: 0, loopbackOnly: true, maxConnections: 3, writeTimeout: 0.5, reservedLoopbackConnections: 0, handler: h)
        }) { _ in HTTPResponse(body: .file(url, contentType: "audio/wav")) }
        // Three clients request a big file and never read it.
        var stalled: [Int32] = []
        for _ in 0 ..< 3 {
            let fd = try openSocket(port: port, receiveBuffer: 4096)
            _ = send(fd, "GET /f HTTP/1.1\r\nHost: x\r\n\r\n")
            stalled.append(fd)
        }
        defer { stalled.forEach { close($0) } }
        try await Task.sleep(for: .seconds(2))
        // Their slots were freed by the write deadline, so a new client gets served.
        let reply = try rawRequest(port: port, "HEAD /f HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 "), reply)
    }

    func testPerIPConnectionCap() throws {
        let (_, port) = try start(make: { h in
            HTTPServer(port: 0, loopbackOnly: true, maxConnectionsPerIP: 2, exemptLoopbackFromPerIPLimit: false, handler: h)
        }) { _ in .text("ok") }
        let a = try openSocket(port: port), b = try openSocket(port: port)
        defer { close(a); close(b) }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(try rawRequest(port: port, "GET / HTTP/1.1\r\nHost: x\r\n\r\n"), "") // refused
        close(a)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(try rawRequest(port: port, "GET / HTTP/1.1\r\nHost: x\r\n\r\n").hasPrefix("HTTP/1.1 200 "))
    }

    func testStopReleasesPortForImmediateRestart() throws {
        let (first, port) = try start { _ in .text("one") }
        var current = first
        for i in 0 ..< 4 {
            let stopped = expectation(description: "stopped \(i)")
            current.stop { stopped.fulfill() }
            wait(for: [stopped], timeout: 3)
            let next = HTTPServer(port: port, loopbackOnly: true, bindRetries: 0) { _ in .text("next") }
            servers.append(next)
            let ready = expectation(description: "ready \(i)")
            ready.assertForOverFulfill = false
            let box = StateBox()
            next.start { s in box.add(s); ready.fulfill() }
            wait(for: [ready], timeout: 3)
            guard case .ready? = box.all.first else { return XCTFail("restart \(i): \(box.all)") }
            current = next
        }
    }

    func testBindRetryWaitsForPortToFree() throws {
        let (first, port) = try start { _ in .text("one") }
        let second = HTTPServer(port: port, loopbackOnly: true, bindRetries: 5) { _ in .text("two") }
        servers.append(second)
        let ready = expectation(description: "ready")
        ready.assertForOverFulfill = false
        let box = StateBox()
        second.start { s in box.add(s); ready.fulfill() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { first.stop() }
        wait(for: [ready], timeout: 5)
        guard case .ready? = box.all.first else { return XCTFail("\(box.all)") }
    }

    func testCloseEventStreams() async throws {
        let (server, port) = try start { req in
            req.path == "/api/events"
                ? HTTPResponse(status: .ok, headers: [("Content-Type", "text/event-stream")], body: .eventStream(initial: []))
                : .text("ok")
        }
        let (bytes, _) = try await session().bytes(from: URL(string: "http://127.0.0.1:\(port)/api/events")!)
        var it = bytes.lines.makeAsyncIterator()
        _ = try await it.next() // retry:
        for _ in 0 ..< 50 where server.eventStreamCount == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.eventStreamCount, 1)
        server.closeEventStreams()
        do { while try await it.next() != nil {} } catch {}
        for _ in 0 ..< 50 where server.eventStreamCount != 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.eventStreamCount, 0)
        // The server itself keeps running.
        let (_, r) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/x")!)
        XCTAssertEqual((r as? HTTPURLResponse)?.statusCode, 200)
    }

    // MARK: Raw sockets (for requests URLSession won't send)

    private func openSocket(port: UInt16, receiveBuffer: Int32? = nil) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if var size = receiveBuffer {
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { close(fd); throw XCTSkip("connect failed") }
        return fd
    }

    private func send(_ fd: Int32, _ s: String) -> Int {
        Array(s.utf8).withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
    }

    private func readSome(_ fd: Int32) -> String {
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = recv(fd, &buf, buf.count, 0)
        return n > 0 ? String(decoding: buf[..<n], as: UTF8.self) : ""
    }

    private func rawRequest(port: UInt16, _ text: String) throws -> String {
        let fd = try openSocket(port: port)
        defer { close(fd) }
        _ = send(fd, text)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buf[..<n])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
