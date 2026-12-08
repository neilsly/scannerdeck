import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (no .app bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Keeps running with no windows while Web Access is on, so the web server stays up.
    /// Clicking the Dock icon reopens the main window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: WebServerController.enabledKey)
    }
}

@main
struct ScannerDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var scanner = ScannerController()
    @StateObject private var favorites = FavoritesStore()
    @StateObject private var radioReference = RadioReferenceStore()
    @StateObject private var areaSetup = AreaSetupStore()
    @StateObject private var activity = ActivityStore()
    @StateObject private var web = WebServerController()
    @StateObject private var audio = AudioStore()
    @StateObject private var transcription = TranscriptionStore()

    var body: some Scene {
        WindowGroup("ScannerDeck") {
            ContentView()
                .environmentObject(scanner)
                .environmentObject(favorites)
                .environmentObject(radioReference)
                .environmentObject(areaSetup)
                .environmentObject(activity)
                .environmentObject(audio)
                .environmentObject(transcription)
                .onAppear {
                    scanner.activity = activity
                    scanner.audio = audio
                    audio.attach(scanner: scanner, activity: activity)
                    web.attach(scanner: scanner, activity: activity, favorites: favorites, audio: audio)
                    transcription.attach(scanner: scanner, clipsRoot: activity.clipsRoot)
                    let transcription = transcription
                    audio.onClipFinished = { transcription.clipFinished($0) }
                    // Fetch RadioReference talkgroup names for each trunked system the scanner
                    // scans, so ID Search hits are named as they come in.
                    // The stores live as long as the app, so plain captures are fine.
                    let activity = activity, rr = radioReference, area = areaSetup
                    scanner.onTrunkedSystemSeen = { system in
                        let candidates = (area.county?.systems ?? []) + (rr.county?.systems ?? [])
                        let client = rr.hasCredentials ? rr.client : nil
                        Task {
                            await activity.prefetchNames(system: system, candidates: candidates, zip: area.zip, using: client)
                        }
                    }
                }
                .onReceive(activity.$nameTables.combineLatest(activity.$rrSystemIDs)
                    .receive(on: DispatchQueue.main)) { _ in scanner.applyTalkgroupNames() }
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
                    .environment(\.transcriptionStore, transcription)
            }
        }
        .defaultSize(width: 760, height: 420)

        Settings {
            SettingsView()
                .environmentObject(scanner)
                .environmentObject(radioReference)
                .environmentObject(web)
                .environmentObject(audio)
                .environmentObject(activity)
                .environmentObject(transcription)
        }
    }
}
