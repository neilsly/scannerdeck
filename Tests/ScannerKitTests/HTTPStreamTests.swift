import Foundation
@testable import ScannerKit
import XCTest

/// Integration tests for `HTTPResponse.Body.stream` (long-lived chunked responses).
final class HTTPStreamTests: XCTestCase {
    private var servers: [HTTPServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers.removeAll()
        super.tearDown()
    }

    /// Thread-safe flags/counters set from stream sources.
    final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var _made = 0
        private var _terminated = 0
        func made() { lock.lock(); _made += 1; lock.unlock() }
        func terminated() { lock.lock(); _terminated += 1; lock.unlock() }
        var madeCount: Int { lock.lock(); defer { lock.unlock() }; return _made }
        var terminatedCount: Int { lock.lock(); defer { lock.unlock() }; return _terminated }
    }

    private func start(_ handler: @escaping HTTPServer.Handler) throws -> (HTTPServer, UInt16) {
        let server = HTTPServer(port: 0, loopbackOnly: true, handler: handler)
        servers.append(server)
        let ready = expectation(description: "ready")
        ready.assertForOverFulfill = false
        let box = HTTPServerIntegrationTests.StateBox()
        server.start { state in
            box.add(state)
            ready.fulfill()
        }
        wait(for: [ready], timeout: 5)
        guard case let .ready(p)? = box.all.first else { throw XCTSkip("server didn't start: \(box.all)") }
        return (server, p)
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        return URLSession(configuration: config)
    }

    /// A source that yields `count` numbered chunks then finishes.
    private static func numbered(_ count: Int, probe: Probe) -> @Sendable () -> AsyncStream<Data> {
        {
            probe.made()
            return AsyncStream { cont in
                cont.onTermination = { _ in probe.terminated() }
                for i in 0 ..< count { cont.yield(Data(repeating: UInt8(i % 256), count: 1000 + i)) }
                cont.finish()
            }
        }
    }

    /// A source that yields a chunk every 20 ms until terminated.
    private static func endless(probe: Probe) -> @Sendable () -> AsyncStream<Data> {
        {
            probe.made()
            return AsyncStream(bufferingPolicy: .bufferingNewest(8)) { cont in
                let task = Task {
                    var i: UInt8 = 0
                    while !Task.isCancelled {
                        cont.yield(Data(repeating: i, count: 320))
                        i &+= 1
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
                cont.onTermination = { _ in
                    task.cancel()
                    probe.terminated()
                }
            }
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testClientReceivesBytesInOrder() async throws {
        let probe = Probe()
        let (server, port) = try start { _ in
            .stream(contentType: "audio/L16;rate=16000;channels=1", group: "audio", source: Self.numbered(50, probe: probe))
        }
        let (data, response) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/api/audio/live")!)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "audio/L16;rate=16000;channels=1")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        XCTAssertNil(http.value(forHTTPHeaderField: "Content-Length"))
        var expected = Data()
        for i in 0 ..< 50 { expected.append(Data(repeating: UInt8(i), count: 1000 + i)) }
        XCTAssertEqual(data, expected)
        XCTAssertEqual(probe.madeCount, 1)
        await waitUntil { probe.terminatedCount == 1 && server.streamCount(group: "audio") == 0 }
        XCTAssertEqual(probe.terminatedCount, 1)
        XCTAssertEqual(server.streamCount(group: "audio"), 0)
    }

    func testChunkedWireFormat() throws {
        let (_, port) = try start { _ in
            .stream(contentType: "application/octet-stream") {
                AsyncStream { cont in
                    cont.yield(Data("hello".utf8))
                    cont.yield(Data()) // skipped: an empty chunk would end the body
                    cont.yield(Data(repeating: 0x41, count: 26))
                    cont.finish()
                }
            }
        }
        let reply = try RawSocket.request(port: port, "GET /s HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 OK\r\n"), reply)
        XCTAssertTrue(reply.contains("Transfer-Encoding: chunked\r\n"), reply)
        XCTAssertTrue(reply.contains("Connection: close\r\n"), reply)
        XCTAssertFalse(reply.contains("Content-Length"), reply)
        XCTAssertTrue(reply.hasSuffix("\r\n\r\n5\r\nhello\r\n1a\r\n" + String(repeating: "A", count: 26) + "\r\n0\r\n\r\n"), reply)
    }

    func testHEADSendsHeadersOnlyAndNeverStartsTheSource() throws {
        let probe = Probe()
        let (_, port) = try start { _ in .stream(contentType: "audio/L16;rate=16000;channels=1", source: Self.endless(probe: probe)) }
        let reply = try RawSocket.request(port: port, "HEAD /api/audio/live HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 OK\r\n"), reply)
        XCTAssertTrue(reply.contains("Content-Type: audio/L16;rate=16000;channels=1\r\n"), reply)
        XCTAssertTrue(reply.contains("Cache-Control: no-store\r\n"), reply)
        XCTAssertTrue(reply.hasSuffix("\r\n\r\n"), reply)
        XCTAssertEqual(probe.madeCount, 0)
    }

    func testClientDisconnectTerminatesSource() async throws {
        let probe = Probe()
        let (server, port) = try start { _ in .stream(contentType: "audio/L16", group: "audio", source: Self.endless(probe: probe)) }
        let fd = try RawSocket.open(port: port)
        _ = RawSocket.send(fd, "GET /api/audio/live HTTP/1.1\r\nHost: x\r\n\r\n")
        var received = 0
        while received < 2000 {
            let n = RawSocket.readBytes(fd)
            if n == 0 { break }
            received += n
        }
        XCTAssertGreaterThanOrEqual(received, 2000)
        XCTAssertEqual(server.streamCount(group: "audio"), 1)
        XCTAssertEqual(probe.terminatedCount, 0)
        close(fd)
        await waitUntil { probe.terminatedCount == 1 && server.streamCount(group: "audio") == 0 }
        XCTAssertEqual(probe.terminatedCount, 1, "source wasn't released after the client went away")
        XCTAssertEqual(server.streamCount(group: "audio"), 0)
    }

    func testURLSessionCancelTerminatesSource() async throws {
        let probe = Probe()
        let (server, port) = try start { _ in .stream(contentType: "audio/L16", group: "audio", source: Self.endless(probe: probe)) }
        let task = Task {
            let (bytes, _) = try await session().bytes(from: URL(string: "http://127.0.0.1:\(port)/live")!)
            var n = 0
            for try await _ in bytes { n += 1; if n >= 1000 { break } }
            return n
        }
        let n = try await task.value
        XCTAssertEqual(n, 1000)
        await waitUntil { probe.terminatedCount == 1 }
        XCTAssertEqual(probe.terminatedCount, 1)
        await waitUntil { server.streamCount(group: "audio") == 0 }
        XCTAssertEqual(server.streamCount(group: "audio"), 0)
    }

    func testConcurrencyCapPerGroup() async throws {
        let probe = Probe()
        let (server, port) = try start { req in
            req.path == "/other"
                ? .stream(contentType: "text/plain", group: "other", maxConcurrent: 1, source: Self.endless(probe: probe))
                : .stream(contentType: "audio/L16", group: "audio", maxConcurrent: 1, busyMessage: "Too many listeners.",
                          source: Self.endless(probe: probe))
        }
        let first = try RawSocket.open(port: port)
        _ = RawSocket.send(first, "GET /live HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(RawSocket.read(first).hasPrefix("HTTP/1.1 200 "))
        await waitUntil { server.streamCount(group: "audio") == 1 }

        let busy = try RawSocket.request(port: port, "GET /live HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(busy.hasPrefix("HTTP/1.1 503 "), busy)
        XCTAssertTrue(busy.contains("\"unavailable\""), busy)
        XCTAssertTrue(busy.contains("Too many listeners."), busy)
        // HEAD isn't counted against the cap, and other groups have their own.
        XCTAssertTrue(try RawSocket.request(port: port, "HEAD /live HTTP/1.1\r\nHost: x\r\n\r\n").hasPrefix("HTTP/1.1 200 "))
        let other = try RawSocket.open(port: port)
        defer { close(other) }
        _ = RawSocket.send(other, "GET /other HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(RawSocket.read(other).hasPrefix("HTTP/1.1 200 "))
        XCTAssertEqual(probe.madeCount, 2)

        close(first)
        await waitUntil { server.streamCount(group: "audio") == 0 }
        let again = try RawSocket.open(port: port)
        defer { close(again) }
        _ = RawSocket.send(again, "GET /live HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(RawSocket.read(again).hasPrefix("HTTP/1.1 200 "))
    }

    func testServerStopAndCloseStreamsTerminateSources() async throws {
        let probe = Probe()
        let (server, port) = try start { _ in .stream(contentType: "audio/L16", group: "audio", source: Self.endless(probe: probe)) }
        let a = try RawSocket.open(port: port)
        defer { close(a) }
        _ = RawSocket.send(a, "GET /live HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(RawSocket.read(a).hasPrefix("HTTP/1.1 200 "))
        await waitUntil { server.streamCount(group: "audio") == 1 }
        server.closeStreams(group: "audio")
        await waitUntil { probe.terminatedCount == 1 }
        XCTAssertEqual(probe.terminatedCount, 1)

        let b = try RawSocket.open(port: port)
        defer { close(b) }
        _ = RawSocket.send(b, "GET /live HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertTrue(RawSocket.read(b).hasPrefix("HTTP/1.1 200 "))
        server.stop()
        await waitUntil { probe.terminatedCount == 2 }
        XCTAssertEqual(probe.terminatedCount, 2)
        XCTAssertEqual(server.streamCount(group: "audio"), 0)
    }

    func testErrorStatusFromHandlerIsNotAStream() async throws {
        // The glue answers 409/503 itself with a normal JSON error; make sure that still works
        // alongside streams on the same server.
        let (_, port) = try start { req in
            req.query["busy"] != nil
                ? .error(.conflict, code: "audio_not_running", message: "Audio isn't running.")
                : .stream(contentType: "audio/L16") { AsyncStream { $0.finish() } }
        }
        let (data, resp) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/live?busy=1")!)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 409)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("audio_not_running"))
        let (empty, ok) = try await session().data(from: URL(string: "http://127.0.0.1:\(port)/live")!)
        XCTAssertEqual((ok as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(empty.count, 0)
    }
}

/// Minimal blocking socket helpers for requests URLSession can't express.
enum RawSocket {
    static func open(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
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

    static func send(_ fd: Int32, _ s: String) -> Int {
        Array(s.utf8).withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
    }

    /// Number of bytes received by one recv (0 on EOF/timeout).
    static func readBytes(_ fd: Int32) -> Int {
        var buf = [UInt8](repeating: 0, count: 8192)
        return max(0, recv(fd, &buf, buf.count, 0))
    }

    static func read(_ fd: Int32) -> String {
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = recv(fd, &buf, buf.count, 0)
        return n > 0 ? String(decoding: buf[..<n], as: UTF8.self) : ""
    }

    static func request(port: UInt16, _ text: String) throws -> String {
        let fd = try open(port: port)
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
