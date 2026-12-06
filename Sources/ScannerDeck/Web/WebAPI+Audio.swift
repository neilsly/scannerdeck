import Foundation
import ScannerKit

/// Live audio routes (docs/AUDIO_PLAN.md §3): status, the record switch and the live
/// PCM stream fed by `AudioStore.hub`.
extension WebAPI {
    static let audioStreamGroup = "audio"
    static let maxAudioListeners = 8

    func audioStatus() -> HTTPResponse {
        guard let audio else { return .error(.notFound, code: "not_found", message: "This app has no audio input support.") }
        return .json(AudioStatusDTO(audio, maxListeners: Self.maxAudioListeners))
    }

    func setAudioRecord(_ req: HTTPRequest) -> HTTPResponse {
        guard let audio else { return .error(.notFound, code: "not_found", message: "This app has no audio input support.") }
        guard let body = body(AudioRecordBody.self, req) else { return Self.badRequest("Send {\"enabled\": true|false}.") }
        if body.enabled, !audio.isAvailable {
            return .error(.conflict, code: "audio_unavailable",
                          message: "No audio input is set up. Choose one in ScannerDeck ▸ Settings ▸ Audio.")
        }
        audio.setRecord(body.enabled)
        return .json(AudioStatusDTO(audio, maxListeners: Self.maxAudioListeners))
    }

    func audioLive(_ req: HTTPRequest) -> HTTPResponse {
        guard let audio else { return .error(.notFound, code: "not_found", message: "This app has no audio input support.") }
        guard audio.isRunning else {
            return .error(.conflict, code: "audio_not_running",
                          message: audio.lastError ?? "ScannerDeck isn't capturing audio right now.")
        }
        let hub = audio.hub
        return .stream(contentType: "audio/L16;rate=16000;channels=1", group: Self.audioStreamGroup,
                       maxConcurrent: Self.maxAudioListeners,
                       busyMessage: "Too many listeners right now. Try again in a moment.") {
            // Cancelling the server's reading task ends `chunks` and unsubscribes from the hub.
            hub.subscribe().chunks
        }
    }

    func audioEvent() -> SSEEvent? {
        guard let audio else { return nil }
        return Self.event("audio", AudioStatusDTO(audio, maxListeners: Self.maxAudioListeners))
    }
}

struct AudioRecordBody: Decodable { var enabled: Bool }

struct AudioStatusDTO: Encodable {
    struct Level: Encodable { var rms: Double; var peak: Double }
    var available: Bool
    var running: Bool
    var device: String?
    var level: Level
    var listeners: Int
    var maxListeners: Int
    var recording: Bool
    var recordingCall: Bool
    var permission: String
    var error: String?

    @MainActor
    init(_ a: AudioStore, maxListeners: Int) {
        available = a.isAvailable
        running = a.isRunning
        device = a.deviceName
        func clamp(_ v: Double) -> Double { v.isFinite ? (max(Double(AudioLevel.floor), v) * 10).rounded() / 10 : Double(AudioLevel.floor) }
        level = Level(rms: clamp(Double(a.level.rms)), peak: clamp(Double(a.level.peak)))
        listeners = a.listenerCount
        self.maxListeners = maxListeners
        recording = a.record
        recordingCall = a.isRecordingCall
        switch a.permission {
        case .authorized: permission = "granted"
        case .denied: permission = "denied"
        case .restricted: permission = "restricted"
        case .notDetermined: permission = "undetermined"
        }
        error = a.lastError
    }
}
