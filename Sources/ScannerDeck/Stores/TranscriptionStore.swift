import Combine
import Foundation
import ScannerKit
import SwiftUI

/// Transcribes recorded clips on this Mac, one at a time at low priority, and keeps each
/// result in a JSON sidecar next to its clip (`ClipTranscript`). New clips go first; with
/// backfill on, older clips without a transcript follow, newest first, with a pause between
/// them so a big backlog doesn't hog the CPU.
@MainActor
final class TranscriptionStore: ObservableObject {
    static let enabledKey = "transcription.enabled"
    static let backfillKey = "transcription.backfill"
    /// Pause between backfill clips (live clips don't wait).
    static let backfillPause: Duration = .milliseconds(300)

    enum State: Equatable {
        case off
        case preparing
        case downloading(Double)
        case ready
        case working
        case unavailable(String)
        case failed(String)
    }

    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            enabled ? start() : stop()
        }
    }

    /// Also transcribe clips recorded before transcription was on.
    @Published var backfill: Bool {
        didSet {
            guard backfill != oldValue else { return }
            UserDefaults.standard.set(backfill, forKey: Self.backfillKey)
            if backfill { scanBackfill() } else { queue.clearBackfill(); publishCounts() }
        }
    }

    @Published private(set) var state: State = .off
    /// Clips with a transcript on disk (including ones with no speech).
    @Published private(set) var transcribedCount = 0
    /// Transcribed this session with no speech found.
    @Published private(set) var withoutSpeechCount = 0
    @Published private(set) var queuedCount = 0
    /// Clips that failed this session (retried next launch).
    @Published private(set) var failedCount = 0
    @Published private(set) var scanning = false
    /// Bumped for each new transcript, so views listing clips can refresh.
    @Published private(set) var revision = 0
    /// Average engine time per second of audio this session (e.g. 0.01 = 100× real time).
    @Published private(set) var realTimeFactor: Double?

    /// Each clip whose transcript was just written or found, for views that list clips
    /// without observing the whole store (it changes several times a second while backfilling).
    let delivered = PassthroughSubject<(URL, ClipTranscript), Never>()

    private var queue = TranscriptionQueue()
    private var engine: (any TranscriptionEngine)?
    private var worker: Task<Void, Never>?
    private var workerGeneration = 0
    private var startTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    /// Transcripts read or written this session, by clip path.
    private var cache: [String: ClipTranscript] = [:]
    private var audioSeconds = 0.0
    private var engineSeconds = 0.0

    private(set) var clipsRoot: URL?
    /// Gets each transcript of a clip that hits may point at.
    weak var scanner: ScannerController?

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: Self.enabledKey) as? Bool ?? true
        backfill = d.object(forKey: Self.backfillKey) as? Bool ?? true
    }

    func attach(scanner: ScannerController, clipsRoot: URL?) {
        self.scanner = scanner
        self.clipsRoot = clipsRoot
        if enabled { start() }
    }

    var statusText: String {
        TranscriptionStatusText.summary(transcribed: transcribedCount, queued: queuedCount,
                                        withoutSpeech: withoutSpeechCount, failed: failedCount)
    }

    // MARK: Lookup

    /// The transcript of `clip`, read from its sidecar the first time it's asked for.
    func transcript(for clip: URL) -> ClipTranscript? {
        let key = clip.standardizedFileURL.path
        if let t = cache[key] { return t }
        guard let t = ClipTranscript.load(for: clip) else { return nil }
        remember(t, for: clip)
        return t
    }

    /// The transcript text, nil when there's none or no speech was found.
    func text(for clip: URL?) -> String? {
        guard let clip, let t = transcript(for: clip), t.hasSpeech else { return nil }
        return t.text
    }

    private func remember(_ t: ClipTranscript, for clip: URL) {
        if cache.count > 20000 { cache.removeAll(keepingCapacity: true) }
        cache[clip.standardizedFileURL.path] = t
    }

    // MARK: New clips

    /// A live clip finished recording.
    func clipFinished(_ clip: URL) {
        guard enabled else { return }
        if let t = ClipTranscript.load(for: clip) {
            deliver(t, for: clip)
            return
        }
        queue.enqueueLive(clip)
        publishCounts()
        kick()
    }

    // MARK: Lifecycle

    private func start() {
        guard startTask == nil, engine == nil else {
            kick()
            return
        }
        state = .preparing
        startTask = Task { [weak self] in
            await self?.prepareEngine()
            guard let self else { return }
            self.startTask = nil
            if self.enabled { self.scanBackfill() }
        }
    }

    private func prepareEngine() async {
        switch TranscriptionEngines.make() {
        case let .failure(e):
            state = .unavailable(e.localizedDescription)
            NSLog("[ScannerDeck] Transcription unavailable: %@", e.localizedDescription)
        case let .success(engine):
            do {
                try await engine.prepare { [weak self] fraction in
                    Task { @MainActor in self?.state = .downloading(fraction) }
                }
                self.engine = engine
                state = .ready
                kick()
            } catch {
                state = .failed("Couldn't get the speech model ready: \(error.localizedDescription)")
                NSLog("[ScannerDeck] Transcription prepare failed: %@", "\(error)")
            }
        }
    }

    private func stop() {
        startTask?.cancel(); startTask = nil
        scanTask?.cancel(); scanTask = nil
        worker?.cancel(); worker = nil
        workerGeneration &+= 1
        queue.removeAll()
        engine = nil
        scanning = false
        state = .off
        publishCounts()
    }

    /// Counts transcripts on disk and, with backfill on, queues clips that have none.
    func scanBackfill() {
        guard enabled, let root = clipsRoot, scanTask == nil else { return }
        scanning = true
        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { TranscriptScan.scan(root: root) }.value
            guard let self, !Task.isCancelled else { return }
            self.scanTask = nil
            self.scanning = false
            self.transcribedCount = result.transcribed
            if self.backfill { self.queue.setBackfill(result.pending) }
            self.publishCounts()
            NSLog("[ScannerDeck] Transcription: %d transcribed, %d clips to backfill%@", result.transcribed,
                  result.pending.count, self.backfill ? "" : " (backfill off)")
            self.kick()
        }
    }

    // MARK: Worker

    private func kick() {
        guard worker == nil, engine != nil, !queue.isEmpty else { return }
        workerGeneration &+= 1
        let generation = workerGeneration
        worker = Task(priority: .utility) { [weak self] in
            await self?.drain()
            // A stop/start meanwhile replaced this worker: leave the new one alone.
            guard let self, self.workerGeneration == generation else { return }
            self.worker = nil
            // Something may have arrived between the last `next()` and clearing `worker`.
            self.kick()
        }
    }

    private func drain() async {
        while !Task.isCancelled, let engine, let item = queue.next() {
            publishCounts()
            state = .working
            // Gone (retention removed it) or done meanwhile (sidecar from an earlier run).
            if !FileManager.default.fileExists(atPath: item.url.path) { continue }
            if let t = ClipTranscript.load(for: item.url) { deliver(t, for: item.url); continue }
            let clip = item.url
            let limit = Self.timeLimit(for: clip)
            do {
                // The engine has been seen to never return for a clip (Dec 8: the worker sat
                // stuck for hours and every later clip queued behind it), so each clip gets a
                // time limit and a stuck engine is replaced.
                let t = try await Deadline.run(seconds: limit) {
                    try await Task.detached(priority: item.kind == .live ? .utility : .background) {
                        let t = try await engine.transcribe(clip)
                        try t.write(for: clip)
                        return t
                    }.value
                }
                guard !Task.isCancelled, enabled else { break }
                transcribedCount += 1
                if !t.hasSpeech { withoutSpeechCount += 1 }
                if let a = t.audioDuration, let p = t.processingSeconds, a > 0 {
                    audioSeconds += a
                    engineSeconds += p
                    realTimeFactor = engineSeconds / audioSeconds
                }
                deliver(t, for: clip)
            } catch is DeadlineExceeded {
                guard !Task.isCancelled, enabled else { break }
                failedCount += 1
                NSLog("[ScannerDeck] Transcription of %@ timed out after %.0f s; restarting the engine",
                      clip.lastPathComponent, limit)
                if case let .success(fresh) = TranscriptionEngines.make() { self.engine = fresh }
            } catch {
                failedCount += 1
                NSLog("[ScannerDeck] Transcription of %@ failed: %@", clip.lastPathComponent, "\(error)")
            }
            if item.kind == .backfill { try? await Task.sleep(for: Self.backfillPause) }
        }
        if enabled, engine != nil { state = .ready }
        publishCounts()
    }

    /// 30 s plus the clip's length (16 kHz mono PCM16 = 32 000 bytes/s): the engine runs at
    /// about 100× real time, so only a stuck one gets near this.
    static func timeLimit(for clip: URL) -> Double {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: clip.path)[.size] as? Int) ?? 0
        return 30 + Double(bytes) / 32000
    }

    private func deliver(_ t: ClipTranscript, for clip: URL) {
        remember(t, for: clip)
        revision &+= 1
        delivered.send((clip, t))
        if t.hasSpeech { scanner?.attachTranscript(t.text, clip: clip) }
    }

    private func publishCounts() {
        if queuedCount != queue.count { queuedCount = queue.count }
    }
}

/// The store without observing it: `.environment(\.transcriptionStore, store)`.
private struct TranscriptionStoreKey: EnvironmentKey {
    static let defaultValue: TranscriptionStore? = nil
}

extension EnvironmentValues {
    var transcriptionStore: TranscriptionStore? {
        get { self[TranscriptionStoreKey.self] }
        set { self[TranscriptionStoreKey.self] = newValue }
    }
}
