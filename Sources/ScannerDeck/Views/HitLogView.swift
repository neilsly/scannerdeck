import AppKit
import ScannerKit
import SwiftUI

struct HitLogView: View {
    @EnvironmentObject private var scanner: ScannerController
    @State private var filter = ""
    @State private var selection = Set<HitRecord.ID>()
    @StateObject private var player = ClipPlayer()

    private var rows: [HitRecord] {
        guard !filter.isEmpty else { return scanner.hits }
        return scanner.hits.filter {
            TextSearch.matches(filter, in: [$0.system, $0.department, $0.channel, $0.tgid, $0.frequency, $0.unitID,
                                            $0.transcript])
        }
    }

    @TableColumnBuilder<HitRecord, Never>
    private var idColumns: some TableColumnContent<HitRecord, Never> {
        TableColumn("Freq", value: \.frequency).width(min: 80, ideal: 100)
        TableColumn("TGID", value: \.tgid).width(min: 60, ideal: 80)
        TableColumn("Unit ID", value: \.unitID).width(min: 60, ideal: 80)
        TableColumn("Site", value: \.site)
    }

    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("") { h in
                if let clip = h.clip {
                    let key = h.id.uuidString
                    Button { player.toggle(key, clips: [clip]) } label: {
                        Image(systemName: player.playingKey == key ? "stop.circle.fill" : "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(player.playingKey == key ? "Stop" : "Play the recording of this call")
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip]) }
                    }
                }
            }
            .width(24)
            TableColumn("Time") { h in Text(h.start.formatted(date: .omitted, time: .standard)).monospacedDigit() }
                .width(min: 80, ideal: 90)
            TableColumn("Dur") { h in Text(String(format: "%.1fs", h.duration)).monospacedDigit() }
                .width(50)
            TableColumn("System", value: \.system)
            TableColumn("Department", value: \.department)
            TableColumn("Channel") { h in
                HStack(spacing: 4) {
                    Text(h.channel).bold()
                    if h.nameFromRR {
                        Text("RR")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            .foregroundStyle(.secondary)
                            .help("Not in your favorites: name from RadioReference")
                    }
                }
            }
            TableColumn("Transcript") { h in
                Text(h.transcript ?? "")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(h.transcript ?? "")
                    .textSelection(.enabled)
            }
            .width(min: 120, ideal: 260)
            // Separate builder: a Table builder takes at most 10 columns directly.
            idColumns
        }
        .searchable(text: $filter, prompt: "Filter hits and transcripts")
        .onDisappear { player.stop() }
        .navigationTitle("Hit Log")
        .navigationSubtitle("\(scanner.hits.count) transmissions")
        .toolbar {
            Button { scanner.exportHitsCSV() } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                .disabled(scanner.hits.isEmpty)
            Button(role: .destructive) { scanner.hits.removeAll() } label: { Label("Clear", systemImage: "trash") }
                .disabled(scanner.hits.isEmpty)
        }
    }
}
