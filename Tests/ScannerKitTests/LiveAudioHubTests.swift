import Foundation
@testable import ScannerKit
import XCTest

final class LiveAudioHubTests: XCTestCase {
    private func collect(_ sub: LiveAudioSubscription) async -> [Data] {
        var out: [Data] = []
        for await chunk in sub.chunks { out.append(chunk) }
        return out
    }

    func testFanOutInHundredMillisecondChunks() async {
        let hub = LiveAudioHub()
        XCTAssertEqual(hub.chunkSamples, 1600)
        let a = hub.subscribe(), b = hub.subscribe()
        XCTAssertEqual(hub.listenerCount, 2)
        hub.publish([Float](repeating: 0.5, count: 2000))
        hub.publish([Float](repeating: -0.5, count: 1200)) // completes chunk 2
        hub.publish([Float](repeating: 0, count: 100)) // pending
        a.cancel(); b.cancel()
        let ca = await collect(a), cb = await collect(b)
        XCTAssertEqual(ca, cb)
        XCTAssertEqual(ca.map(\.count), [3200, 3200])
        XCTAssertEqual(Set(AudioPCM.int16(pcm16LE: ca[0])), [AudioPCM.int16(0.5)])
        let second = AudioPCM.int16(pcm16LE: ca[1])
        XCTAssertEqual(Set(second[0 ..< 400]), [AudioPCM.int16(0.5)])
        XCTAssertEqual(Set(second[400...]), [AudioPCM.int16(-0.5)])
        XCTAssertEqual(hub.listenerCount, 0)
    }

    func testSlowSubscriberDropsOldest() async {
        let hub = LiveAudioHub(chunkDuration: 0.01, bufferedChunks: 3) // 160-sample chunks
        let slow = hub.subscribe()
        for i in 0 ..< 10 { hub.publish([Float](repeating: Float(i) / 10, count: 160)) }
        XCTAssertEqual(slow.droppedChunks, 7)
        slow.cancel()
        let got = await collect(slow).map { AudioPCM.int16(pcm16LE: $0)[0] }
        XCTAssertEqual(got, [7, 8, 9].map { AudioPCM.int16(Float($0) / 10) }, "newest chunks kept")
    }

    func testNoListenersDoesNotBuffer() async {
        let hub = LiveAudioHub()
        hub.publish([Float](repeating: 1, count: 1000))
        let sub = hub.subscribe()
        hub.publish([Float](repeating: 0, count: 1600))
        sub.cancel()
        let chunks = await collect(sub)
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(Set(AudioPCM.int16(pcm16LE: chunks[0])), [0], "samples from before the first listener are dropped")
    }

    func testTaskCancellationUnsubscribes() async throws {
        let hub = LiveAudioHub()
        let sub = hub.subscribe()
        let task = Task { await collect(sub) }
        hub.publish([Float](repeating: 0.1, count: 1600))
        XCTAssertEqual(hub.listenerCount, 1)
        task.cancel()
        _ = await task.value
        for _ in 0 ..< 100 where hub.listenerCount > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(hub.listenerCount, 0)
    }

    func testFinishAllEndsStreams() async {
        let hub = LiveAudioHub()
        let sub = hub.subscribe()
        hub.finishAll()
        XCTAssertEqual(hub.listenerCount, 0)
        let chunks = await collect(sub)
        XCTAssertEqual(chunks, [])
    }

    func testConcurrentPublishSubscribeCancel() async {
        let hub = LiveAudioHub(bufferedChunks: 4)
        let keeper = hub.subscribe()
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            if i % 4 == 0 {
                hub.subscribe().cancel()
            } else {
                hub.publish([Float](repeating: 0.2, count: 400))
            }
            _ = hub.listenerCount
        }
        XCTAssertEqual(hub.listenerCount, 1)
        keeper.cancel()
        let chunks = await collect(keeper)
        XCTAssertEqual(chunks.count, 4)
        XCTAssertTrue(chunks.allSatisfy { $0.count == 3200 })
        XCTAssertEqual(keeper.droppedChunks, 150 * 400 / 1600 - 4)
    }
}
