import ScannerKit
import SwiftUI

enum Section: String, CaseIterable, Identifiable {
    case live = "Live Control"
    case hits = "Hit Log"
    case console = "Console"
    case activity = "Site Activity"
    case areaSetup = "Program My Area"
    case favorites = "Favorites (SD Card)"
    case radioReference = "RadioReference"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .live: return "dot.radiowaves.left.and.right"
        case .hits: return "list.bullet.rectangle"
        case .console: return "terminal"
        case .activity: return "chart.bar.xaxis"
        case .areaSetup: return "location.magnifyingglass"
        case .favorites: return "star"
        case .radioReference: return "globe"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var scanner: ScannerController
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var rr: RadioReferenceStore
    @EnvironmentObject private var activity: ActivityStore
    @EnvironmentObject private var area: AreaSetupStore
    @State private var section: Section? = .live

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                SwiftUI.Section("Scanner") {
                    ForEach([Section.live, .hits, .activity, .console]) { s in
                        // .tag must be outermost, or the row can't be selected.
                        Label(s.rawValue, systemImage: s.icon)
                            .badge(s == .activity ? activity.pendingRuns.count : 0)
                            .tag(s)
                    }
                }
                SwiftUI.Section("Programming") {
                    ForEach([Section.areaSetup, .favorites, .radioReference]) { s in
                        Label(s.rawValue, systemImage: s.icon).tag(s)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { ConnectionBadge().padding(10) }
        } detail: {
            switch section ?? .live {
            case .live: LiveView()
            case .hits: HitLogView()
            case .console: ConsoleView()
            case .activity: ActivityView()
            case .areaSetup: AreaSetupView()
            case .favorites: FavoritesView()
            case .radioReference: RadioReferenceView()
            }
        }
        .onAppear { activity.scanCard() }
        // Fill in RadioReference names for logged systems at launch, after imports, and
        // once a login is entered.
        .task(id: "\(activity.systems)|\(rr.hasCredentials)") {
            activity.autoMatchAll(candidates: (area.county?.systems ?? []) + (rr.county?.systems ?? []),
                                  zip: area.zip, using: rr.hasCredentials ? rr.client : nil)
        }
        .onChange(of: scanner.cardMountedAt) { _, _ in
            favorites.reloadFromMountedCard()
            // New Discovery runs on the card take priority: that's usually why it was mounted.
            activity.scanCard()
            section = activity.pendingRuns.isEmpty ? .favorites : .activity
        }
        .alert("Error", isPresented: errorBinding, actions: { Button("OK") { clearErrors() } }, message: {
            Text(scanner.lastError ?? favorites.errorMessage ?? rr.errorMessage ?? "")
        })
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { scanner.lastError != nil || favorites.errorMessage != nil || rr.errorMessage != nil },
            set: { if !$0 { clearErrors() } }
        )
    }

    private func clearErrors() {
        scanner.lastError = nil
        favorites.errorMessage = nil
        rr.errorMessage = nil
    }
}

struct ConnectionBadge: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption.bold())
                if !scanner.firmware.isEmpty {
                    Text(scanner.firmware).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var color: Color {
        switch scanner.state {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .secondary
        }
    }

    private var title: String {
        switch scanner.usbSwitch {
        case .toMassStorage: return "Switching to SD card…"
        case .toSerial: return "Switching to serial…"
        case .none: break
        }
        switch scanner.state {
        case .connected: return scanner.model.isEmpty ? "Connected" : scanner.model
        case .connecting: return "Connecting…"
        case .disconnected: return "Not connected"
        }
    }
}
