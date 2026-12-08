import AppKit
import AVFoundation
import Combine
import ScannerKit
import SwiftUI

/// Which talkgroup's clips a clips window shows. Codable so it can open a `WindowGroup`.
struct ClipListID: Codable, Hashable {
    var system: String
    var site: String
    var tgid: String
    var name: String
}

/// Lists every recorded clip of one talkgroup with when it was recorded, and plays each.
struct ClipsWindow: View {
    let id: ClipListID
    @EnvironmentObject private var activity: ActivityStore
    /// Not observed: it changes several times a second while backfilling.
    @Environment(\.transcriptionStore) private var transcription
    @State private var transcripts: [URL: String] = [:]
    @StateObject private var player = ClipPlayer()
    @State private var selection: URL?

    private struct Clip: Identifiable, Hashable {
        var url: URL
        var time: Date?
        var length: TimeInterval?
        var run: String
        var transcript: String?
        var id: URL { url }
    }

    private var clips: [Clip] {
        activity.clips(system: id.system, site: id.site, tgid: id.tgid).map { url in
            var run = DiscoveryLog.clipRunName(url)
            if run.isEmpty, url.lastPathComponent.hasPrefix("LIVE_") { run = "Live" }
            let length = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate }
            return Clip(url: url, time: DiscoveryLog.clipTime(url), length: length, run: run,
                        transcript: transcripts[url])
        }
    }

    var body: some View {
        let clips = clips
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(id.name).font(.title3.bold())
                    Text("TGID \(id.tgid) · \(id.site.isEmpty ? id.system : id.site)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(clips.count) clip\(clips.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                Button {
                    player.toggle("all", clips: clips.map(\.url))
                } label: {
                    Label(player.playingKey == "all" ? "Stop" : "Play All",
                          systemImage: player.playingKey == "all" ? "stop.fill" : "play.fill")
                }
                .disabled(clips.isEmpty)
            }
            .padding(12)
            Divider()
            if clips.isEmpty {
                Text("No clips for this talkgroup.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(clips, selection: $selection) {
                    TableColumn("") { c in
                        Button { play(c) } label: {
                            Image(systemName: player.playingKey == c.url.path ? "stop.circle.fill" : "play.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(player.playingKey == c.url.path ? "Stop" : "Play")
                    }
                    .width(24)
                    TableColumn("Date") { c in Text(c.time?.formatted(date: .abbreviated, time: .omitted) ?? "—") }
                        .width(min: 90, ideal: 110)
                    TableColumn("Time") { c in
                        Text(c.time?.formatted(date: .omitted, time: .standard) ?? "—").monospacedDigit()
                    }
                    .width(min: 80, ideal: 90)
                    TableColumn("Length") { c in
                        Text(c.length.map { String(format: "%.1f s", $0) } ?? "—").monospacedDigit()
                    }
                    .width(min: 50, ideal: 60)
                    TableColumn("Run") { c in Text(c.run).foregroundStyle(.secondary) }
                        .width(min: 70, ideal: 90)
                    TableColumn("Transcript") { c in
                        Text(c.transcript ?? "").foregroundStyle(.secondary).lineLimit(2).help(c.transcript ?? "")
                    }
                    .width(min: 120, ideal: 280)
                }
                .contextMenu(forSelectionType: URL.self) { urls in
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                } primaryAction: { urls in
                    if let c = clips.first(where: { urls.contains($0.url) }) { play(c) }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 300)
        .navigationTitle("Clips – \(id.name)")
        .task(id: clips.map(\.url)) { loadTranscripts(for: clips.map(\.url)) }
        .onReceive(transcription?.delivered.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { url, t in
            if t.hasSpeech, clips.contains(where: { $0.url == url }) { transcripts[url] = t.text }
        }
        .onDisappear { player.stop() }
    }

    private func loadTranscripts(for urls: [URL]) {
        guard let transcription else { return }
        var map: [URL: String] = [:]
        for u in urls { if let text = transcription.text(for: u) { map[u] = text } }
        if map != transcripts { transcripts = map }
    }

    private func play(_ c: Clip) {
        selection = c.url
        player.toggle(c.url.path, clips: [c.url])
    }
}

/// Transparent AppKit view reporting each click with its click count (1, 2, …).
struct ClickCatcher: NSViewRepresentable {
    var onClick: (Int) -> Void

    final class View: NSView {
        var onClick: (Int) -> Void = { _ in }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onClick(event.clickCount) }
        // Let right-clicks through to the context menu.
        override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
    }

    func makeNSView(context: Context) -> View { let v = View(); v.onClick = onClick; return v }
    func updateNSView(_ v: View, context: Context) { v.onClick = onClick }
}
