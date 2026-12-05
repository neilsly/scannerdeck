import AppKit
import AVFoundation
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
    @StateObject private var player = ClipPlayer()
    @State private var selection: URL?

    private struct Clip: Identifiable, Hashable {
        var url: URL
        var time: Date?
        var length: TimeInterval?
        var run: String
        var id: URL { url }
    }

    private var clips: [Clip] {
        activity.clips(system: id.system, site: id.site, tgid: id.tgid).map { url in
            let file = url.deletingPathExtension().lastPathComponent
            let run = file.range(of: "_RUN").map { r in
                String(file[..<r.upperBound]) + String(file[r.upperBound...].prefix { $0.isNumber })
            } ?? ""
            let length = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate }
            return Clip(url: url, time: DiscoveryLog.clipTime(url), length: length, run: run)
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
                }
                .contextMenu(forSelectionType: URL.self) { urls in
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                } primaryAction: { urls in
                    if let c = clips.first(where: { urls.contains($0.url) }) { play(c) }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 300)
        .navigationTitle("Clips – \(id.name)")
        .onDisappear { player.stop() }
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
