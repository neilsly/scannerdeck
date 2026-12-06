import AVFoundation
import ScannerKit
import SwiftUI

/// Review and import the scanner's own Discovery runs from the SD card (backlog #4).
struct DiscoveryImportSheet: View {
    @EnvironmentObject private var activity: ActivityStore
    @Environment(\.dismiss) private var dismiss
    /// Called with the system and site of the last imported run, so the caller can show it.
    var onImported: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Discovery Runs on the SD Card").font(.title2.bold())
            if activity.pendingRuns.isEmpty {
                Text(DiscoveryLog.mountedCardRoots().isEmpty
                    ? "No scanner SD card is mounted. Use Reboot into SD Card Mode, then try again."
                    : "No new Discovery runs on the card. Runs that were already imported aren't shown again.")
                    .foregroundStyle(.secondary)
            } else {
                Text("The scanner logged these on its own. Importing adds them to Site Activity, where you can see names from RadioReference and add talkgroups to your favorites. Audio clips are copied to this Mac so you can still play them after ejecting the card. Nothing on the card is changed.")
                    .font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(activity.pendingRuns) { run in RunCard(run: run) { importRuns([run]) } }
                    }
                }
                .frame(maxHeight: 420)
            }
            if activity.conventionalRunCount > 0 {
                Text("\(activity.conventionalRunCount) Conventional Discovery run(s) on the card aren't supported yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if let busy = activity.busy { ProgressView().controlSize(.small); Text(busy).font(.caption) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if activity.pendingRuns.count > 1 {
                    Button("Import All") { importRuns(activity.pendingRuns) }.keyboardShortcut(.defaultAction)
                }
            }
            .disabled(activity.busy != nil)
        }
        .padding(24)
        .frame(width: 600)
        .onAppear { activity.scanCard() }
    }

    private func importRuns(_ runs: [DiscoveryRun]) {
        Task {
            for run in runs { await activity.importRun(run) }
            if let last = runs.last { onImported(last.system, last.site) }
            if activity.pendingRuns.isEmpty { dismiss() }
        }
    }
}

private struct RunCard: View {
    let run: DiscoveryRun
    var onImport: () -> Void
    @EnvironmentObject private var activity: ActivityStore

    var body: some View {
        let tgs = run.talkgroups.count
        let encrypted = run.encryptedOnly.count
        let partial = run.partlyEncrypted.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.site.isEmpty ? run.system : run.site).font(.headline)
                    Text(run.system).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Import", action: onImport).disabled(activity.busy != nil)
            }
            Text(timeRange).font(.callout)
            HStack(spacing: 16) {
                stat("\(run.calls.count)", "calls")
                stat("\(tgs)", "talkgroups")
                stat("\(tgs - encrypted)", "clear", partial > 0 ? "\(partial) sometimes encrypted" : nil)
                stat("\(encrypted)", "encrypted")
                stat("\(run.clips.values.map(\.count).reduce(0, +))", "clips")
            }
            HourBars(counts: run.callsPerHour().map(\.count))
                .help("Calls per hour")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private var timeRange: String {
        guard let s = run.start, let e = run.end else { return run.runName }
        let hours = e.timeIntervalSince(s) / 3600
        return "\(s.formatted(date: .abbreviated, time: .shortened)) – \(e.formatted(date: .omitted, time: .shortened))"
            + String(format: "  (%.1f h, %@)", hours, run.runName)
    }

    private func stat(_ value: String, _ label: String, _ help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.monospacedDigit().bold())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .help(help ?? "")
    }
}

private struct HourBars: View {
    let counts: [Int]
    var body: some View {
        let peak = max(1, counts.max() ?? 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(counts.enumerated()), id: \.offset) { _, n in
                Rectangle().fill(Color.accentColor.opacity(0.8))
                    .frame(width: 10, height: max(2, 30 * CGFloat(n) / CGFloat(peak)))
            }
        }
        .frame(height: 30, alignment: .bottom)
    }
}

// MARK: Clip playback

/// Plays a talkgroup's recorded clips one after another.
@MainActor
final class ClipPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingKey: String?
    private var player: AVAudioPlayer?
    private var queue: [URL] = []

    func toggle(_ key: String, clips: [URL]) {
        if playingKey == key { stop(); return }
        stop()
        playingKey = key
        queue = clips
        playNext()
    }

    func stop() {
        player?.stop()
        player = nil
        queue = []
        playingKey = nil
    }

    private func playNext() {
        while !queue.isEmpty {
            let url = queue.removeFirst()
            if let p = try? AVAudioPlayer(contentsOf: url) {
                p.delegate = self
                player = p
                if p.play() { return }
            }
        }
        stop()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playNext() }
    }
}

struct ClipButton: View {
    let key: String
    let clips: [URL]
    @ObservedObject var player: ClipPlayer
    /// When set, double-clicking opens a window listing every clip.
    var list: ClipListID?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if clips.isEmpty {
            Text("—").foregroundStyle(.tertiary)
        } else {
            HStack(spacing: 3) {
                Image(systemName: player.playingKey == key ? "stop.circle.fill" : "play.circle")
                Text("\(clips.count)").monospacedDigit()
            }
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
            // AppKit click counting: SwiftUI buttons inside a Table swallow double-clicks.
            .overlay(ClickCatcher { count in
                if count >= 2 { showAll() } else { player.toggle(key, clips: clips) }
            })
            .contextMenu { if list != nil { Button("Show All Clips…") { showAll() } } }
            .help(player.playingKey == key ? "Stop"
                : "Play \(clips.count) recorded clip\(clips.count == 1 ? "" : "s")" + (list == nil ? "" : " · double-click to list them"))
        }
    }

    private func showAll() {
        guard let list else { return }
        player.stop()
        openWindow(id: "clips", value: list)
    }
}

// MARK: Getting started

/// How to collect site activity: the scanner's own Discovery mode (recommended), or live
/// logging while connected.
struct StartDiscoverySheet: View {
    @EnvironmentObject private var activity: ActivityStore
    @EnvironmentObject private var scanner: ScannerController
    @Environment(\.dismiss) private var dismiss
    var onImport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Find What's Active on Your Site").font(.title2.bold())

            section("1. Let the scanner listen on its own (recommended)", "moon.zzz") {
                Text("On the scanner, open the main Menu → Discovery → Trunk Discovery, choose your system and site, and start it. Leave it overnight or longer; it runs on battery or USB power without a computer. It logs every talkgroup it hears and records a short clip of each clear one.")
                Text("When it's done, connect the scanner and choose Reboot into SD Card Mode, then import the run here.")
            }
            HStack {
                Button("Reboot into SD Card Mode") { scanner.switchToMassStorage(); dismiss() }
                    .disabled(!scanner.canSwitchToMassStorage)
                Button("Import from SD Card…") { dismiss(); onImport() }
                    .disabled(DiscoveryLog.mountedCardRoots().isEmpty)
            }
            .padding(.leading, 26)

            section("2. Or log live while connected", "cable.connector") {
                Text("With Record on, every trunked call heard while ScannerDeck is connected in Serial Port mode is saved. Starting turns on ID Search for the system being scanned, so the scanner also stops on talkgroups that aren't in your favorites.")
                idSearchStatus
            }

            Text("Talkgroups heard on more than one day are marked Regular; one short burst is marked Visiting. Fully encrypted talkgroups are shown but can't be added to favorites.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(scanner.isConnected ? "Start Live Logging" : "Connect & Log Live") {
                    activity.recording = true
                    if !scanner.isConnected { scanner.connect() }
                    Task {
                        // Connecting takes a moment; wait for the first status before toggling.
                        for _ in 0 ..< 50 where scanner.info == nil { try? await Task.sleep(for: .milliseconds(100)) }
                        _ = await scanner.setIDSearch(true)
                    }
                    dismiss()
                }
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    @ViewBuilder private var idSearchStatus: some View {
        HStack(spacing: 8) {
            switch scanner.idSearch {
            case true?: Label("ID Search is on", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case false?: Label("ID Scan: only stops on favorites", systemImage: "circle").foregroundStyle(.secondary)
            case nil: Label("ID Search: not known yet", systemImage: "questionmark.circle").foregroundStyle(.secondary)
            }
            if scanner.isConnected, scanner.info?.isTrunked == true {
                Button(scanner.idSearch == true ? "Turn Off" : "Turn On ID Search") {
                    let want = scanner.idSearch != true
                    Task { _ = await scanner.setIDSearch(want) }
                }
                .controlSize(.small)
            }
        }
        .font(.callout)
        .padding(.top, 2)
    }

    private func section<C: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.headline)
            VStack(alignment: .leading, spacing: 4) { content() }
                .font(.callout).foregroundStyle(.secondary).padding(.leading, 26)
        }
    }
}
