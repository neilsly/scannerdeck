import AppKit
import SwiftUI

/// Settings ▸ Transcription: on-device speech-to-text of recorded calls.
struct TranscriptionSettings: View {
    @EnvironmentObject private var transcription: TranscriptionStore

    var body: some View {
        Form {
            SwiftUI.Section {
                Toggle("Transcribe recorded calls", isOn: $transcription.enabled)
                Toggle("Also transcribe older clips (newest first)", isOn: $transcription.backfill)
                    .disabled(!transcription.enabled)
                LabeledContent("Status") {
                    VStack(alignment: .trailing, spacing: 4) {
                        stateLine
                        if transcription.enabled {
                            Text(transcription.statusText).monospacedDigit()
                            if let rtf = transcription.realTimeFactor, rtf > 0 {
                                Text(String(format: "About %.0f× faster than real time", 1 / rtf))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                SettingsFootnote(caption)
            }
        }
        .formStyle(.grouped)
    }

    private var caption: String {
        "Each recorded call is transcribed on this Mac with Apple's speech recognition; no audio leaves the Mac. "
            + "Transcripts appear in the Hit Log (and the web Hit Log), where the filter searches them, and are saved next to each clip as a .json file. "
            + "Radio audio is noisy and full of codes and unit numbers, so expect rough, partial transcripts: good enough to search and skim, not a record. "
            + "Calls with no recognisable speech (tones, encrypted or data bursts) are left blank."
    }

    @ViewBuilder private var stateLine: some View {
        switch transcription.state {
        case .off:
            Label("Off", systemImage: "circle").foregroundStyle(.secondary)
        case .preparing:
            HStack { ProgressView().controlSize(.small); Text("Getting the speech model ready…") }
        case let .downloading(fraction):
            HStack {
                ProgressView(value: fraction).frame(width: 120)
                Text("Downloading the speech model… \(Int(fraction * 100))%")
            }
        case .ready:
            Label(transcription.scanning ? "Ready · looking for older clips…" : "Ready",
                  systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .working:
            Label("Transcribing…", systemImage: "waveform.badge.magnifyingglass").foregroundStyle(.blue)
        case let .unavailable(message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .textSelection(.enabled)
        case let .failed(message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }
}
