import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            RadioReferenceSettings()
                .tabItem { Label("RadioReference", systemImage: "globe") }
            ScannerSettings()
                .tabItem { Label("Scanner", systemImage: "dot.radiowaves.left.and.right") }
        }
        .frame(width: 560, height: 340)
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
