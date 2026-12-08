import ScannerKit
import SwiftUI

struct LiveView: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        VStack(spacing: 0) {
            ConnectionBar()
            Divider()
            ScrollView {
                HStack(alignment: .top, spacing: 20) {
                    VStack(spacing: 16) {
                        if scanner.info?.isInMenu == true {
                            MenuPanel()
                        } else {
                            ScannerDisplay(info: scanner.info, connected: scanner.isConnected)
                        }
                        LevelControls()
                        AudioStrip()
                    }
                    .frame(minWidth: 420)
                    KeypadView()
                        .frame(width: 300)
                }
                .padding(20)

                RecentHits()
                    .padding([.horizontal, .bottom], 20)
            }
        }
        .navigationTitle("Live Control")
    }
}

struct ConnectionBar: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        HStack {
            Picker("Port", selection: $scanner.selectedPort) {
                if scanner.availablePorts.isEmpty { Text("No USB scanner found").tag(String?.none) }
                ForEach(scanner.availablePorts, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .frame(maxWidth: 320)
            .disabled(scanner.isConnected)

            Button { scanner.refreshPorts() } label: { Image(systemName: "arrow.clockwise") }
                .help("Rescan serial ports")
                .disabled(scanner.isConnected)

            Button(scanner.state == .disconnected ? "Connect" : "Disconnect") {
                scanner.state == .disconnected ? scanner.connect() : scanner.disconnect()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(scanner.usbSwitch != .none)

            USBModeMenu()

            Spacer()
            if let updated = scanner.lastUpdate, scanner.isConnected {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let age = Date().timeIntervalSince(updated)
                    Label(age < 3 ? "Live" : "Stale \(Int(age))s", systemImage: age < 3 ? "wave.3.right" : "exclamationmark.triangle")
                        .foregroundStyle(age < 3 ? .green : .orange)
                        .font(.caption)
                }
            }
        }
        .padding(10)
    }
}

/// Reboots the scanner into SD card (Mass Storage) or Serial Port mode.
struct USBModeMenu: View {
    @EnvironmentObject private var scanner: ScannerController
    @EnvironmentObject private var favorites: FavoritesStore

    var body: some View {
        if scanner.usbSwitch != .none {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(scanner.usbSwitch == .toMassStorage ? "Waiting for SD card…" : "Waiting for serial port…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Menu {
                Button("Reboot into SD Card Mode") { scanner.switchToMassStorage() }
                    .disabled(!scanner.canSwitchToMassStorage)
                Button("Reboot into Serial Mode") { scanner.switchToSerial(favorites: favorites) }
                    .disabled(!scanner.canSwitchToSerial)
            } label: {
                Label("USB Mode", systemImage: "cable.connector")
            }
            .fixedSize()
            .help("SD Card mode mounts the scanner's card for editing favorites; Serial mode is for Live Control.")
        }
    }
}

struct ScannerDisplay: View {
    let info: ScannerInfo?
    let connected: Bool
    @EnvironmentObject private var activity: ActivityStore

    /// RadioReference's name when the scanner only shows a TGID (ID Search, not in favorites).
    private var rrName: RRTalkgroupNames.Entry? {
        guard let info, info.channelName == nil, let tgid = info.tgid, let system = info.systemName else { return nil }
        return activity.talkgroupName(system: system, tgid: tgid)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(info?.mode ?? (connected ? "Waiting for status…" : "Disconnected"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let info {
                    flags(info)
                    SignalBars(level: info.signal)
                }
            }
            if let list = info?.favoritesListName {
                Text(list).font(.caption).foregroundStyle(.secondary)
            }
            Text(info?.systemName ?? " ")
                .font(.title3.weight(.medium))
            Text(info?.departmentName ?? rrName?.description ?? " ")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(info?.channelName ?? rrName.map { "\($0.name) · RR" }
                ?? info?.tgid.map { "TGID \(CallRecord.normalize(tgid: $0))" } ?? " ")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(info?.signal ?? 0 > 0 ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            HStack(spacing: 16) {
                if let f = info?.frequency { field("FREQ", f) }
                if let t = info?.tgid { field("TGID", t) }
                if let u = info?.unitID { field("UID", u) }
                if let s = info?.siteName { field("SITE", s) }
                if let r = info?.rssi { field("RSSI", r) }
            }
            if let lines = info?.displayText, !lines.isEmpty {
                Divider()
                Text(lines.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }

    @ViewBuilder
    private func flags(_ info: ScannerInfo) -> some View {
        HStack(spacing: 4) {
            if info.isHold { Badge(text: "HOLD", color: .orange) }
            if info.property("Att") == "On" { Badge(text: "ATT", color: .blue) }
            if info.property("Rec") == "On" { Badge(text: "REC", color: .red) }
            if let p25 = info.property("P25Status"), p25 != "None" { Badge(text: p25, color: .purple) }
            if info.property("Mute") == "Mute" { Badge(text: "MUTE", color: .gray) }
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }
}

struct SignalBars: View {
    let level: Int // 0...5
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1 ... 5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= level ? Color.green : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: CGFloat(3 + i * 3))
            }
        }
        .accessibilityLabel("Signal \(level) of 5")
    }
}

struct LevelControls: View {
    @EnvironmentObject private var scanner: ScannerController
    @State private var volume: Double = 8
    @State private var squelch: Double = 3
    @State private var editingVolume = false
    @State private var editingSquelch = false

    var body: some View {
        GroupBox {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Volume")
                    Slider(value: $volume, in: Double(scanner.volumeRange.lowerBound) ... Double(scanner.volumeRange.upperBound), step: 1) {
                        editingVolume = $0
                        if !$0 { scanner.setVolume(Int(volume)) }
                    }
                    Text("\(Int(volume))").monospacedDigit().frame(width: 28)
                }
                GridRow {
                    Text("Squelch")
                    Slider(value: $squelch, in: Double(scanner.squelchRange.lowerBound) ... Double(scanner.squelchRange.upperBound), step: 1) {
                        editingSquelch = $0
                        if !$0 { scanner.setSquelch(Int(squelch)) }
                    }
                    Text("\(Int(squelch))").monospacedDigit().frame(width: 28)
                }
            }
            .disabled(!scanner.isConnected)
        }
        .onChange(of: scanner.info?.volume) { _, v in if let v, !editingVolume { volume = Double(v) } }
        .onChange(of: scanner.info?.squelch) { _, v in if let v, !editingSquelch { squelch = Double(v) } }
    }
}

struct KeypadView: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        GroupBox("Front Panel") {
            VStack(spacing: 10) {
                HStack {
                    key("System", .system, help: "System key (press = hold on system)")
                    key("Dept", .department, help: "Department key (press = hold on department)")
                    key("Channel", .channel, help: "Channel key (press = hold on channel)")
                }
                HStack {
                    key("Menu", .menu)
                    key("Func", .function)
                    key("Avoid", .avoid)
                    key("Replay", .replay)
                }
                HStack(spacing: 14) {
                    iconKey("arrow.counterclockwise", .knobLeft, help: "Rotate knob left")
                    iconKey("circle.circle", .knobPush, help: "Push knob")
                    iconKey("arrow.clockwise", .knobRight, help: "Rotate knob right")
                }
                .padding(.vertical, 4)
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow { digit(.one); digit(.two); digit(.three) }
                    GridRow { digit(.four); digit(.five); digit(.six) }
                    GridRow { digit(.seven); digit(.eight); digit(.nine) }
                    GridRow { key(".No", .decimal); digit(.zero); key("E/Yes", .enter) }
                }
                Text("⌥-click any key for a long press")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(6)
            .disabled(!scanner.isConnected)
        }
    }

    private func send(_ k: ScannerKey) {
        scanner.press(k, long: NSEvent.modifierFlags.contains(.option))
    }

    private func key(_ title: String, _ k: ScannerKey, help: String? = nil) -> some View {
        Button(title) { send(k) }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
            .help(help ?? title)
    }

    private func iconKey(_ symbol: String, _ k: ScannerKey, help: String) -> some View {
        Button { send(k) } label: { Image(systemName: symbol).font(.title2).frame(width: 36, height: 28) }
            .buttonStyle(.bordered)
            .help(help)
    }

    private func digit(_ k: ScannerKey) -> some View {
        Button { send(k) } label: { Text(k.rawValue).font(.title3.monospacedDigit()).frame(width: 48, height: 26) }
            .buttonStyle(.bordered)
    }
}

struct RecentHits: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        GroupBox("Recent Activity") {
            if scanner.hits.isEmpty {
                Text("Transmissions will appear here while connected.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                VStack(spacing: 4) {
                    ForEach(scanner.hits.prefix(12)) { hit in
                        HStack {
                            Text(hit.start, style: .time).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 90, alignment: .leading)
                            Text(hit.channel).bold().frame(maxWidth: .infinity, alignment: .leading)
                            Text(hit.department).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            Text(hit.tgid.isEmpty ? hit.frequency : hit.tgid).monospaced().frame(width: 120, alignment: .trailing)
                            Text(String(format: "%.0fs", hit.duration)).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        .font(.callout)
                    }
                }
                .padding(4)
            }
        }
    }
}
