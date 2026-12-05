import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (no .app bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ScannerDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var scanner = ScannerController()
    @StateObject private var favorites = FavoritesStore()
    @StateObject private var radioReference = RadioReferenceStore()
    @StateObject private var areaSetup = AreaSetupStore()
    @StateObject private var activity = ActivityStore()

    var body: some Scene {
        WindowGroup("ScannerDeck") {
            ContentView()
                .environmentObject(scanner)
                .environmentObject(favorites)
                .environmentObject(radioReference)
                .environmentObject(areaSetup)
                .environmentObject(activity)
                .onAppear { scanner.activity = activity }
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands {
            CommandMenu("Scanner") {
                Button(scanner.isConnected ? "Disconnect" : "Connect") {
                    scanner.isConnected ? scanner.disconnect() : scanner.connect()
                }
                .keyboardShortcut("k", modifiers: [.command])
                Button("Refresh Ports") { scanner.refreshPorts() }
                Divider()
                Button("Reboot into SD Card Mode") { scanner.switchToMassStorage() }
                    .disabled(!scanner.canSwitchToMassStorage)
                Button("Reboot into Serial Mode") { scanner.switchToSerial(favorites: favorites) }
                    .disabled(!scanner.canSwitchToSerial)
            }
            CommandGroup(after: .saveItem) {
                Button("Save Favorites to Card") { favorites.save() }
                    .keyboardShortcut("s", modifiers: [.command])
                    .disabled(!favorites.isDirty)
                Button("Open Favorites Folder…") { favorites.chooseFolder() }
                    .keyboardShortcut("o", modifiers: [.command])
            }
        }

        WindowGroup("Clips", id: "clips", for: ClipListID.self) { $id in
            if let id {
                ClipsWindow(id: id)
                    .environmentObject(activity)
            }
        }
        .defaultSize(width: 520, height: 420)

        Settings {
            SettingsView()
                .environmentObject(scanner)
                .environmentObject(radioReference)
        }
    }
}
