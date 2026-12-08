import AVFoundation
import Foundation
import ScannerKit
import Speech

/// Turns one recorded clip into a `ClipTranscript`.
protocol TranscriptionEngine: Sendable {
    /// Gets the engine ready (e.g. downloads the speech model). `progress` gets 0…1 while
    /// something is downloading.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(_ clip: URL) async throws -> ClipTranscript
}

enum TranscriptionEngineError: LocalizedError {
    case unsupportedOS
    case unavailable
    case localeUnsupported(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedOS: "Transcription needs macOS 26 or later."
        case .unavailable: "On-device speech recognition isn't available on this Mac."
        case let .localeUnsupported(id): "On-device speech recognition doesn't support \(id)."
        }
    }
}

/// The best engine for this Mac, or why there is none.
enum TranscriptionEngines {
    static func make() -> Result<any TranscriptionEngine, TranscriptionEngineError> {
        if #available(macOS 26, *) {
            guard SpeechTranscriber.isAvailable else { return .failure(.unavailable) }
            return .success(AppleSpeechEngine())
        }
        return .failure(.unsupportedOS)
    }
}

/// Apple's on-device `SpeechAnalyzer` + `SpeechTranscriber` (macOS 26+). Runs entirely on
/// this Mac with a system-managed model (downloaded once through `AssetInventory`, shared
/// with other apps). Tested on real clips at ~100× real time on an M4 with no permission
/// prompt; see docs/TRANSCRIPTION.md.
///
/// Contextual strings (`AnalysisContext.contextualStrings`) were tried with talkgroup,
/// street and 10-code vocabulary and made no difference to `SpeechTranscriber`'s output,
/// so none are passed.
@available(macOS 26, *)
actor AppleSpeechEngine: TranscriptionEngine {
    static let engineID = "apple-speechtranscriber"
    /// Public-safety radio here is US English whatever the Mac's language is.
    let locale = Locale(identifier: "en-US")

    private func makeTranscriber() -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil else {
            throw TranscriptionEngineError.localeUnsupported(locale.identifier)
        }
        let module = makeTranscriber()
        guard await AssetInventory.status(forModules: [module]) != .installed,
              let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
        let observation = request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { p, _ in
            progress(p.fractionCompleted)
        }
        defer { observation.invalidate() }
        try await request.downloadAndInstall()
    }

    func transcribe(_ clip: URL) async throws -> ClipTranscript {
        let started = Date()
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: clip)
        } catch {
            // A damaged or empty clip: record that, so it isn't retried forever.
            return ClipTranscript(text: "", engine: Self.engineID, locale: locale.identifier,
                                  error: "Couldn't read the clip: \(error.localizedDescription)")
        }
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let transcriber = makeTranscriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .utility, modelRetention: .lingering))
        let collector = Task { () -> [ClipTranscript.Segment] in
            var out: [ClipTranscript.Segment] = []
            for try await r in transcriber.results where r.isFinal {
                let confs = r.text.runs.compactMap(\.transcriptionConfidence)
                out.append(.init(start: Self.seconds(r.range.start), end: Self.seconds(r.range.end),
                                 text: String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines),
                                 confidence: confs.isEmpty ? nil : Self.round3(confs.reduce(0, +) / Double(confs.count))))
            }
            return out
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let segments = try await collector.value
        return ClipTranscript(segments: segments, engine: Self.engineID, locale: locale.identifier,
                              audioDuration: (duration * 100).rounded() / 100,
                              processingSeconds: (Date().timeIntervalSince(started) * 1000).rounded() / 1000)
    }

    private static func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    private static func seconds(_ t: CMTime) -> Double {
        t.isNumeric ? (t.seconds * 100).rounded() / 100 : 0
    }
}
