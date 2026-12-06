import Foundation
@testable import ScannerKit
import XCTest

/// `LiveAudioHub` served through `HTTPServer` the way the app serves `/api/audio/live`:
/// slow readers, many connect/disconnect cycles, framing under back-pressure.
final class LiveAudioHTTPTests: XCTestCase {
    private var servers: [HTTPServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers.removeAll()
        super.tearDown()
    }

    /// Publishes 100 ms of audio every `interval` until stopped, recording the slowest publish.
    final class Publisher: @unchecked Sendable {
        private let hub: LiveAudioHub
        private let lock = NSLock()
        private var stopped = false
        private var _maxPublish: TimeInterval = 0
        private var _published = 0

        init(hub: LiveAudioHub, interval: TimeInterval) {
            self.hub = hub
            let block = (0 ..< 1600).map { Float(sin(Double($0) * 0.1) * 0.3) }
            Thread.detachNewThread { [weak self] in
                while let self, !self.lock.withLock({ self.stopped }) {
                    let start = Date()
                    self.hub.publish(block)
                    let took = Date().timeIntervalSince(start)
                    self.lock.withLock {
                        self._maxPublish = max(self._maxPublish, took)
                        self._published += 1
                    }
                    Thread.sleep(forTimeInterval: interval)
                }
            }
        }

        func stop() { lock.withLock { stopped = true } }
        var maxPublish: TimeInterval { lock.withLock { _maxPublish } }
        var published: Int { lock.withLock { _published } }
    }

    private func start(hub: LiveAudioHub, writeTimeout: TimeInterval = 30) throws -> (HTTPServer, UInt16) {
        let server = HTTPServer(port: 0, loopbackOnly: true, maxConnections: 64, writeTimeout: writeTimeout,
                                maxConnectionsPerIP: 64) { _ in
            .stream(contentType: "audio/L16;rate=16000;channels=1", group: "audio", maxConcurrent: 8) {
                hub.subscribe().chunks
            }
        }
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

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Reads from a blocking socket until `count` bytes or EOF/timeout.
    private func read(_ fd: Int32, atLeast count: Int) -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while out.count < count {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buf[..<n])
        }
        return out
    }

    /// Parses a chunked body; returns the chunk sizes, or nil if the framing is broken.
    private func chunkSizes(_ body: Data) -> [Int]? {
        var sizes: [Int] = []
        var i = body.startIndex
        while true {
            guard let crlf = body[i...].firstRange(of: Data([13, 10])) else { return sizes } // partial tail
            guard let size = Int(String(decoding: body[i ..< crlf.lowerBound], as: UTF8.self), radix: 16) else { return nil }
            let dataStart = crlf.upperBound
            if body.endIndex < dataStart + size + 2 { return sizes } // partial chunk
            guard body[dataStart + size] == 13, body[dataStart + size + 1] == 10 else { return nil }
            sizes.append(size)
            if size == 0 { return sizes }
            i = dataStart + size + 2
        }
    }

    func testSlowReaderNeverBlocksThePublisherAndKeepsFraming() async throws {
        let hub = LiveAudioHub()
        let (server, port) = try start(hub: hub)
        // 10× real time, so a non-reading client falls far behind quickly.
        let publisher = Publisher(hub: hub, interval: 0.01)
        defer { publisher.stop() }

        let fd = try RawSocket.open(port: port)
        defer { close(fd) }
        var small: Int32 = 4096
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &small, socklen_t(MemoryLayout<Int32>.size))
        _ = RawSocket.send(fd, "GET /api/audio/live HTTP/1.1\r\nHost: x\r\n\r\n")
        let head = read(fd, atLeast: 1)
        XCTAssertTrue(String(decoding: head, as: UTF8.self).hasPrefix("HTTP/1.1 200 OK\r\n"))
        await waitUntil { hub.listenerCount == 1 }

        // Don't read for 2 s (≈ 20 s of audio published).
        let before = publisher.published
        try await Task.sleep(for: .seconds(2))
        XCTAssertGreaterThan(publisher.published - before, 100, "publisher kept going")
        XCTAssertLessThan(publisher.maxPublish, 0.05, "publish waited on the slow client")
        XCTAssertEqual(hub.listenerCount, 1)
        XCTAssertEqual(server.streamCount(group: "audio"), 1)

        // Catch up: everything that arrives is whole 3200-byte chunks in valid framing.
        var all = head
        all.append(read(fd, atLeast: 200_000))
        let text = all
        guard let split = text.firstRange(of: Data("\r\n\r\n".utf8)) else { return XCTFail("no header end") }
        let sizes = try XCTUnwrap(chunkSizes(Data(text[split.upperBound...])), "chunk framing broken")
        XCTAssertGreaterThan(sizes.count, 20)
        XCTAssertEqual(Set(sizes), [3200])

        close(fd)
        await waitUntil { hub.listenerCount == 0 && server.streamCount(group: "audio") == 0 }
        XCTAssertEqual(hub.listenerCount, 0)
        XCTAssertEqual(server.streamCount(group: "audio"), 0)
    }

    func testClientThatStopsReadingIsDisconnectedAfterWriteTimeout() async throws {
        let hub = LiveAudioHub()
        let (server, port) = try start(hub: hub, writeTimeout: 1)
        let publisher = Publisher(hub: hub, interval: 0.002) // ~50× real time: fills the socket buffers fast
        defer { publisher.stop() }
        let fd = try RawSocket.open(port: port)
        defer { close(fd) }
        var small: Int32 = 2048
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &small, socklen_t(MemoryLayout<Int32>.size))
        _ = RawSocket.send(fd, "GET /api/audio/live HTTP/1.1\r\nHost: x\r\n\r\n")
        await waitUntil { hub.listenerCount == 1 }
        XCTAssertEqual(hub.listenerCount, 1)
        // Never read: the server must give up and release the hub subscription.
        await waitUntil(15) { hub.listenerCount == 0 && server.streamCount(group: "audio") == 0 }
        XCTAssertEqual(hub.listenerCount, 0, "stalled client still subscribed")
        XCTAssertEqual(server.streamCount(group: "audio"), 0)
    }

    func testManyConnectDisconnectCyclesLeaveNoListeners() async throws {
        let hub = LiveAudioHub()
        let (server, port) = try start(hub: hub)
        let publisher = Publisher(hub: hub, interval: 0.02)
        defer { publisher.stop() }
        for i in 0 ..< 150 {
            let fd = try RawSocket.open(port: port)
            _ = RawSocket.send(fd, "GET /api/audio/live HTTP/1.1\r\nHost: x\r\n\r\n")
            switch i % 3 {
            case 0: _ = read(fd, atLeast: 4000) // headers + at least one chunk
            case 1: _ = read(fd, atLeast: 1) // headers only
            default: break // gone before the response
            }
            close(fd)
            if i % 25 == 24 {
                // Never more open than the cap allows.
                XCTAssertLessThanOrEqual(server.streamCount(group: "audio"), 8)
            }
        }
        await waitUntil(10) { hub.listenerCount == 0 && server.streamCount(group: "audio") == 0 }
        XCTAssertEqual(hub.listenerCount, 0, "hub subscriptions leaked")
        XCTAssertEqual(server.streamCount(group: "audio"), 0, "stream slots leaked")

        // Still serves a fresh listener afterwards.
        let fd = try RawSocket.open(port: port)
        defer { close(fd) }
        _ = RawSocket.send(fd, "GET /api/audio/live HTTP/1.1\r\nHost: x\r\n\r\n")
        let reply = read(fd, atLeast: 4000)
        XCTAssertTrue(String(decoding: reply.prefix(17), as: UTF8.self).hasPrefix("HTTP/1.1 200 OK"))
        XCTAssertGreaterThanOrEqual(reply.count, 4000)
    }
}
