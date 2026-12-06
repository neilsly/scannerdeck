import Darwin
import Foundation
import ScannerKit
import SystemConfiguration

/// Owns the web server: persisted settings, start/stop, and status for Settings ▸ Web Access.
@MainActor
final class WebServerController: ObservableObject {
    enum Status: Equatable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    static let enabledKey = "web.enabled"
    static let portKey = "web.port"
    static let scopeKey = "web.scope"
    static let codeKey = "web.accessCode"
    static let defaultPort = 8642
    static let portRange = 1024 ... 65535

    private let defaults = UserDefaults.standard

    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey); apply() }
    }

    @Published var port: Int {
        didSet { defaults.set(port, forKey: Self.portKey); apply() }
    }

    @Published var scope: WebScope {
        didSet {
            defaults.set(scope.rawValue, forKey: Self.scopeKey)
            if scope == .lan { ensureCode() }
            apply()
        }
    }

    @Published private(set) var accessCode: String

    @Published private(set) var status: Status = .stopped
    /// Browsers with a live event stream open.
    @Published private(set) var clientCount = 0

    private weak var scanner: ScannerController?
    private weak var activity: ActivityStore?
    private weak var favorites: FavoritesStore?
    private weak var audio: AudioStore?
    private var attached = false

    private var server: HTTPServer?
    private var api: WebAPI?
    private var hub: WebEventHub?
    private var activityToken: NSObjectProtocol?
    private var pendingApply: Task<Void, Never>?
    /// Ignores state callbacks from a server that has since been replaced.
    private var generation = 0

    init() {
        enabled = defaults.bool(forKey: Self.enabledKey)
        let storedPort = defaults.integer(forKey: Self.portKey)
        port = storedPort == 0 ? Self.defaultPort : storedPort
        scope = WebScope(rawValue: defaults.string(forKey: Self.scopeKey) ?? "") ?? .localhost
        accessCode = defaults.string(forKey: Self.codeKey) ?? ""
    }

    /// Connects the stores and starts the server if enabled. Safe to call more than once
    /// (`onAppear` runs again for every new window).
    func attach(scanner: ScannerController, activity: ActivityStore, favorites: FavoritesStore, audio: AudioStore? = nil) {
        guard !attached else { return }
        attached = true
        self.audio = audio
        self.scanner = scanner
        self.activity = activity
        self.favorites = favorites
        apply()
    }

    /// Restarts the server with the current settings, debounced so typing in Settings
    /// doesn't restart it on every change.
    func apply() {
        guard attached else { return }
        pendingApply?.cancel()
        pendingApply = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.restart()
        }
    }

    /// Makes a new access code. Every browser signed in with the old one must sign in again.
    func regenerateCode() {
        accessCode = AccessCode.generate()
        defaults.set(accessCode, forKey: Self.codeKey)
        api?.policy.code = accessCode
        api?.limiter.reset()
        // Signed-in browsers' live streams were authorised with the old code: end them so they
        // reconnect and have to authenticate again.
        server?.closeEventStreams()
    }

    private func ensureCode() {
        if accessCode.isEmpty {
            accessCode = AccessCode.generate()
            defaults.set(accessCode, forKey: Self.codeKey)
        }
    }

    // MARK: Server lifecycle

    /// Stops the current server, waits for it to release the port, then starts a new one.
    private func restart() {
        let hadServer = server != nil
        let gen = stopServer { [weak self] gen in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.startServer(generation: gen)
            }
        }
        if !hadServer { startServer(generation: gen) }
    }

    private func startServer(generation gen: Int) {
        guard enabled, let scanner, let activity, let favorites else {
            status = .stopped
            return
        }
        guard Self.portRange.contains(port) else {
            status = .failed("Choose a port from \(Self.portRange.lowerBound) to \(Self.portRange.upperBound).")
            return
        }
        if scope == .lan { ensureCode() }
        let policy = AccessPolicy(scope: scope, code: accessCode, port: UInt16(port))
        let api = WebAPI(scanner: scanner, activity: activity, favorites: favorites, audio: audio, policy: policy)
        let server = HTTPServer(port: UInt16(port), loopbackOnly: scope == .localhost) { [api] req in
            await api.handle(req)
        }
        server.onEventStreamCountChange { [weak self] n in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.clientCount = n
            }
        }
        self.api = api
        self.server = server
        hub = WebEventHub(server: server, api: api)
        status = .starting
        let requestedPort = port
        server.start { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                switch state {
                case let .ready(p):
                    self.status = .running(port: p)
                    if self.activityToken == nil {
                        self.activityToken = ProcessInfo.processInfo.beginActivity(
                            options: .userInitiatedAllowingIdleSystemSleep, reason: "ScannerDeck web access")
                    }
                case let .failed(message, addressInUse):
                    self.status = .failed(addressInUse
                        ? "Port \(requestedPort) is already in use by another app. Choose a different port."
                        : "Couldn't start the web server: \(message)")
                    self.stopServer()
                case .stopped:
                    break
                }
            }
        }
    }

    /// Tears the server down. `released` runs (with the new generation) once the old listener
    /// has let go of the port; it isn't called when there was no server.
    @discardableResult
    private func stopServer(released: (@Sendable (Int) -> Void)? = nil) -> Int {
        generation += 1
        let gen = generation
        hub?.cancel()
        hub = nil
        if let server {
            if let released {
                server.stop { @Sendable in released(gen) }
            } else {
                server.stop()
            }
        }
        server = nil
        api = nil
        clientCount = 0
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        if case .failed = status {} else { status = .stopped }
        return gen
    }

    // MARK: Addresses

    var isRunning: Bool {
        if case .running = status { return true }
        return false
    }

    /// The address to open: 127.0.0.1 for this Mac only, or `<name>.local` with the code for LAN.
    var shareURL: URL? {
        switch scope {
        case .localhost:
            return URL(string: "http://127.0.0.1:\(port)/")
        case .lan:
            guard let host = Self.localHostName() else { return alternateURLs.first }
            return URL(string: "http://\(host):\(port)/?code=\(accessCode)")
        }
    }

    /// The same address by IPv4 address, for devices that don't resolve `.local` names.
    var alternateURLs: [URL] {
        guard scope == .lan else { return [] }
        return Self.ipv4Addresses().compactMap { URL(string: "http://\($0):\(port)/?code=\(accessCode)") }
    }

    /// This Mac's Bonjour name, e.g. `Neils-MacBook.local`.
    static func localHostName() -> String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name + ".local"
    }

    static func ipv4Addresses() -> [String] {
        var out: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("169.254."), !out.contains(ip) { out.append(ip) }
        }
        return out
    }
}
