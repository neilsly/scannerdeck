import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ScannerKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            RadioReferenceSettings()
                .tabItem { Label("RadioReference", systemImage: "globe") }
            ScannerSettings()
                .tabItem { Label("Scanner", systemImage: "dot.radiowaves.left.and.right") }
            AudioSettings()
                .tabItem { Label("Audio", systemImage: "waveform") }
            TranscriptionSettings()
                .tabItem { Label("Transcription", systemImage: "text.bubble") }
            WebAccessSettings()
                .tabItem { Label("Web Access", systemImage: "network") }
        }
        .frame(width: 560, height: 460)
    }
}

struct RadioReferenceSettings: View {
    @EnvironmentObject private var rr: RadioReferenceStore

    var body: some View {
        Form {
            TextField("Username", text: $rr.credentials.username)
            SecureField("Password", text: $rr.credentials.password)
            TextField("API App Key", text: $rr.credentials.appKey)
            Text("Database access requires a RadioReference Premium subscription and a free Web Service application key from your RadioReference account. Credentials are stored in your login Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Link("Get an API key…", destination: URL(string: "https://www.radioreference.com/account/api")!)
                Spacer()
                Button("Check & Save") { Task { await rr.validateAndSaveCredentials() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(rr.credentialCheck == .checking)
            }
            checkResult
        }
        .padding(20)
        .onChange(of: rr.credentials) { _, _ in
            if rr.credentialCheck != .checking { rr.credentialCheck = nil }
        }
    }

    @ViewBuilder private var checkResult: some View {
        switch rr.credentialCheck {
        case nil:
            EmptyView()
        case .checking:
            HStack { ProgressView().controlSize(.small); Text("Checking with RadioReference…") }
        case let .valid(account):
            Label("Login OK\(account.username.isEmpty ? "" : " for \(account.username)")\(account.subscriptionExpires.isEmpty ? "" : ". Premium expires \(account.subscriptionExpires)"). Saved.",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .rejected(message):
            Label("Not saved. \(message)", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        case let .unverified(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }
}

struct ScannerSettings: View {
    @EnvironmentObject private var scanner: ScannerController

    var body: some View {
        Form {
            Stepper(value: $scanner.pushIntervalMs, in: 100 ... 5000, step: 100) {
                Text("Status update interval: \(scanner.pushIntervalMs) ms")
            }
            .onChange(of: scanner.pushIntervalMs) { _, _ in scanner.restartPush() }
            Stepper(value: $scanner.massStorageMinutes, in: 1 ... 160) {
                Text("SD Card mode time limit: \(scanner.massStorageMinutes) min")
            }
            Text("Scanner ▸ Reboot into SD Card Mode mounts the scanner's SD card for editing favorites. The scanner reboots back into Serial mode when you choose Reboot into Serial Mode (which ejects the card) or when the time limit runs out.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }
}

/// Settings ▸ Web Access: serve ScannerDeck to a browser on this Mac or on your network.
struct WebAccessSettings: View {
    @EnvironmentObject private var web: WebServerController
    @State private var portText = ""
    @State private var portError: String?
    @State private var confirmNewCode = false

    var body: some View {
        ScrollView {
            Form {
                Toggle("Enable Web Access", isOn: $web.enabled)
                HStack {
                    TextField("Port", text: $portText)
                        .frame(width: 140)
                        .onSubmit(applyPort)
                    Button("Apply", action: applyPort)
                        .disabled(portText == String(web.port))
                    if let portError { Text(portError).font(.caption).foregroundStyle(.red) }
                }
                Picker("Allow", selection: $web.scope) {
                    Text("This Mac only").tag(WebScope.localhost)
                    Text("Devices on my network").tag(WebScope.lan)
                }
                .pickerStyle(.radioGroup)

                if web.scope == .lan {
                    LabeledContent("Access code") {
                        HStack {
                            Text(web.accessCode).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            Button("New Code") { confirmNewCode = true }
                        }
                    }
                }

                statusLine

                if web.enabled, let url = web.shareURL {
                    LabeledContent("Address") {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top) {
                                Text(url.absoluteString).textSelection(.enabled).lineLimit(2)
                                Spacer()
                                Button("Copy") { copy(url.absoluteString) }
                                Button("Open in Browser") { NSWorkspace.shared.open(url) }
                            }
                            if !web.alternateURLs.isEmpty {
                                Text("Or: " + web.alternateURLs.map(\.absoluteString).joined(separator: "  "))
                                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                    if web.scope == .lan, let qr = Self.qrCode(url.absoluteString) {
                        LabeledContent("Phone") {
                            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 120, height: 120)
                                .help("Scan with your phone's camera to open ScannerDeck")
                        }
                    }
                }

                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .onAppear { portText = String(web.port) }
        .onChange(of: web.port) { _, p in portText = String(p) }
        .confirmationDialog("Make a new access code?", isPresented: $confirmNewCode) {
            Button("New Code", role: .destructive) { web.regenerateCode() }
        } message: {
            Text("Every browser signed in with the current code will need the new one.")
        }
    }

    private var caption: String {
        var text = "Web Access serves ScannerDeck as a web page: live status, the keypad, hits, site activity, clips and the console."
        if web.scope == .lan {
            text += " Traffic is unencrypted HTTP, and anyone with the access code can control the scanner, so only use it on a network you trust."
                + " If macOS asks whether to accept incoming connections, choose Allow. \"Block all incoming connections\" in the firewall settings stops it from working."
        }
        text += " The Mac must stay awake; ScannerDeck keeps running when its window is closed while Web Access is on."
        return text
    }

    @ViewBuilder private var statusLine: some View {
        switch web.status {
        case .stopped:
            Label(web.enabled ? "Starting…" : "Off", systemImage: "circle")
                .foregroundStyle(.secondary)
        case .starting:
            HStack { ProgressView().controlSize(.small); Text("Starting…") }
        case let .running(port):
            Label("Running on port \(port)" + (web.clientCount > 0 ? " · \(web.clientCount) browser\(web.clientCount == 1 ? "" : "s") connected" : ""),
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case let .failed(message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    private func applyPort() {
        guard let p = Int(portText.trimmingCharacters(in: .whitespaces)), WebServerController.portRange.contains(p) else {
            portError = "Use a port from \(WebServerController.portRange.lowerBound) to \(WebServerController.portRange.upperBound)."
            return
        }
        portError = nil
        if p != web.port { web.port = p }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func qrCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
