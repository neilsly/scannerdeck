import Combine
import Foundation
import ScannerKit

/// Routes web requests to the app's stores (docs/WEB_PLAN.md §2). Runs on the main actor;
/// the HTTP server hops here for each request and writes the response on its own queue.
///
/// Handlers must never show modal UI (`NSAlert`, `NSSavePanel`): that would block the main
/// actor and every other request.
@MainActor
final class WebAPI {
    typealias Route = @MainActor (HTTPRequest, [String: String]) async -> HTTPResponse

    let scanner: ScannerController
    let activity: ActivityStore
    /// Live audio (nil in builds without it; the web UI then hides the audio card).
    let audio: AudioStore?
    let favorites: FavoritesStore
    /// Replaced in place when the access code changes; existing cookies stop working at once.
    var policy: AccessPolicy
    let limiter = FailedAttemptLimiter()

    private var router = HTTPRouter<Route>()
    private(set) var clips: ClipCatalog
    private var clipSubscription: AnyCancellable?
    /// WAV header info by path, valid while the file size is unchanged.
    var wavCache: [String: (size: Int, info: WAVInfo?)] = [:]
    /// A web-started import is running (between runs `activity.busy` is briefly nil). Static so
    /// it survives the server restarting while an import is in progress.
    static var importing = false

    static let unauthorizedMessage =
        "Access code required. Open the link shown in ScannerDeck ▸ Settings ▸ Web Access, or enter the code."

    init(scanner: ScannerController, activity: ActivityStore, favorites: FavoritesStore, audio: AudioStore? = nil,
         policy: AccessPolicy) {
        self.scanner = scanner
        self.activity = activity
        self.audio = audio
        self.favorites = favorites
        self.policy = policy
        let root = activity.clipsRoot ?? URL(fileURLWithPath: "/nonexistent-scannerdeck-clips", isDirectory: true)
        clips = ClipCatalog(index: activity.clipIndex, root: root)
        // `@Published` emits the new value before the property changes; use the value passed in.
        clipSubscription = activity.$clipIndex.sink { [weak self] index in
            self?.clips = ClipCatalog(index: index, root: root)
        }
        registerRoutes()
    }

    private func registerRoutes() {
        func add(_ method: String, _ pattern: String, _ route: @escaping Route) { router.add(method, pattern, route) }

        add("GET", "/api/session") { [unowned self] r, _ in sessionInfo(r) }
        add("POST", "/api/session") { [unowned self] r, _ in login(r) }
        add("POST", "/api/session/logout") { _, _ in Self.logout() }

        add("GET", "/api/events") { [unowned self] _, _ in events() }

        add("GET", "/api/status") { [unowned self] _, _ in .json(LiveStatusDTO(scanner)) }
        add("POST", "/api/scanner/ports/refresh") { [unowned self] _, _ in refreshPorts() }
        add("POST", "/api/scanner/connect") { [unowned self] r, _ in connect(r) }
        add("POST", "/api/scanner/disconnect") { [unowned self] _, _ in disconnect() }
        add("POST", "/api/scanner/key") { [unowned self] r, _ in key(r) }
        add("POST", "/api/scanner/volume") { [unowned self] r, _ in level(r, squelch: false) }
        add("POST", "/api/scanner/squelch") { [unowned self] r, _ in level(r, squelch: true) }
        add("POST", "/api/scanner/usb-mode") { [unowned self] r, _ in usbMode(r) }
        add("POST", "/api/scanner/id-search") { [unowned self] r, _ in await idSearch(r) }
        add("POST", "/api/errors/dismiss") { [unowned self] _, _ in dismissError() }

        add("GET", "/api/hits") { [unowned self] r, _ in hits(r) }
        add("GET", "/api/hits.csv") { [unowned self] r, _ in hitsCSV(r) }
        add("POST", "/api/hits/clear") { [unowned self] _, _ in clearHits() }

        add("GET", "/api/console") { [unowned self] r, _ in console(r) }
        add("POST", "/api/console/send") { [unowned self] r, _ in sendCommand(r) }
        add("POST", "/api/console/clear") { [unowned self] _, _ in clearConsole() }
        add("POST", "/api/console/options") { [unowned self] r, _ in consoleOptions(r) }

        add("GET", "/api/activity") { [unowned self] _, _ in .json(ActivityOverviewDTO(activity)) }
        add("GET", "/api/activity/talkgroups") { [unowned self] r, _ in talkgroups(r) }
        add("GET", "/api/activity/program-plan") { [unowned self] r, _ in programPlan(r) }
        add("POST", "/api/activity/recording") { [unowned self] r, _ in setRecording(r) }

        add("GET", "/api/discovery") { [unowned self] _, _ in .json(DiscoveryStateDTO(activity)) }
        add("POST", "/api/discovery/rescan") { [unowned self] _, _ in rescan() }
        add("POST", "/api/discovery/import") { [unowned self] r, _ in await importRuns(r) }

        add("GET", "/api/audio") { [unowned self] _, _ in audioStatus() }
        add("POST", "/api/audio/record") { [unowned self] r, _ in setAudioRecord(r) }
        add("GET", "/api/audio/live") { [unowned self] r, _ in audioLive(r) }

        add("GET", "/api/clips") { [unowned self] r, _ in await clipList(r) }
        add("GET", "/clips/:file") { [unowned self] r, p in clipFile(r, file: p["file"] ?? "") }

        add("GET", "/api/favorites") { [unowned self] _, _ in .json(FavoritesDTO(favorites)) }
        add("GET", "/api/favorites/lists/:list/systems/:system") { [unowned self] _, p in
            favoritesSystem(list: p["list"] ?? "", system: p["system"] ?? "")
        }
    }

    // MARK: Dispatch

    func handle(_ req: HTTPRequest) async -> HTTPResponse {
        let isClip = req.path.hasPrefix("/clips/")
        if case let .forbidden(message) = policy.checkHostAndOrigin(req) {
            return isClip ? .text(message, status: .forbidden) : .error(.forbidden, code: "forbidden", message: message)
        }

        if WebAssets.isAssetPath(req.path) {
            guard req.method == "GET" || req.method == "HEAD" else { return Self.methodNotAllowed(["GET", "HEAD"]) }
            if req.path == "/" || req.path == "/index.html", req.query["code"] != nil { return codeLink(req) }
            return WebAssets.response(for: req.path, ifNoneMatch: req.header("if-none-match"))
                ?? .text("Not found", status: .notFound)
        }

        let isAPI = req.path == "/api" || req.path.hasPrefix("/api/")
        guard isAPI || isClip else { return .text("Not found", status: .notFound) }

        if req.method == "OPTIONS" {
            if case let .methodNotAllowed(allow) = router.match(method: "OPTIONS", path: req.path) {
                return Self.methodNotAllowed(allow)
            }
            return Self.methodNotAllowed(["GET", "HEAD", "POST"])
        }

        if req.method == "POST" {
            guard req.hasJSONContentType else {
                return .error(.unsupportedMediaType, code: "unsupported_media_type",
                              message: "POST requests must send Content-Type: application/json.")
            }
            guard (try? JSONSerialization.jsonObject(with: req.body, options: [.fragmentsAllowed])) != nil else {
                return Self.badRequest("The request body must be JSON ({} when there are no parameters).")
            }
        }

        let isSession = req.path == "/api/session" || req.path == "/api/session/logout"
        if !isSession {
            switch policy.authorize(req, limiter: limiter) {
            case .allowed: break
            case .unauthorized: return .error(.unauthorized, code: "unauthorized", message: Self.unauthorizedMessage)
            case .rateLimited: return Self.rateLimited()
            case let .forbidden(message): return .error(.forbidden, code: "forbidden", message: message)
            }
        }

        switch router.match(method: req.method, path: req.path) {
        case let .found(route, params):
            return await route(req, params)
        case .notFound:
            return isClip ? .text("Not found", status: .notFound) : .error(.notFound, code: "not_found", message: "No such API route.")
        case let .methodNotAllowed(allow):
            return Self.methodNotAllowed(allow)
        }
    }

    // MARK: Helpers

    static func badRequest(_ message: String) -> HTTPResponse {
        .error(.badRequest, code: "bad_request", message: message)
    }

    static func conflict(_ code: String, _ message: String) -> HTTPResponse {
        .error(.conflict, code: code, message: message)
    }

    static func notFound(_ message: String) -> HTTPResponse {
        .error(.notFound, code: "not_found", message: message)
    }

    static func rateLimited() -> HTTPResponse {
        .error(.tooManyRequests, code: "too_many_requests", message: "Too many wrong access codes. Wait a minute and try again.")
    }

    static func methodNotAllowed(_ allow: [String]) -> HTTPResponse {
        var r = HTTPResponse.error(.methodNotAllowed, code: "method_not_allowed", message: "Method not allowed.")
        r.setHeader("Allow", allow.joined(separator: ", "))
        return r
    }

    /// Decodes the JSON body, or nil on a missing field / type mismatch.
    func body<T: Decodable>(_ type: T.Type, _ req: HTTPRequest) -> T? {
        try? req.decodeJSON(T.self)
    }

    static func event<T: Encodable>(_ name: String, _ value: T) -> SSEEvent? {
        guard let data = try? WebJSON.encoder.encode(value) else { return nil }
        return SSEEvent(name: name, data: String(decoding: data, as: UTF8.self))
    }

    func statusEvent() -> SSEEvent? { Self.event("status", LiveStatusDTO(scanner)) }
    func discoveryEvent() -> SSEEvent? { Self.event("discovery", DiscoveryStateDTO(activity)) }

    // MARK: Session

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private func sessionInfo(_ req: HTTPRequest) -> HTTPResponse {
        let authenticated: Bool
        if policy.scope == .localhost {
            authenticated = true
        } else {
            // Cookie or Bearer only, through the rate limiter, so this can't be used to test
            // guesses. While the IP is blocked it just reports false.
            authenticated = policy.checkCodes(req, includeQuery: false, limiter: limiter) == .allowed
        }
        return .json(SessionDTO(authenticated: authenticated, authRequired: policy.authRequired,
                                scope: policy.scope.rawValue, appVersion: Self.appVersion))
    }

    private func login(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(SessionBody.self, req) else { return Self.badRequest("Send {\"code\": \"…\"}.") }
        guard policy.scope == .lan else { return .noContent }
        let ip = req.remoteAddress ?? "?"
        if limiter.isBlocked(ip) { return Self.rateLimited() }
        guard policy.isValid(code: body.code) else {
            limiter.recordFailure(ip, attempt: AccessPolicy.normalize(body.code))
            return .error(.unauthorized, code: "unauthorized", message: "That access code isn't right.")
        }
        var r = HTTPResponse.noContent
        r.setHeader("Set-Cookie", policy.setCookieHeader())
        return r
    }

    private static func logout() -> HTTPResponse {
        var r = HTTPResponse.noContent
        r.setHeader("Set-Cookie", AccessPolicy.clearCookieHeader())
        return r
    }

    /// `GET /?code=…`: sets the cookie when the code is right, and always redirects to `/` so
    /// the code leaves the address bar and history.
    private func codeLink(_ req: HTTPRequest) -> HTTPResponse {
        guard policy.scope == .lan, let code = req.query["code"] else { return .redirect(to: "/") }
        let ip = req.remoteAddress ?? "?"
        guard !limiter.isBlocked(ip) else { return .redirect(to: "/") }
        guard policy.isValid(code: code) else {
            limiter.recordFailure(ip, attempt: AccessPolicy.normalize(code))
            return .redirect(to: "/")
        }
        return .redirect(to: "/", headers: [("Set-Cookie", policy.setCookieHeader())])
    }

    // MARK: Events

    private func events() -> HTTPResponse {
        HTTPResponse(status: .ok,
                     headers: [("Content-Type", "text/event-stream; charset=utf-8"), ("Cache-Control", "no-cache"),
                               ("X-Accel-Buffering", "no")],
                     body: .eventStream(initial: [statusEvent(), discoveryEvent(), audioEvent()].compactMap { $0 }))
    }

    // MARK: Clip files

    private func clipFile(_ req: HTTPRequest, file: String) -> HTTPResponse {
        let notFound = HTTPResponse.text("Clip not found", status: .notFound)
        guard file.hasSuffix(".wav") else { return notFound }
        let id = String(file.dropLast(4))
        guard ClipID.isValid(id), let url = clips.url(for: id), let root = activity.clipsRoot else { return notFound }
        // Defence in depth: the catalog only holds files under the clips folder, but check again.
        let resolved = url.resolvingSymlinksInPath()
        let rootPath = root.resolvingSymlinksInPath().path
        guard resolved.path.hasPrefix(rootPath + "/"),
              let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue
        else { return notFound }
        let etag = "\"\(id)-\(size)\""
        let headers = [("Content-Type", "audio/wav"), ("Cache-Control", "private, max-age=86400"), ("ETag", etag)]
        if let inm = req.header("if-none-match"), inm.split(separator: ",").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == etag
        }) {
            return HTTPResponse(status: .notModified, headers: headers.filter { $0.0 != "Content-Type" })
        }
        return HTTPResponse(status: .ok, headers: headers, body: .file(resolved, contentType: "audio/wav"))
    }
}
