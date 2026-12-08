import Combine
import Foundation
import ScannerKit

/// Watches the stores and pushes Server-Sent Events to web clients (docs/WEB_PLAN.md §2.11).
///
/// `@Published` publishers emit during `willSet`, so sinks either use the emitted value or hop
/// with `receive(on:)` before reading the store again.
@MainActor
final class WebEventHub {
    private let server: HTTPServer
    private unowned let api: WebAPI
    private var subscriptions = Set<AnyCancellable>()

    // Hits
    private var lastHeadID: UUID?
    private var lastHeadEnd: Date?
    private var lastUpdateSent = Date.distantPast
    private var pendingUpdate: DispatchWorkItem?

    // Console
    private var lastSentSeq = 0
    private var previousMaxSeq = 0
    private var pendingConsole: DispatchWorkItem?

    init(server: HTTPServer, api: WebAPI) {
        self.server = server
        self.api = api
        let scanner = api.scanner, activity = api.activity, favorites = api.favorites

        lastHeadID = scanner.hits.first?.id
        lastHeadEnd = scanner.hits.first?.end
        lastSentSeq = scanner.console.last?.seq ?? 0
        previousMaxSeq = lastSentSeq

        func signal<P: Publisher>(_ p: P) -> AnyPublisher<Void, Never> where P.Failure == Never {
            p.map { _ in () }.eraseToAnyPublisher()
        }

        Publishers.MergeMany([
            signal(scanner.$info), signal(scanner.$menu), signal(scanner.$state), signal(scanner.$model), signal(scanner.$firmware),
            signal(scanner.$availablePorts), signal(scanner.$selectedPort), signal(scanner.$usbSwitch),
            signal(scanner.$lastError), signal(scanner.$idSearchLost), signal(scanner.$massStorageUntil), signal(scanner.$lastUpdate),
        ])
        .receive(on: DispatchQueue.main)
        .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] in
            guard let self, self.hasClients, let e = self.api.statusEvent() else { return }
            self.server.broadcast(e)
        }
        .store(in: &subscriptions)

        scanner.$hits
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.hitsChanged()
                self?.sendNewClips()
            }
            .store(in: &subscriptions)
        sentExtras = Dictionary(scanner.hits.prefix(200).map { ($0.id, Self.extras($0)) }) { a, _ in a }

        if let audio = api.audio {
            // State changes go out at once; the level (~15 Hz from the meter) at most 5×/s.
            Publishers.MergeMany([
                signal(audio.$isRunning), signal(audio.$permission), signal(audio.$device), signal(audio.$record),
                signal(audio.$isRecordingCall), signal(audio.$lastError),
            ])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.sendAudio() }
            .store(in: &subscriptions)
            audio.meter.$level
                .receive(on: DispatchQueue.main)
                .throttle(for: .milliseconds(200), scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self] _ in self?.sendAudio() }
                .store(in: &subscriptions)
            // Listeners can't keep a stream open while nothing is captured; the page retries.
            audio.$isRunning
                .removeDuplicates()
                .filter { !$0 }
                .sink { [weak self] _ in self?.server.closeStreams(group: WebAPI.audioStreamGroup) }
                .store(in: &subscriptions)
        }

        scanner.$console
            .sink { [weak self] lines in self?.consoleChanged(lines) }
            .store(in: &subscriptions)

        Publishers.MergeMany([
            signal(activity.$summaries), signal(activity.$catalogs), signal(activity.$rrSystemIDs),
            signal(activity.$recording), signal(activity.$busy), signal(activity.$matchProblems),
        ])
        .receive(on: DispatchQueue.main)
        .throttle(for: .seconds(2), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] in
            guard let self else { return }
            self.send("activity", ActivityOverviewDTO(self.api.activity))
        }
        .store(in: &subscriptions)

        Publishers.MergeMany([
            signal(activity.$pendingRuns), signal(activity.$busy), signal(activity.$conventionalRunCount),
            signal(activity.$clipIndex), signal(activity.$errorMessage),
        ])
        .receive(on: DispatchQueue.main)
        .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] in
            guard let self, self.hasClients, let e = self.api.discoveryEvent() else { return }
            self.server.broadcast(e)
        }
        .store(in: &subscriptions)

        Publishers.MergeMany([signal(favorites.$directory), signal(favorites.$lists), signal(favorites.$isDirty)])
            .receive(on: DispatchQueue.main)
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in
                guard let self else { return }
                let f = self.api.favorites
                self.send("favorites", FavoritesEventDTO(loaded: f.directory != nil, isDirty: f.isDirty, directory: f.directory?.path))
            }
            .store(in: &subscriptions)
    }

    func cancel() {
        subscriptions.removeAll()
        pendingUpdate?.cancel()
        pendingConsole?.cancel()
    }

    private var hasClients: Bool { server.eventStreamCount > 0 }

    private func send<T: Encodable>(_ name: String, _ value: T) {
        guard hasClients, let e = WebAPI.event(name, value) else { return }
        server.broadcast(e)
    }

    // MARK: Audio

    private func sendAudio() {
        guard hasClients, let e = api.audioEvent() else { return }
        server.broadcast(e)
    }

    /// What has been announced per hit beyond its insert: bit 0 clip, bit 1 RadioReference
    /// name, bit 2 transcript.
    private var sentExtras: [UUID: Int] = [:]

    private static func extras(_ h: HitRecord) -> Int {
        (h.clip != nil ? 1 : 0) | (h.nameFromRR ? 2 : 0) | (h.transcript != nil ? 4 : 0)
    }

    /// A clip is attached after its call ends (and its transcript after that), and
    /// RadioReference names can arrive for hits already listed, often ones that are no longer
    /// the newest; send an update for those. Also when a clip goes away (deleted by
    /// retention), so the page drops its play button.
    private func sendNewClips() {
        let recent = api.scanner.hits.prefix(200)
        for h in recent {
            let now = Self.extras(h)
            guard let before = sentExtras[h.id] else {
                sentExtras[h.id] = now // new hit: hitsChanged() sends the insert
                continue
            }
            if now != before {
                sentExtras[h.id] = now
                send("hit", HitEventDTO(op: "update", hit: HitDTO(h, clips: api.clips)))
            }
        }
        if sentExtras.count > 1000 {
            let keep = Set(recent.map(\.id))
            sentExtras = sentExtras.filter { keep.contains($0.key) }
        }
    }

    // MARK: Hits

    private func hitsChanged() {
        let hits = api.scanner.hits
        guard let head = hits.first else {
            if lastHeadID != nil {
                lastHeadID = nil
                lastHeadEnd = nil
                pendingUpdate?.cancel(); pendingUpdate = nil
                send("hits_cleared", EmptyDTO())
            }
            return
        }
        if head.id != lastHeadID {
            pendingUpdate?.cancel(); pendingUpdate = nil
            var inserts: ArraySlice<HitRecord>
            if let prev = lastHeadID {
                if let idx = hits.firstIndex(where: { $0.id == prev }) {
                    // Final update for the call that just ended (closeOpenHit sets its end first).
                    if hits[idx].end != lastHeadEnd { send("hit", HitEventDTO(op: "update", hit: HitDTO(hits[idx], clips: api.clips))) }
                    inserts = hits[..<idx]
                } else {
                    // Cleared and refilled between two updates.
                    send("hits_cleared", EmptyDTO())
                    inserts = hits.prefix(50)
                }
            } else {
                inserts = hits.prefix(50)
            }
            for h in inserts.reversed() { send("hit", HitEventDTO(op: "insert", hit: HitDTO(h, clips: api.clips))) }
            lastHeadID = head.id
            lastHeadEnd = head.end
            lastUpdateSent = Date()
        } else if head.end != lastHeadEnd {
            let elapsed = Date().timeIntervalSince(lastUpdateSent)
            if elapsed >= 1 {
                sendHeadUpdate()
            } else if pendingUpdate == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.sendHeadUpdate() }
                }
                pendingUpdate = work
                DispatchQueue.main.asyncAfter(deadline: .now() + (1 - elapsed), execute: work)
            }
        }
    }

    private func sendHeadUpdate() {
        pendingUpdate = nil
        guard let head = api.scanner.hits.first, head.id == lastHeadID, head.end != lastHeadEnd else { return }
        lastHeadEnd = head.end
        lastUpdateSent = Date()
        send("hit", HitEventDTO(op: "update", hit: HitDTO(head, clips: api.clips)))
    }

    // MARK: Console

    /// Called with the new array before `console` changes.
    private func consoleChanged(_ lines: [ConsoleLine]) {
        let maxSeq = lines.last?.seq ?? 0
        if maxSeq < previousMaxSeq {
            // Cleared. Lines from before the clear that weren't sent yet are dropped.
            pendingConsole?.cancel(); pendingConsole = nil
            lastSentSeq = previousMaxSeq
            previousMaxSeq = maxSeq
            send("console_cleared", EmptyDTO())
            if maxSeq <= lastSentSeq { return }
        }
        previousMaxSeq = maxSeq
        guard maxSeq > lastSentSeq, pendingConsole == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushConsole() }
        }
        pendingConsole = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func flushConsole() {
        pendingConsole = nil
        let new = api.scanner.console.filter { $0.seq > lastSentSeq }
        guard let last = new.last else { return }
        lastSentSeq = last.seq
        send("console", ConsoleEventDTO(lines: new.map(ConsoleLineDTO.init)))
    }
}
