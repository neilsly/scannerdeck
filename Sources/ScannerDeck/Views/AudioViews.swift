import ScannerKit
import SwiftUI

/// Live Control ▸ Audio: input, level meter, Listen and Record.
struct AudioStrip: View {
    @EnvironmentObject private var audio: AudioStore

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .foregroundStyle(audio.isRunning ? Color.green : Color.secondary)
                    Text(audio.deviceName ?? "No audio input")
                        .lineLimit(1).truncationMode(.middle)
                    if let format = audio.formatDescription {
                        Text(format).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if audio.isRecordingCall {
                        RecordingDot()
                    }
                }
                LevelMeterBar(meter: audio.meter, active: audio.isRunning)
                HStack(spacing: 10) {
                    Toggle("Listen", isOn: $audio.listen)
                        .toggleStyle(.switch).controlSize(.small)
                        .help("Play the scanner's audio through this Mac's speakers or headphones")
                    Image(systemName: audio.volume == 0 ? "speaker.slash" : "speaker.wave.2")
                        .foregroundStyle(.secondary)
                    Slider(value: $audio.volume, in: 0 ... 1)
                        .frame(maxWidth: 160)
                        .disabled(!audio.listen)
                        .help("Listen volume (independent of the scanner's volume)")
                    Spacer()
                    Toggle(isOn: $audio.record) {
                        HStack(spacing: 4) {
                            Circle().fill(audio.record && audio.isRecordingCall ? Color.red : Color.secondary.opacity(0.4))
                                .frame(width: 8, height: 8)
                            Text("Record calls")
                        }
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .help("Save a clip of every trunked call (see Site Activity and the Hit Log)")
                }
                AudioProblem()
            }
            .padding(4)
        } label: {
            Text("Audio")
        }
    }
}

/// Permission / device / monitor messages, with a way out.
struct AudioProblem: View {
    @EnvironmentObject private var audio: AudioStore

    var body: some View {
        if audio.permission == .denied || audio.permission == .restricted {
            HStack(alignment: .firstTextBaseline) {
                Label("Allow ScannerDeck in System Settings → Privacy & Security → Microphone to hear and record the scanner.",
                      systemImage: "mic.slash")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Open Privacy Settings") { audio.openPrivacySettings() }
                    .controlSize(.small)
            }
        } else if let error = audio.lastError, !audio.isRunning || audio.device == nil {
            HStack(alignment: .firstTextBaseline) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Retry") { audio.start() }.controlSize(.small)
            }
        } else if let error = audio.lastError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if audio.listen, let note = audio.monitorNote {
            Label(note, systemImage: "speaker.slash")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RecordingDot: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color.red).frame(width: 8, height: 8)
            Text("REC").font(.caption2.bold()).foregroundStyle(.red)
        }
        .help("Recording this call")
    }
}

/// Horizontal level meter: RMS bar plus a peak-hold tick, −60…0 dBFS.
struct LevelMeterBar: View {
    @ObservedObject var meter: AudioMeterModel
    var active = true
    private static let floor: Float = -60

    private func fraction(_ db: Float) -> CGFloat {
        CGFloat(min(1, max(0, (db - Self.floor) / -Self.floor)))
    }

    var body: some View {
        let level = active ? meter.level : .silence
        HStack(spacing: 8) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.15))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(LinearGradient(colors: [.green, .green, .yellow, .red],
                                             startPoint: .leading, endPoint: .trailing))
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: w * fraction(level.rms))
                        }
                    if level.peak > Self.floor {
                        Rectangle()
                            .fill(level.peak > -1 ? Color.red : Color.primary.opacity(0.7))
                            .frame(width: 2)
                            .offset(x: max(0, w * fraction(level.peak) - 2))
                    }
                }
            }
            .frame(height: 10)
            Text(level.rms <= Self.floor ? "—" : String(format: "%.0f dB", level.rms))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .accessibilityElement()
        .accessibilityLabel("Audio level")
        .accessibilityValue(level.rms <= Self.floor ? "silent" : String(format: "%.0f decibels", level.rms))
    }
}

/// Settings ▸ Audio.
struct AudioSettings: View {
    @EnvironmentObject private var audio: AudioStore
    @EnvironmentObject private var activity: ActivityStore

    private var automaticMixLabel: String {
        switch audio.detectedMix {
        case .difference: return "Automatic (using Left − Right)"
        case .sum: return "Automatic (using Left + Right)"
        default: return "Automatic (decides during the first call)"
        }
    }

    var body: some View {
        ScrollView {
            Form {
                Picker("Input", selection: $audio.inputUID) {
                    Text("Automatic (the first \"Line\" input)").tag("")
                    ForEach(audio.devices) { d in
                        Text("\(d.name) — \(d.inputChannels) ch, \(Int(d.sampleRate)) Hz").tag(d.uid)
                    }
                    if !audio.inputUID.isEmpty, !audio.devices.contains(where: { $0.uid == audio.inputUID }) {
                        Text("Saved device (not connected)").tag(audio.inputUID)
                    }
                }
                LabeledContent("Status") {
                    if audio.isRunning, let name = audio.deviceName {
                        Label("Capturing from \(name)\(audio.formatDescription.map { " (\($0))" } ?? "")",
                              systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label(audio.permission == .notDetermined ? "Waiting for microphone access" : "Not capturing",
                              systemImage: "circle")
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("Channels", selection: $audio.channelMix) {
                    Text(automaticMixLabel).tag(ChannelMix.automatic)
                    Text("Left + Right").tag(ChannelMix.sum)
                    Text("Left − Right (opposite polarity)").tag(ChannelMix.difference)
                    Text("Left only").tag(ChannelMix.left)
                    Text("Right only").tag(ChannelMix.right)
                }
                .help("Some line inputs carry the signal with opposite polarity on left and right. Mixing them as "
                    + "L+R then cancels the voice and keeps any hum; L−R does the opposite. Automatic decides from calls.")
                LevelMeterBar(meter: audio.meter, active: audio.isRunning)
                AudioProblem()

                Divider()
                Toggle("Listen on this Mac", isOn: $audio.listen)
                LabeledContent("Listen volume") {
                    Slider(value: $audio.volume, in: 0 ... 1).frame(maxWidth: 220)
                }
                .disabled(!audio.listen)

                Divider()
                Toggle("Record every trunked call", isOn: $audio.record)
                Stepper(value: $audio.preRoll, in: AudioStore.preRollRange, step: 0.1) {
                    Text(String(format: "Keep before each call: %.1f s", audio.preRoll))
                }
                .disabled(!audio.record)
                Stepper(value: $audio.postRoll, in: AudioStore.postRollRange, step: 0.1) {
                    Text(String(format: "Keep after each call: %.1f s", audio.postRoll))
                }
                .disabled(!audio.record)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()
                Picker("Keep recordings", selection: $audio.clipMaxAgeDays) {
                    ForEach(ageChoices, id: \.self) { days in
                        Text(Self.ageLabel(days)).tag(days)
                    }
                }
                Picker("Maximum space", selection: $audio.clipMaxGB) {
                    ForEach(sizeChoices, id: \.self) { gb in
                        Text(Self.sizeLabel(gb)).tag(gb)
                    }
                }
                LabeledContent("Recordings") {
                    HStack(spacing: 8) {
                        Text(usageText).monospacedDigit()
                        if audio.isCleaningClips { ProgressView().controlSize(.small) }
                    }
                }
                HStack {
                    Button("Clean Up Now") { audio.cleanUpClipsNow() }
                        .disabled(audio.isCleaningClips || activity.clipsRoot == nil)
                    if let note = audio.lastCleanupNote {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Live recordings older than the age limit are deleted, then the oldest until they fit in the "
                    + "space limit. This runs at launch, every hour and after new calls. Clips imported from "
                    + "Discovery runs are never deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
    }

    /// The standard choices, plus the saved value if it's something else (set by hand).
    private var ageChoices: [Int] {
        AudioStore.clipAgeChoices.contains(audio.clipMaxAgeDays)
            ? AudioStore.clipAgeChoices : [audio.clipMaxAgeDays] + AudioStore.clipAgeChoices
    }

    private var sizeChoices: [Double] {
        AudioStore.clipSizeChoices.contains(audio.clipMaxGB)
            ? AudioStore.clipSizeChoices : [audio.clipMaxGB] + AudioStore.clipSizeChoices
    }

    private static func ageLabel(_ days: Int) -> String {
        switch days {
        case 0: return "Forever"
        case 7: return "1 week"
        case 14: return "2 weeks"
        case 365: return "1 year"
        default: return days == 1 ? "1 day" : "\(days) days"
        }
    }

    private static func sizeLabel(_ gb: Double) -> String {
        gb == 0 ? "No limit" : "\(gb.formatted(.number.precision(.fractionLength(0 ... 1)))) GB"
    }

    private var usageText: String {
        guard let usage = audio.clipUsage else { return "Counting…" }
        let size = ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)
        return "\(size) in \(usage.count.formatted()) clip\(usage.count == 1 ? "" : "s")"
    }

    private var caption: String {
        var text = "Connect the scanner's headphone output to a USB audio input. Calls on trunked systems are saved as 16 kHz mono WAV clips"
        if let root = activity.clipsRoot { text += " in \(root.path)" }
        text += ", next to clips imported from Discovery runs; play them from the Hit Log or Site Activity. The scanner's status lags its audio slightly, so a little audio before each call is kept."
        return text
    }
}
