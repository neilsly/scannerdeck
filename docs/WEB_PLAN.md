# ScannerDeck Web Access: implementation plan

This plan is based on reading the current code. Line references are `file:line`. Nothing was modified.

**Facts from the code that shape the design:**
- **Clip format.** Clips are 8 kHz mono 16-bit PCM WAV, about 1–2 s and around 30–200 KB each. I checked this with `afinfo` on `~/Library/Application Support/ScannerDeck/clips/…`. That folder holds 965 clips (55 MB). Each file has a `LIST/INFO` chunk with a custom `unid` sub-chunk **before** `fmt `, so any WAV header reader has to walk the chunks.
- **History size.** `activity.jsonl` has about 4,940 call records.
- **No sandbox.** There is no App Sandbox and no entitlements file. `scripts/build-app.sh:61` runs `codesign` without `--entitlements`, so no `com.apple.security.network.server` entitlement is needed.
- **No resources yet.** The package uses no SwiftPM resources and no `Bundle.module`.

---

## 1. File-by-file plan

### 1.1 ScannerKit: generic, unit-testable pieces (new folder `Sources/ScannerKit/Web/`)

None of these files import AppKit or SwiftUI. Only `HTTPServer.swift` imports `Network`.

| File | Key types / functions |
|---|---|
| `HTTPRequest.swift` | `public struct HTTPRequest: Sendable { method: String /*uppercased*/, path: String /*percent-decoded, no query*/, rawTarget: String, query: [String:String] /*first value wins; '+'→space; percent-decoded*/, headers: [String:String] /*lowercased keys*/, body: Data, remoteAddress: String? }`; `func header(_ name:) -> String?`; `var cookies: [String:String]` (parses `Cookie:`); `func queryValue(_:) -> String?`; `func decodeJSON<T: Decodable>(_:) throws -> T`. |
| `HTTPRequestParser.swift` | `public struct HTTPRequestParser { mutating func feed(_ data: Data) -> ParseResult }`, with `enum ParseResult { case needMore, request(HTTPRequest), failure(HTTPStatus) }`. Limits: `maxHeaderBytes = 16_384` (→431), `maxBodyBytes = 65_536` (→413). Only `Content-Length` bodies are accepted. `Transfer-Encoding: chunked` → 501. A malformed request line → 400. A path containing `..` segments, `%00`, or a backslash → 400. HTTP/1.0 and 1.1 only (→505). |
| `HTTPResponse.swift` | `public struct HTTPStatus` (code + reason, static constants 200/204/206/302/400/401/403/404/405/409/413/416/429/431/500/501/503/505). `public struct HTTPResponse: Sendable { status, headers: [(String,String)], body: Body }`, `enum Body: Sendable { case empty, data(Data), file(URL, contentType: String), eventStream }`. Helpers: `.json(_ value: Encodable, status:)`, `.error(status, code:, message:)` (the error format in §2.2), `.text`, `.redirect(to:)`, `.noContent`. `func headerBlock(contentLength: Int?) -> Data`. It always adds `Connection: close` (but not for event streams), `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer` and `Cache-Control: no-store` unless set. |
| `ByteRange.swift` | `public enum ByteRange { static func resolve(header: String?, length: Int) -> Resolution }`, with `enum Resolution: Equatable { case full, partial(ClosedRange<Int>), unsatisfiable }`. Supports `bytes=a-b`, `bytes=a-`, `bytes=-n`. An end past EOF is clamped. Start ≥ length → unsatisfiable. A multi-range or unparseable header → `.full` (RFC 9110 allows ignoring it). `static func contentRange(_ r: ClosedRange<Int>, length:) -> String` gives `"bytes a-b/len"`. |
| `HTTPRouter.swift` | `public struct HTTPRouter<Handler> { mutating func add(_ method: String, _ pattern: String, _ h: Handler); func match(method:path:) -> Match }`, with `enum Match { case found(Handler, params: [String:String]), notFound, methodNotAllowed(allow: [String]) }`. Patterns use `/api/favorites/lists/:list/systems/:system` segments. `HEAD` falls back to `GET` routes. The router is generic over `Handler`, so the app can store `@MainActor` closures. |
| `SSE.swift` | `public struct SSEEvent { name: String; data: String; func encoded() -> Data }`. A multi-line `data` is split into several `data:` lines. Also `static let retry`, `static let ping` (`": ping\n\n"`). |
| `HTTPServer.swift` | `public final class HTTPServer: @unchecked Sendable`. `init(port: UInt16, loopbackOnly: Bool, maxConnections: Int = 32, maxEventStreams: Int = 8, handler: @escaping @Sendable (HTTPRequest) async -> HTTPResponse)`. `func start(stateHandler: @escaping @Sendable (State) -> Void)`, with `enum State { case ready(port: UInt16), failed(String, addressInUse: Bool), stopped }`. Also `func stop()`, `func broadcast(_ event: SSEEvent)` (thread-safe; drops clients whose send fails), and `var eventStreamCount: Int`. Everything runs on a private serial `DispatchQueue(label: "ScannerDeck.web")`. Internal `Connection` class: an `NWConnection.receive` loop into the `HTTPRequestParser`, a 10 s idle timeout before a full request arrives, then `Task { await handler(req) }` and the write goes back on the queue. `.file` bodies are streamed in 64 KB chunks with `FileHandle`, applying `ByteRange` (the server owns Range handling for every `.file` response, sets `Accept-Ranges: bytes` and returns 206/416). `HEAD` sends headers only. `.eventStream` sends the SSE headers plus `retry: 3000`, then registers the connection as a stream client; extra clients beyond the cap get 503. A 15 s ping timer runs on the queue. Non-SSE responses end with `send(content:nil, isComplete:true)` and then `cancel()`. |
| `WebAccess.swift` | `public enum WebScope: String, Codable { case localhost, lan }`. `public struct AccessPolicy: Sendable { scope; code: String; port: UInt16 }`. `func authorize(_ req: HTTPRequest) -> AuthDecision`, with `enum AuthDecision { case allowed, unauthorized, forbidden(String) }`. Rules are in §2.1. Also `static func constantTimeEquals`, `static let cookieName = "scannerdeck_code"`, `func setCookieHeader() -> String`, `static func clearCookieHeader()`, `public enum AccessCode { static func generate() -> String }`. The code is 16 chars from `abcdefghjkmnpqrstuvwxyz23456789` via `SecRandomCopyBytes` (about 79 bits). `public final class FailedAttemptLimiter` (lock-protected; 10 failures per IP per 60 s → 429). |
| `WAVInfo.swift` | `public struct WAVInfo: Equatable { formatTag: UInt16, channels: Int, sampleRate: Int, bitsPerSample: Int, dataBytes: Int; var duration: TimeInterval; var isBrowserPlayablePCM: Bool }`. `static func read(_ url: URL) -> WAVInfo?` reads the first 64 KB. `static func parse(_ data: Data) -> WAVInfo?` walks RIFF chunks (padding to even sizes) until it finds both `fmt ` and `data`. |
| `ClipCatalog.swift` | `public struct ClipCatalog: Sendable { init(index: [String:[URL]], root: URL); func url(for id: String) -> URL?; func id(for url: URL) -> String }`. `public enum ClipID { static func make(relativePath: String) -> String }` is FNV-1a-64 over the path relative to the clips root, as 16 lowercase hex chars. `static func isValid(_:)` checks `^[0-9a-f]{16}$`. Only IDs in the map can be served, so no path from the client ever reaches the filesystem. |
| `MIMEType.swift` | `static func forExtension(_:)` maps `wav`→`audio/wav`, `html`→`text/html; charset=utf-8`, `js`→`text/javascript; charset=utf-8`, `css`→`text/css; charset=utf-8`, `svg`→`image/svg+xml`, `csv`→`text/csv; charset=utf-8`, and anything else to `application/octet-stream`. |
| `WebJSON.swift` | `public enum WebJSON { static let encoder` (ISO 8601 dates, `.withoutEscapingSlashes`) `; static let decoder` (ISO 8601) `}`. |

**Small ScannerKit additions outside `Web/`:**
- In `Activity/DiscoveryLog.swift`, add `public static func clipRunName(_ url: URL) -> String`. This moves the logic out of `ClipsWindow.swift:31-34` so it can be tested and reused. Update `ClipsWindow` to call it.

### 1.2 ScannerDeck app: new folder `Sources/ScannerDeck/Web/`

| File | Key types / functions |
|---|---|
| `WebServerController.swift` | `@MainActor final class WebServerController: ObservableObject`. **Persisted** in UserDefaults: `@Published var enabled` (`web.enabled`, default false), `port: Int` (`web.port`, 8642), `scope: WebScope` (`web.scope`, `.localhost`), `private(set) var accessCode` (`web.accessCode`, generated on first need). **Runtime:** `@Published private(set) var status: Status` with `enum Status { case stopped, starting, running(port: UInt16), failed(String) }`, plus `@Published private(set) var clientCount`. **Functions:** `attach(scanner:activity:favorites:)` (idempotent), `apply()` (debounced 300 ms restart; `didSet` of enabled/port/scope calls it), `regenerateCode()` (updates the policy in place and does not restart), `var shareURL: URL?`, `var alternateURLs: [URL]` (IPv4 addresses from `getifaddrs`), `static func localHostName() -> String?` (`SCDynamicStoreCopyLocalHostName(nil)` + `.local`). It owns `HTTPServer`, `WebAPI` and `WebEventHub`. While running it holds `ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "ScannerDeck web access")`. Port validation is 1024…65535. |
| `WebAPI.swift` | `@MainActor final class WebAPI`, with `init(scanner:activity:favorites:policy:)`. `var policy: AccessPolicy`. `func handle(_ req: HTTPRequest) async -> HTTPResponse` checks static assets first, then `/api/session`, then `policy.authorize`, then the CSRF rule for POST, then routes through `HTTPRouter<@MainActor (HTTPRequest, [String:String]) async -> HTTPResponse>`. Holds `private var clips: ClipCatalog`, rebuilt from `activity.$clipIndex`. |
| `WebAPI+Scanner.swift` | Handlers for status, connect/disconnect/ports, key, volume, squelch, usb-mode, hits, hits.csv, console, errors/dismiss. |
| `WebAPI+Activity.swift` | Handlers for activity overview, talkgroups, recording, discovery state/rescan/import, and the clip list. |
| `WebAPI+Favorites.swift` | Favorites read-only handlers. |
| `WebDTOs.swift` | `Encodable` structs matching §2 exactly, with initialisers from the store models: `LiveStatusDTO`, `ScannerStatusDTO`, `HitDTO`, `ConsoleLineDTO`, `ActivityOverviewDTO`, `TalkgroupRowDTO`, `DiscoveryStateDTO`, `DiscoveryRunDTO`, `ClipListDTO`, `ClipDTO`, `FavoritesDTO`, `FavSystemDetailDTO`, `ErrorDTO`. Request bodies are `Decodable`: `ConnectBody`, `KeyBody`, `LevelBody`, `CommandBody`, `ImportBody`, and so on. |
| `WebEventHub.swift` | `@MainActor final class WebEventHub`, with `init(server:, scanner:, activity:, favorites:)`. It holds Combine subscriptions and per-event coalescing, then calls `server.broadcast`. See §3.3. |
| `WebAssets.swift` | `enum WebAssets { static func response(for path: String, ifNoneMatch: String?) -> HTTPResponse? }`. Serves `/`, `/index.html`, `/app.js`, `/app.css`, `/icon.svg` from the generated literals, with an ETag (FNV hash) and `Cache-Control: no-cache`. **Dev override:** if the env var `SCANNERDECK_WEB_DIR` is set, files are read from that directory on each request. The HTML gets a CSP: `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; media-src 'self'; connect-src 'self'; frame-ancestors 'none'`. |
| `WebAssets+Generated.swift` | **Generated, and committed.** `enum WebAssetSources { static let indexHTML = #"""…"""#; static let appJS = …; static let appCSS = …; static let iconSVG = … }`. |

### 1.3 Web UI sources (new, repo root `WebUI/`, outside any target so SwiftPM doesn't warn)

- `WebUI/index.html`: the shell, with a nav of Live · Hits · Activity · Discovery · Console · Favorites, plus an access-code form overlay. It has no inline script or style (because of the CSP).
- `WebUI/app.css`: responsive layout. On narrow screens tables become stacked rows, the keypad is a 3-column grid, and tap targets are at least 44 px. Supports `prefers-color-scheme` light and dark.
- `WebUI/app.js`: vanilla JS in one file, with hash routing (`#/live`, `#/hits`, `#/activity?system=…&site=…`, `#/discovery`, `#/console`, `#/favorites`). It has an `api()` fetch wrapper that always sends `Content-Type: application/json` and a `{}` body on POST, and shows the code form on 401. It runs one `EventSource`, with a polling fallback. There is a single shared `<audio>` player with a queue for "Play all". **All DOM text is set with `textContent`, never `innerHTML` with data.** System names contain apostrophes and parentheses, and favorites names come from the card.
- `WebUI/icon.svg`.

**Asset shipping recommendation: embed as Swift string literals, generated from `WebUI/` by a dev script.** Reasons:
- **SwiftPM resources are risky here.** `build-app.sh` builds the `.app` by hand (`scripts/build-app.sh:17-20`). It copies only the binary and icon, not the `ScannerDeck_ScannerDeck.bundle` that SwiftPM produces. The SwiftPM-generated `Bundle.module` accessor (command-line builds) looks next to `Bundle.main.bundleURL`, which is the `.app` root and not `Contents/Resources`. It then falls back to an absolute build-machine path and calls `fatalError` if both are missing. Putting a bundle in the `.app` root breaks codesign ("unsealed contents present in the bundle root") and notarization in `scripts/release.sh`. Fixing that means hand-written `Bundle(url:)` lookup code plus `build-app.sh` changes, and it would also need to work for `swift run`, universal builds and release signing.
- **Literals work everywhere unchanged:** `swift run`, `swift build`, universal builds, signing and notarization. The release script needs no change.
- **Editing stays pleasant.** Implementers edit real `.html`, `.js` and `.css` files in `WebUI/`. `scripts/embed-web.sh` regenerates `WebAssets+Generated.swift`. It must fail if any source contains `"""#` or `\#(`, which would break a `#"""` raw literal. `SCANNERDECK_WEB_DIR=$PWD/WebUI swift run ScannerDeck` serves live files during development.

### 1.4 Modified files

| File | Change |
|---|---|
| `Sources/ScannerDeck/ScannerDeckApp.swift` | Add `@StateObject private var web = WebServerController()`. In `.onAppear` (line 31), add `web.attach(scanner: scanner, activity: activity, favorites: favorites)` next to the existing `scanner.activity = activity`. Add `.environmentObject(web)` to `Settings` (lines 64-68). Change `AppDelegate.applicationShouldTerminateAfterLastWindowClosed` (line 11) to return `!UserDefaults.standard.bool(forKey: "web.enabled")`. Otherwise closing the window quits the app and the web server with it. SwiftUI reopens the window when the user clicks the Dock icon. |
| `Sources/ScannerDeck/Views/SettingsView.swift` | Add a third tab, `WebAccessSettings()`, labelled "Web Access" with `systemImage: "network"`. Raise the frame height from 340 (line 11) to about 460, or size it per tab. The tab contains: the enable toggle; a port field using an integer formatter, applied on submit; a scope picker (radio group) with "This Mac only" and "Devices on my network"; for LAN, the access code shown in monospace with a "New Code" button (confirm that it signs out every browser); the URL with Copy and Open in Browser buttons; an optional QR code via `CIFilter.qrCodeGenerator()` for phones; alternate IP URLs in small print; and a status line: green "Running at …", red `failed` message (e.g. "Port 8642 is already in use by another app. Choose a different port."), and "N browsers connected". The caption warns that traffic is unencrypted HTTP and that anyone with the code can control the scanner. |
| `Sources/ScannerDeck/Stores/ScannerController.swift` | (a) Add `let seq: Int` to `ConsoleLine` (line 21) and a `private var consoleSeq = 0` counter in `log()` (line 362), so web clients can fetch incrementally. (b) Split CSV building out of `exportHitsCSV` (lines 369-382) into `static func hitsCSV(_ hits: [HitRecord]) -> String`, and reuse it. (c) Add `func setSelectedPort(_:)`, or just set `selectedPort` from the web handler. |
| `Sources/ScannerDeck/Stores/ActivityStore.swift` | (a) Expose `clipsRoot` read-only (line 31 is `private let`) for the catalog root and a defence-in-depth prefix check. (b) Add `func talkgroupRows(system:site:favoritesTGIDs:) -> [TalkgroupRow]`, extracted from `ActivityView.rows` / `Row` (`ActivityView.swift:203-237`), covering name, encryption and category resolution. The app view and the web then share one implementation, minus the view-only filters. |
| `Sources/ScannerDeck/Stores/FavoritesStore.swift` | Add `func trunkTGIDs(forSystem name: String) -> Set<String>?`, moved from the private `ActivityView.favoritesTGIDs` (`ActivityView.swift:378-387`). `ActivityView` then calls it. |
| `Sources/ScannerDeck/Views/ActivityView.swift`, `ClipsWindow.swift` | Use the extracted helpers. Behaviour is unchanged. |
| `scripts/build-app.sh` | Run `scripts/embed-web.sh` before `swift build` (line 14), so release builds always carry fresh assets. Add `NSLocalNetworkUsageDescription` to the Info.plist heredoc (lines 28-45): "ScannerDeck serves its web interface to devices on your network when you turn on Web Access." |
| `scripts/embed-web.sh` | New, described in §1.3. |
| `README.md` | Add a "Web Access" row to the features table and a usage section covering how to enable it, the phone URL and code, the firewall prompt, and the fact that it is HTTP only. Add `Web/` to the Layout section. |
| `Package.swift` | **No change.** `Network`, `SystemConfiguration` and `CoreImage` are system frameworks that are auto-linked on import. The test target already exists. |

---

## 2. JSON API contract (v1)

### 2.1 Conventions and auth

- **Base.** Same origin, no CORS. The server never sends `Access-Control-Allow-*`. `OPTIONS` → 405.
- **Formats.**
  - All JSON is UTF-8 with `Content-Type: application/json; charset=utf-8` and camelCase keys.
  - **Dates** are ISO 8601 UTC strings without fractional seconds, e.g. `"2026-12-05T14:03:22Z"`.
  - **Durations** are seconds as JSON numbers.
  - **TGIDs** are always strings.
- **Nullable fields.** Fields written below as `T | null` **are omitted when null**, which is Swift's synthesized `Encodable` behaviour. The frontend must test with `x == null`, which covers both `undefined` and `null`.
- **POST requirements.** Every POST must send `Content-Type: application/json` and a JSON body (`{}` when there are no parameters).
  - A missing or other content type → 415 `unsupported_media_type`.
  - Bad JSON or a type mismatch → 400 `bad_request`.
  - If an `Origin` header is present, it must equal `"http://" + Host`; otherwise → 403 `forbidden`. This is the CSRF defence, and it matters most in localhost scope, where there is no code.
- **Host check, localhost scope.** `Host` must be `127.0.0.1:<port>`, `localhost:<port>` or `[::1]:<port>`; otherwise → 403 `forbidden`. This defends against DNS rebinding.
- **Who must authenticate.**
  - Localhost scope: no authentication is required.
  - LAN scope: every `/api/*` route (except `GET/POST /api/session`), `/api/events` and `/clips/*` requires one of:
    - the cookie `scannerdeck_code=<code>`, or
    - the header `Authorization: Bearer <code>` (for curl).

    Static assets (`/`, `/index.html`, `/app.js`, `/app.css`, `/icon.svg`) are always public because they contain no data.
- **Cookie.** `Set-Cookie: scannerdeck_code=<code>; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax`. Regenerating the code invalidates every existing cookie.
- **`GET /?code=<code>` (also `/index.html?code=…`).** If the code is valid → `302 Location: /` with `Set-Cookie`. If it is invalid → `302 Location: /` without a cookie, and the page then shows the code form. Either way the code is removed from the address bar and history. Failures count toward the rate limit.
- **401 response** for any protected route:
  ```json
  {"error":{"code":"unauthorized","message":"Access code required. Open the link shown in ScannerDeck ▸ Settings ▸ Web Access, or enter the code."}}
  ```
- **Rate limit.** More than 10 failed code checks from one IP within 60 s → 429 `too_many_requests` until the window passes.

### 2.2 Error format

Any 4xx/5xx JSON response looks like this:
```json
{"error": {"code": "<code>", "message": "<human readable, safe to show>"}}
```

| HTTP | code | when |
|---|---|---|
| 400 | `bad_request` | malformed JSON, missing or invalid field, bad query param |
| 401 | `unauthorized` | see above |
| 403 | `forbidden` | bad Origin or Host |
| 404 | `not_found` | unknown route, system/site, favorites id, or clip id |
| 405 | `method_not_allowed` | the response also has an `Allow:` header |
| 409 | `not_connected` | the scanner command needs a serial connection |
| 409 | `busy` | a USB mode switch or import is in progress |
| 409 | `no_port` | no serial port available |
| 409 | `not_allowed` | the action isn't possible in the current state |
| 409 | `favorites_unsaved` | switching to serial while favorites have unsaved edits |
| 413 | `payload_too_large` | body over 64 KB |
| 415 | `unsupported_media_type` | POST without `Content-Type: application/json` |
| 429 | `too_many_requests` | rate limited |
| 503 | `unavailable` | too many event streams (more than 8) |
| 500 | `internal` | unexpected |

**Exception:** `/clips/<id>.wav` returns errors as `text/plain` (404), and 416 has no body. Audio elements don't read JSON.

### 2.3 Session

**`GET /api/session`** (no auth) → 200
```ts
{ authenticated: boolean, authRequired: boolean, scope: "localhost" | "lan", appVersion: string }  // appVersion "dev" under swift run
```

**`POST /api/session`** body `{ code: string }`. The code is compared case-insensitively after trimming whitespace. Responses:
- 204 with `Set-Cookie` on success,
- 401 `unauthorized` for a wrong code,
- 429 when rate limited.

In localhost scope it always returns 204.

**`POST /api/session/logout`** body `{}` → 204 with `Set-Cookie: scannerdeck_code=; Path=/; Max-Age=0`.

### 2.4 Live status and scanner control

**`GET /api/status`** → 200 `LiveStatus`
```ts
LiveStatus = {
  serverTime: date,                       // client clock offset = serverTime - Date.now()
  connection: {
    state: "disconnected" | "connecting" | "connected",
    port: string | null,                  // selectedPort
    ports: string[],                      // availablePorts
    model: string,                        // "" until MDL answers
    firmware: string,                     // "" until VER answers
    lastUpdate: date | null,              // last status packet; UI shows "Live" if age < 3 s else "Stale Ns" (LiveView.swift:56-62)
    usbSwitch: "none" | "toMassStorage" | "toSerial",
    massStorageUntil: date | null,
    canSwitchToMassStorage: boolean,
    canSwitchToSerial: boolean
  },
  ranges: { volume: {min: number, max: number}, squelch: {min: number, max: number} },  // ScannerController.volumeRange/squelchRange
  scanner: ScannerStatus | null,          // null until the first GSI/PSI arrives (info == nil)
  lastError: string | null                // ScannerController.lastError
}
ScannerStatus = {
  mode: string, screen: string,
  favoritesList: string | null, system: string | null, systemType: string | null,
  department: string | null, site: string | null, channel: string | null,
  frequency: string | null, tgid: string | null, unitID: string | null, rssi: string | null,
  signal: number,                          // 0..5
  volume: number | null, squelch: number | null,
  hold: boolean, onChannel: boolean, usbModePrompt: boolean,
  flags: { att: boolean, rec: boolean, mute: boolean, p25: string | null },  // p25 omitted when "None"; mirrors LiveView.swift:147-155
  displayText: string[]
}
```

| Route | Body | Success | Errors |
|---|---|---|---|
| `POST /api/scanner/ports/refresh` | `{}` | 200 `LiveStatus` | none |
| `POST /api/scanner/connect` | `{ port?: string }` | 200 `LiveStatus` (state is usually `"connecting"`) | 400 `bad_request` if `port` isn't in `ports` after a refresh; 409 `no_port`; 409 `busy` if `usbSwitch != "none"` |
| `POST /api/scanner/disconnect` | `{}` | 200 `LiveStatus` | none |
| `POST /api/scanner/key` | `{ key: KeyName, long?: boolean }` (`long` defaults to false) | 204 | 400 unknown key; 409 `not_connected` |
| `POST /api/scanner/volume` | `{ value: number }` (integer, clamped to the range) | 204 | 409 `not_connected` |
| `POST /api/scanner/squelch` | `{ value: number }` (integer, clamped to the range) | 204 | 409 `not_connected` |
| `POST /api/scanner/usb-mode` | `{ mode: "massStorage" \| "serial" }` | 202 `LiveStatus` | 409 `not_allowed` if the matching `canSwitch*` is false; 409 `favorites_unsaved` (serial only; see note) |
| `POST /api/errors/dismiss` | `{}` | 204 | none |

- **`connect`:** if `port` is given, it is first set as `selectedPort`.
- **`KeyName`** is one of `"system" "department" "channel" "menu" "function" "avoid" "replay" "enter" "decimal" "knobLeft" "knobRight" "knobPush" "0" "1" "2" "3" "4" "5" "6" "7" "8" "9"`. These map to `ScannerKey` (`ScannerProtocol.swift:70-77`).
- **`usb-mode` is a small addition to the agreed scope, and here is why.** Pending Discovery runs only appear once the card is mounted, so remote import needs "Reboot into SD Card Mode".
  - `serial` returns 409 `favorites_unsaved` when `favorites.isDirty`. It never calls `switchToSerial(favorites:)`, because that shows a modal `NSAlert` on the Mac (`FavoritesStore.swift:79-96`) and would hang the request.
  - Otherwise it calls `favorites.unloadCard(); scanner.switchToSerial()`.
- **`errors/dismiss`** clears `scanner.lastError`.

### 2.5 Hit log

**`GET /api/hits?limit=<1..5000, default 500>&q=<filter>`** → 200
```ts
{ total: number /* all hits */, matched: number /* after q */, hits: Hit[] /* newest first, at most limit */ }
Hit = { id: string /* UUID */, start: date, end: date, durationSeconds: number,
        system: string, department: string, channel: string, frequency: string,
        tgid: string, unitID: string, site: string }   // strings may be ""
```
The `q` filter matches case-insensitively against system, department, channel, tgid, frequency and unitID (`HitLogView.swift:8-14`).

**`GET /api/hits.csv?q=`** → 200 `text/csv; charset=utf-8` with `Content-Disposition: attachment; filename="scanner-hits.csv"`. The columns match `ScannerController.exportHitsCSV`: `start,duration_s,system,department,channel,frequency,tgid,unit_id,site`, oldest first.

**`POST /api/hits/clear`** body `{}` → 204.

### 2.6 Console

**`GET /api/console?after=<seq>&limit=<1..2000, default 500>`** → 200
```ts
{ lines: ConsoleLine[] /* ascending seq */, lastSeq: number /* highest seq that exists, 0 if none */, showStatusPackets: boolean }
ConsoleLine = { seq: number, time: date, direction: "sent" | "received" | "info", text: string }
```
Without `after`, it returns the last `limit` lines. With `after`, it returns lines whose `seq > after`. If `after` is older than the retained buffer (2000 lines, `ScannerController.swift:364`), it returns what is available.

| Route | Body | Success | Errors |
|---|---|---|---|
| `POST /api/console/send` | `{ command: string }` | 204 | 400 if empty after trim, longer than 256 chars, or containing CR, LF or other control characters (prevents injecting several commands); 409 `not_connected` |
| `POST /api/console/clear` | `{}` | 204 | none |
| `POST /api/console/options` | `{ showStatusPackets: boolean }` | 204 | none |

### 2.7 Site Activity

**`GET /api/activity`** → 200 `ActivityOverview`
```ts
ActivityOverview = {
  recording: boolean,
  busy: string | null,                       // ActivityStore.busy
  systems: ActivitySystem[]                  // sorted by name
}
ActivitySystem = {
  name: string,
  rr: { systemId: number, name: string } | null,   // only when the catalog is loaded
  rrProblem: string | null,                  // matchProblems[name]
  sites: { name: string /* "" = unknown site */, calls: number, loggedSince: date | null }[]
}
```
No RadioReference credentials or account data ever appear in any response, and `RadioReferenceStore` is never passed to the web layer.

**`GET /api/activity/talkgroups?system=<name>&site=<name>`** (both required; `site` may be empty) → 200
```ts
{ system: string, site: string, favoritesLoaded: boolean, talkgroups: TalkgroupRow[] }  // calls desc, airtime desc, tgid asc
TalkgroupRow = {
  tgid: string,
  name: string,                              // RR alpha/name, else heard name, else "TGID <n>" (ActivityView.swift:211-214)
  nameSource: "radioreference" | "scanner" | "none",
  category: string,                          // RR category name or ""
  encryption: "none" | "partial" | "full",
  encryptionSource: "radioreference" | "scanner" | "unknown",
  pattern: "regular" | "visiting" | "learning",
  patternExplanation: string,
  calls: number, airtimeSeconds: number,
  firstHeard: date, lastHeard: date,
  distinctDays: number, unitCount: number,
  hourCounts: number[],                      // always 24 entries, local hours of the Mac
  busiestHours: string | null,               // e.g. "7–9 AM"
  clipCount: number,
  inFavorites: boolean | null                // null when no favorites are loaded
}
```
Returns 404 `not_found` if the system/site pair has no calls. Filtering (hide visiting, encryption, not in favorites) and sorting happen on the client.

**`POST /api/activity/recording`** body `{ enabled: boolean }` → 204.

Not in v1: clearing history, RadioReference matching or retry, and adding to favorites.

### 2.8 Discovery runs (SD card)

**`GET /api/discovery`** → 200 `DiscoveryState`
```ts
DiscoveryState = {
  cardMounted: boolean,                      // !DiscoveryLog.mountedCardRoots().isEmpty
  busy: string | null,
  conventionalRunCount: number,
  lastError: string | null,                  // ActivityStore.errorMessage
  runs: DiscoveryRunDTO[]                    // pendingRuns, i.e. not yet imported
}
DiscoveryRunDTO = {
  key: string,                               // DiscoveryRun.key; opaque, contains "|" and spaces; send back verbatim
  runName: string, system: string, site: string, systemType: string,
  start: date | null, end: date | null,
  calls: number, talkgroups: number,
  clearTalkgroups: number,                   // talkgroups - encryptedOnly
  encryptedTalkgroups: number,               // encryptedOnly.count
  partlyEncryptedTalkgroups: number,
  clips: number,
  callsPerHour: { hour: date, count: number }[]
}
```

**`POST /api/discovery/rescan`** body `{}` → 200 `DiscoveryState`. It calls `activity.scanCard()`.

**`POST /api/discovery/import`** body `{ keys: string[] }` (non-empty; use every key for "Import All"). It imports one at a time, like `DiscoveryImportSheet.importRuns`, and responds 200:
```ts
{ imported: string[], notFound: string[], errors: string[], lastImported: { system: string, site: string } | null, state: DiscoveryState }
```
Returns 409 `busy` if `activity.busy != null` when the request arrives. The request stays open until the clip copy finishes, which takes seconds. `busy` progress is also pushed through SSE `discovery` events.

**Clips are playable only after import.** Import copies them into `~/Library/Application Support/ScannerDeck/clips` (`ActivityStore.swift:113-117`). Clips still on the card are not served in v1.

### 2.9 Clips

**`GET /api/clips?system=<name>&site=<name>&tgid=<tgid>`** (all required) → 200
```ts
{ system: string, site: string, tgid: string, name: string /* same as TalkgroupRow.name */, clips: Clip[] /* oldest first */ }
Clip = {
  id: string,                 // 16 lowercase hex chars
  url: string,                // "/clips/<id>.wav", relative and ready for <audio src>
  time: date | null,          // DiscoveryLog.clipTime
  durationSeconds: number | null,   // WAVInfo; null if the header is unreadable
  run: string,                // e.g. "A_RUN0002", or ""
  sizeBytes: number,
  mime: "audio/wav"
}
```
An unknown talkgroup returns 200 with `clips: []`.

**`GET /clips/<id>.wav`** and **`HEAD /clips/<id>.wav`** follow the same auth rules as `/api`. The cookie is sent automatically by `<audio>` because the request is same-origin.
- Without `Range` → 200, `Content-Type: audio/wav`, `Content-Length`, `Accept-Ranges: bytes`, `Cache-Control: private, max-age=86400`, `ETag: "<id>-<size>"`.
- With `Range: bytes=…` → 206 with `Content-Range: bytes a-b/len`.
- An unsatisfiable range → 416 with `Content-Range: bytes */len` and no body.
- An unknown or invalid id, or a file that no longer exists → 404 `text/plain`.
- Path rules: the id must match `^[0-9a-f]{16}$`, and the server only serves URLs from `ClipCatalog`. The resolved path must also start with `clipsRoot.path + "/"` after `resolvingSymlinksInPath()`.

### 2.10 Favorites (read-only)

**`GET /api/favorites`** → 200
```ts
{ loaded: boolean, directory: string | null, isDirty: boolean, lists: FavList[] }
FavList = { id: string /* UUID */, name: string, filename: string, systems: FavSystemSummary[] }
FavSystemSummary = { id: string, name: string, kind: "trunk" | "conventional", systemType: string, avoided: boolean,
                     siteCount: number, departmentCount: number, channelCount: number }
```

**`GET /api/favorites/lists/:list/systems/:system`** → 200
```ts
FavSystemDetail = FavSystemSummary & {
  sites: { id: string, name: string, avoided: boolean, latitude: string, longitude: string, rangeMiles: string,
           frequencies: { frequencyMHz: number, lcn: string }[] }[],          // [] for conventional
  departments: { id: string, name: string, avoided: boolean, channels: FavChannel[] }[]
}
FavChannel = { id: string, name: string, avoided: boolean, kind: "talkgroup" | "channel",
               tgid: string | null, audioType: string | null,                 // talkgroups (HPERecord.tgid / tgidAudioType)
               frequencyMHz: number | null, modulation: string | null, tone: string | null,  // channels (audioOption)
               serviceType: number, serviceTypeName: string }                 // ServiceType.name(for:)
```
**IDs are session UUIDs** (`FavoritesStore.swift:7`, `FavoritesDocument.swift:4`) and change whenever favorites reload. A stale id → 404 `not_found`, and the client should refetch `GET /api/favorites`.

### 2.11 Server-Sent Events

**`GET /api/events`** → 200 with `Content-Type: text/event-stream`, `Cache-Control: no-cache` and `Connection: keep-alive`. The first bytes are `retry: 3000\n\n`, followed immediately by a `status` event and a `discovery` event. Every 15 s the server sends a comment `: ping\n\n`. A 401 or 503 is returned as JSON before the stream starts. A browser `EventSource` then moves to readyState CLOSED, and the client should call `GET /api/session`.

Each `data:` is one JSON line.

| event | data | when |
|---|---|---|
| `status` | `LiveStatus` | Any change to `info`, `state`, `model`, `firmware`, `availablePorts`, `selectedPort`, `usbSwitch` or `lastError`. Coalesced to at most 4/s, with the latest value winning. |
| `hit` | `{ op: "insert" \| "update", hit: Hit }` | A new transmission (`insert`, sent immediately) or a longer ongoing one (`update`, at most 1/s per hit, and always a final update when it ends). |
| `hits_cleared` | `{}` | The hit list was emptied. |
| `console` | `{ lines: ConsoleLine[] }` | New console lines, batched every 250 ms. |
| `console_cleared` | `{}` | `clearConsole()` was called. |
| `activity` | `ActivityOverview` | `summaries`, `catalogs`, `rrSystemIDs`, `recording`, `busy` or `matchProblems` changed. Throttled to 1 per 2 s. The client refetches talkgroups for the selected system/site. |
| `discovery` | `DiscoveryState` | `pendingRuns`, `busy`, `conventionalRunCount` or `clipIndex` changed. |
| `favorites` | `{ loaded: boolean, isDirty: boolean, directory: string \| null }` | `directory`, `lists` or `isDirty` changed (throttled 1/s). The client refetches if it is showing Favorites. |

**Do not name an event `error`.** That collides with `EventSource`'s built-in `error` event, which is why errors travel inside `status.lastError` and `discovery.lastError`.

**Client reconnect and fallback.**
- On every `open`, the client refetches `/api/status`, `/api/hits?limit=…`, `/api/console?after=<lastSeq>` and whatever the current tab needs.
- If `EventSource` is unavailable, or the stream errors three times within 30 s, the client switches to polling:
  - `/api/status` every 1 s,
  - `/api/hits?limit=50` every 3 s,
  - `/api/console?after=` every 2 s while Console is visible,
  - `/api/discovery` every 5 s while Discovery is visible.

  It retries SSE every 60 s.

### 2.12 Static

`GET /`, `/index.html`, `/app.js`, `/app.css`, `/icon.svg` are public, carry an ETag and return 304 on `If-None-Match`. Any other non-`/api`, non-`/clips` path → 404 text.

---

## 3. Store access, threading and lifecycle

### 3.1 Getting references to the stores

The stores are `@StateObject`s in `ScannerDeckApp` (`ScannerDeckApp.swift:17-21`), so `App.init` can't use them. Follow the existing wiring pattern instead (`.onAppear { scanner.activity = activity }`, line 31):
- `web` is another `@StateObject`.
- `web.attach(scanner:activity:favorites:)` is called in that same `onAppear`. It is idempotent, because `onAppear` fires again for each new window from ⌘N. It keeps `unowned`/strong refs; the stores live for the whole process.
- `attach` reads the persisted settings and starts the server if `enabled`.
- `RadioReferenceStore` and `AreaSetupStore` are **not** passed in, so credentials can't leak by construction.

### 3.2 Threading

- **`HTTPServer`.** `NWListener`, every `NWConnection` callback, the parser, file streaming and the SSE client list all live on one private serial queue. `broadcast()` hops onto that queue and is safe to call from the main actor.
- **Request handling.** The handler closure is `{ [api] req in await api.handle(req) }`. `WebAPI` is `@MainActor`, so each request hops to the main actor, takes a snapshot or calls a store method, builds an `HTTPResponse` (a `Sendable` value: `Data`, a file URL, or an enum) and returns. The server writes the response back on its own queue.
- **File I/O stays off the main actor.**
  - For clips, the main actor only maps id → URL; the bytes are read on the server queue.
  - For clip listings, URLs are gathered on main, then `WAVInfo.read` runs in a `nonisolated` helper via `Task.detached`. Results are cached by path + size in a small dictionary owned by `WebAPI`.
- **Stores stay single-threaded.** They are touched only on `@MainActor`. Status traffic is at most 10 packets/s (minimum push interval is 100 ms, `SettingsView.swift:68`), coalesced to 4 SSE events/s, so encoding cost on main is negligible.
- **Combine pitfall in `WebEventHub`.** `@Published` publishers (`scanner.$hits` etc.) emit during **willSet**. Use the emitted value, never re-read the property inside the sink. Use `.receive(on: DispatchQueue.main)` plus `throttle(for:scheduler:latest: true)` to coalesce.
- **Hit diffing.** Keep `lastHeadID` and `lastHeadEnd`.
  - A new `hits.first?.id` → `insert` all new heads up to the previous head (usually one), and send a final `update` for the previous head if its `end` changed (`closeOpenHit` sets `end` before the insert, `ScannerController.swift:347-352`).
  - The same head with a changed end → `update`.
  - An empty array → `hits_cleared`.
- **Console diffing.** Emit lines with `seq > lastSentSeq`. A shorter array with a lower max seq → `console_cleared`.
- **Long imports.** For `POST /api/discovery/import`, `ActivityStore.importRun` is `async` and suspends during the detached clip copy. The main actor stays free, and the HTTP connection simply waits.

### 3.3 Lifecycle

- **Start.** `attach` → `apply()`.
  - If `enabled`, build `AccessPolicy`, `WebAPI`, `HTTPServer(port:, loopbackOnly: scope == .localhost)` and `WebEventHub`, then call `server.start`.
  - For `.localhost`, set `NWParameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port:)`. For LAN, use plain `NWListener(using: params, on: port)`. In both cases set `params.allowLocalEndpointReuse = true`, so a quick restart doesn't hit TIME_WAIT.
- **State mapping.**
  - `.ready` → `status = .running(port)`.
  - `.failed(NWError.posix(.EADDRINUSE))` → `status = .failed("Port 8642 is already in use by another app. Choose a different port.")`, then cancel the listener. The `NWListener` initializer can also throw synchronously; handle it the same way.
  - `.waiting` is treated as a failure, with its message shown.
- **Settings changes.** `enabled`, `port` and `scope` have `didSet` → `apply()`, debounced 300 ms. Applying means stop (cancel the listener and all connections, including SSE) and start again with the new parameters. `regenerateCode()` replaces `api.policy` in place, so existing cookies stop working on their next request; no restart is needed.
- **Disable.** Stop everything, release the activity assertion, and set `status = .stopped`.
- **Window close.** Covered by the `applicationShouldTerminateAfterLastWindowClosed` change in §1.4.
- **First LAN enable.** Generate the code if it's empty and persist it in UserDefaults.

**Recommendation: store the access code in UserDefaults, not the Keychain.** It's a low-value LAN token that can be regenerated, and it's read at launch whenever web access is on. `RadioReferenceStore.init` (`RadioReferenceStore.swift:43-58`) shows that Keychain items from ad-hoc-signed builds prompt for a password after every rebuild. That would put a Keychain prompt in front of the main window at every launch. The token sits in the user's own preferences plist, which already holds other app state.

---

## 4. Testing plan

### 4.1 Unit tests (XCTest, `Tests/ScannerKitTests/`, same style as `DiscoveryLogTests.swift`)

- **`HTTPRequestParserTests`**
  - A GET split across several `feed` calls, including a split inside `\r\n\r\n`.
  - A POST with `Content-Length` arriving in two chunks.
  - Query decoding: `%20`, `+`, repeated keys (first wins), empty value `site=`, and system names with `'`, `(`, `)`.
  - Lowercased header keys and multiple cookies.
  - Error cases: header > 16 KB → 431; body > 64 KB → 413; `Transfer-Encoding: chunked` → 501; a bad request line → 400; `/clips/../x` and `/%2e%2e/` → 400; `%00` → 400; HTTP/2 preface → 505/400.
- **`ByteRangeTests`**
  - `bytes=0-1`, `bytes=0-`, `bytes=-500`, `bytes=-99999` (clamped), and an end past EOF (clamped).
  - Start equal to length → unsatisfiable.
  - `bytes=5-2`, garbage, `items=0-1` and multi-range → `.full`.
  - Zero-length file behaviour, and the `contentRange` string.
- **`HTTPResponseTests`**: the header block format (status line, `Content-Length`, `Connection: close`, default security headers); 206 headers; the error JSON shape; the 302 + `Set-Cookie` helper.
- **`HTTPRouterTests`**: exact match; `:param` capture; trailing slash; 404 vs 405 with `Allow`; HEAD falling back to GET.
- **`SSEEventTests`**: single and multi-line data; `\r\n` in data; the `retry` and `ping` encodings.
- **`WebAccessTests`**
  - Localhost: allowed with no code; bad Host → forbidden; `localhost:port` and `[::1]:port` OK.
  - LAN: no cookie → unauthorized; correct cookie, case-insensitive Bearer, and `?code=` all pass; wrong code → unauthorized.
  - Constant-time compare.
  - Origin mismatch on POST → forbidden; Origin absent → allowed.
  - Limiter: 10 failures → 429, then reset after the window (inject a clock).
  - `AccessCode.generate()` has length 16, uses only the alphabet, and produces distinct values.
- **`WAVInfoTests`**
  - Synthetic RIFF with `LIST` before `fmt ` (matching real SDS100 clips), with an odd-sized chunk to test padding.
  - The real-clip fixture shape: 8000 Hz, 1 channel, 16 bits, `dataBytes` 29120 → 1.82 s.
  - Truncated or non-RIFF input → nil; `isBrowserPlayablePCM` is true for format 1.
- **`ClipCatalogTests`**
  - Ids are 16 lowercase hex chars, stable across rebuilds, and don't depend on the absolute root location (they hash the relative path).
  - An unknown id → nil; `isValid` rejects `../`, uppercase and the wrong length.
  - `DiscoveryLog.clipRunName("A_RUN0002_08-18-08_05-12-2026.wav")` → `"A_RUN0002"`.
- **`HTTPServerIntegrationTests`**
  - Start `HTTPServer(port: 0, loopbackOnly: true)`; `NWListener` supports port 0, so read the port from `.ready`.
  - Using `URLSession`: GET JSON; a temp WAV file served with `Range: bytes=0-1` → 206 and 2 bytes; HEAD → no body; 416; a second server on the same fixed port → `.failed(addressInUse: true)`.
  - SSE: connect with a `URLSession` data task, call `broadcast`, and assert the bytes arrive. Then stop the server and assert the connection closes.

The app target is an executable without a test target. Keep the `@MainActor` glue thin and rely on the manual checks below.

### 4.2 Manual checks (with `P=8642`)

```sh
# Localhost scope
curl -i http://127.0.0.1:$P/api/session
curl -s http://127.0.0.1:$P/api/status | jq .
curl -i -H 'Host: evil.example' http://127.0.0.1:$P/api/status            # 403
curl -i -X POST http://127.0.0.1:$P/api/scanner/key -d 'key=menu'          # 415 (form CSRF blocked)
curl -i -X POST -H 'Content-Type: application/json' -H 'Origin: http://evil.example' \
     -d '{"key":"menu"}' http://127.0.0.1:$P/api/scanner/key              # 403
curl -i -X POST -H 'Content-Type: application/json' -d '{"key":"menu"}' http://127.0.0.1:$P/api/scanner/key   # 204 / 409
curl -N http://127.0.0.1:$P/api/events                                     # status events stream, ": ping" every 15 s
curl -OJ http://127.0.0.1:$P/api/hits.csv
curl -s -G http://127.0.0.1:$P/api/activity/talkgroups --data-urlencode "system=Michigan's Public Safety Communications System (MPSCS)" --data-urlencode "site=Kent County Simulcast" | jq '.talkgroups[0]'
curl -s -G http://127.0.0.1:$P/api/clips --data-urlencode "system=…" --data-urlencode "site=…" --data-urlencode "tgid=3159" | jq .
curl -i -H 'Range: bytes=0-1' http://127.0.0.1:$P/clips/<id>.wav           # 206, Content-Range: bytes 0-1/…
curl -I http://127.0.0.1:$P/clips/<id>.wav                                 # HEAD
curl -i http://127.0.0.1:$P/clips/../../etc/passwd                          # 400
curl -i http://127.0.0.1:$P/clips/ffffffffffffffff.wav                      # 404

# LAN scope (from another machine)
curl -i http://<host>.local:$P/api/status                                  # 401 JSON
curl -i -H "Authorization: Bearer $CODE" http://<host>.local:$P/api/status # 200
curl -i "http://<host>.local:$P/?code=$CODE"                               # 302 + Set-Cookie
for i in $(seq 12); do curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' -d '{"code":"nope"}' http://<host>.local:$P/api/session; done   # 401…429
```

**Browser checks:**
- Safari and Chrome on the Mac.
- iPhone Safari over LAN: open the link or QR code, play a single clip, Play All through 10+ clips, and lock the screen mid-queue.
- Android Chrome, where `.local` may not resolve, so use the IP URL.

**Behaviour checks:**
- Two tabs open, while playing audio (connection-limit check).
- Port 8642 already in use (`nc -l 8642`) → the Settings error appears.
- Toggle the scope, regenerate the code (the old cookie gets 401), close the main window with web enabled (the server keeps running), and disconnect the scanner while SSE is open.

---

## 5. Risks and gotchas

1. **Clip format.** The stored clips are linear PCM, 8 kHz mono 16-bit (verified with `afinfo`), so `<audio>` plays them natively in Safari, Chrome and Firefox. The `LIST/INFO` + `unid` chunk sits before `fmt `, so `WAVInfo` must walk chunks rather than assume a 44-byte header. Durations come from the WAV header, not `AVAudioFile`, which `ClipsWindow.swift:35` opens per clip on main and which is too slow for listing.
2. **iOS Safari needs Range support.** It probes with `Range: bytes=0-1` and refuses to play unless it gets a correct 206 with `Content-Range`. That's why Range handling lives in the server.
   - Play All should reuse one `<audio>` element. Start it from a user tap; then calling `play()` from the `ended` handler is allowed.
   - Background tabs on iOS may pause the queue, which is acceptable for v1.
3. **Browser connection limits.** HTTP/1.1 browsers allow 6 connections per host, and every responses-close connection plus each SSE stream counts.
   - Use exactly one `EventSource` per tab.
   - Clip requests are short-lived because of `Connection: close`.
   - Several tabs could starve each other. The server caps streams at 8 (503 beyond that), and the client falls back to polling on 503.
   - Optional: close the `EventSource` on `visibilitychange` → hidden.
4. **SSE event naming.** Never send `event: error` (see §2.11). Also, a 401 response closes `EventSource` permanently, so the client must handle `readyState === CLOSED`.
5. **Large lists.** Hits are capped at 5,000 (`ScannerController.swift:344`), about 1.5 MB as JSON, so the default `limit` is 500. Console holds 2,000 lines. Activity has about 4,940 calls today and grows without bound, but responses are per system/site summaries, so payloads stay small. `ActivityStore.systems` / `sites(in:)` rescan all calls on each request; that's fine at this size.
6. **App Nap.** Without the `beginActivity` assertion, a backgrounded app with no visible windows may throttle timers and delay network callbacks. Idle system sleep still stops everything, because the plan deliberately allows it; mention this in the README.
7. **Closing the window quits the app** (`ScannerDeckApp.swift:11`). This is addressed in §1.4. Opening only the Settings window may also interact with this; verify.
8. **Firewall and privacy.**
   - **Firewall prompt.** With the macOS Application Firewall on, the first LAN listen shows "Allow incoming connections?". Ad-hoc-signed builds (`build-app.sh:74-77`) may ask again after each rebuild. Developer ID builds from `release.sh` are usually allowed automatically. "Block all incoming connections" silently breaks LAN mode, so add a Settings hint.
   - **Local network privacy (macOS 15+).** It mainly gates outgoing local traffic and Bonjour. Accepting connections should not need it, but add `NSLocalNetworkUsageDescription` anyway and verify on the current OS.
   - **Bonjour is skipped in v1.** Advertising `_http._tcp` would require `NSBonjourServices`.
   - **No sandbox entitlement is needed today.** If the app is ever sandboxed, it will need `com.apple.security.network.server`.
9. **Hostname.** Use `SCDynamicStoreCopyLocalHostName` + `.local`, not `ProcessInfo.hostName`, which can be a DHCP or reverse-DNS name. `.local` mDNS doesn't resolve on some Android devices, which is why the IP URLs are shown as alternates.
10. **Security posture.**
    - The server is plain HTTP, so the LAN code travels in clear. The UI must say so.
    - Localhost scope with no auth needs both the Host check (DNS rebinding) and the JSON/Origin rule for POST (CSRF). Without them, any web page could send `KEY`, `POF` or `MSM` commands through the console endpoint.
    - `Referrer-Policy: no-referrer`, plus the 302 that strips `?code=`, keep the code out of history and referers.
    - Escape everything in the UI; names come from the SD card and scanner.
    - Console commands are unrestricted by design. An authenticated user can power the scanner off (`POF`), same as the app.
11. **Modal dialogs.** `FavoritesStore.confirmLeavingCard` runs `NSAlert.runModal()` (`FavoritesStore.swift:87`), and `exportHitsCSV` runs `NSSavePanel.runModal()` (`ScannerController.swift:373`). Web handlers must never call these, because they would block the main actor and every request. That's why `hitsCSV` is extracted and why `usb-mode` returns `favorites_unsaved`.
12. **Stale favorites IDs.** UUIDs are regenerated on every `load` (`FavoritesStore.swift:60`), for example when the card remounts after `cardMountedAt` (`ContentView.swift:73-74`). Clients must handle 404 by refetching.
13. **Imports and `errorMessage`.** `importRun` reports problems only through `activity.errorMessage`, which the Mac UI also shows as an alert. The web handler clears it before each run and reads it afterwards to fill `errors`. The Mac alert may also appear, which is acceptable.
14. **`scanCard` cost.** `scanCard()` parses every run folder on the card on the main actor. Only call it on `POST /api/discovery/rescan`, never on GET or in SSE. Likewise, don't call `FavoritesFolder.mountedCards()` / `mountedVolumeURLs` at the status-event rate; it is only computed in `DiscoveryState`.
15. **Port behaviour.**
    - With localhost scope bound to `127.0.0.1` only, browsers that try `localhost` → `::1` first will fall back to IPv4. Show `http://127.0.0.1:<port>/` as the URL.
    - The port may be free on 127.0.0.1 but taken on `*` (or the reverse), so detection happens on every restart.
    - Ports below 1024 need root; reject them in Settings.
16. **Swift concurrency.** Swift 6.4 runs the package in Swift 5 mode (tools 5.10). Keep `HTTPRequest`, `HTTPResponse` and DTOs `Sendable`, and mark `HTTPServer` `@unchecked Sendable` with all mutable state confined to its queue. This mirrors `ScannerLink` (`ScannerLink.swift:4`).
17. **Embedded literal limits.** The generator must reject `"""#` and `\#(` in sources. A JS file of a few tens of KB as one literal compiles fine.

**Suggested order:**
- Two implementers can start in parallel on day one:
  - **Backend:** ScannerKit `Web/` and its tests; then `WebServerController`, the Settings tab, static assets and `/api/session`; then the read routes, the POST routes, `WebEventHub`/SSE, and clips.
  - **Frontend:** in `WebUI/`, with a stub data mode if needed, coding against §2.
- **Integration** runs `SCANNERDECK_WEB_DIR=$PWD/WebUI swift run ScannerDeck`, then the build-script and README updates.

### Critical Files for Implementation
- /Users/neil/code/scanner/Sources/ScannerDeck/ScannerDeckApp.swift
- /Users/neil/code/scanner/Sources/ScannerDeck/Stores/ScannerController.swift
- /Users/neil/code/scanner/Sources/ScannerDeck/Stores/ActivityStore.swift
- /Users/neil/code/scanner/Sources/ScannerDeck/Views/SettingsView.swift
- /Users/neil/code/scanner/scripts/build-app.sh
- New: /Users/neil/code/scanner/Sources/ScannerKit/Web/HTTPServer.swift, /Users/neil/code/scanner/Sources/ScannerDeck/Web/WebAPI.swift, /Users/neil/code/scanner/WebUI/app.js
---

## Implementation notes / deviations

Backend as implemented. None of these change the JSON shapes, status codes, error codes or SSE event names in §2.

1. **`HTTPResponse.Body.eventStream` carries initial events.** It is `case eventStream(initial: [SSEEvent])`, so the first `status` and `discovery` events go to the new client only, right after `retry: 3000`.
2. **`AccessPolicy.AuthDecision` has a fourth case, `.rateLimited`** (→ 429). `authorize(_:limiter:)` takes the `FailedAttemptLimiter`. Host and Origin checks are also available on their own as `checkHostAndOrigin(_:)`, which `WebAPI` runs on every request, static files included.
3. **Rate limiting counts distinct wrong codes per IP.** Sending the same wrong code again (e.g. a stale cookie after **New Code**, on every request and SSE reconnect) counts once, so a browser with an old cookie can't lock itself out before reaching the code form. Brute force still needs distinct guesses, so it's still limited to 10 per 60 s. Requests with no code at all don't count. Once 10 distinct wrong codes have been seen within 60 s, every further code check from that IP gets 429 ("more than 10 failed checks → 429"), even with the right code, until the oldest failure is 60 s old. `GET /?code=` while blocked redirects without a cookie.
4. **`?code=` is accepted on any protected route**, not only `/`. The §4.1 test list requires this. Cookie and `Authorization: Bearer` work as specified (the `Bearer` keyword is case-insensitive, and codes are trimmed and case-insensitive everywhere). A request is authorised if **any** code it carries is right, so a stale cookie doesn't shadow a valid Bearer or `?code=`.
   - **`GET /api/session`** computes `authenticated` from the cookie or Bearer only (`?code=` is ignored there). It goes through the rate limiter: wrong codes count as failures, and while the IP is blocked it returns 200 with `authenticated: false`, without checking the code.
5. **Protected-route errors for `/clips/*`:** 401/429 are JSON like the rest of the API. 403 (bad Host) and 404 are `text/plain`. `If-None-Match` matching the clip ETag returns 304.
6. **`POST /api/scanner/connect` when already connected or connecting** (with no `port`, or the same port) returns 200 `LiveStatus` without reconnecting. With a different valid port, it reconnects.
7. **"Not connected" means no serial link is open** (`state == "disconnected"`). Key, volume, squelch and console commands are accepted while `connecting`, because the link is already open then.
8. **`favorites_unsaved`** is returned only when the unsaved favorites are on a card under `/Volumes/`. This matches when `confirmLeavingCard()` would have asked on the Mac.
9. **`GET /api/console?after=`** returns the newest `limit` lines with `seq > after` (not the oldest), and `lastSeq` is always the newest existing seq.
10. **`/api/hits` and `/api/console` with an out-of-range `limit`** clamp it to the range. A non-integer value → 400.
11. **The `status` SSE event also fires on `lastUpdate` and `massStorageUntil` changes**, throttled to 4/s. A connected scanner therefore sends a status event for each status packet, so the web UI's Live/Stale indicator stays accurate. The `discovery` event also fires when `errorMessage` changes, because `lastError` is part of `DiscoveryState`.
12. **`OPTIONS`** on `/api/*` and `/clips/*` → 405 with `Allow` (the route's methods, or `GET, HEAD, POST`). On static paths → 405 with `Allow: GET, HEAD`.
13. **Generated assets use a `##"""…"""##` raw literal** (not `#"""`). `embed-web.sh` rejects sources containing `"""##` or `\##`. Missing `WebUI/` files become small placeholders with a warning. `--strict` (used by `build-app.sh`) makes them an error.
14. **Connection limits.** The server allows 32 connections in total, with 4 reserved for loopback, and at most 8 per non-loopback IP (loopback is exempt). A response or event stream whose client accepts no data for 30 s is closed, so a client that stops reading can't hold a slot.
15. **Restarts.** `HTTPServer.stop(completion:)` calls back once the listener reaches `.cancelled`, and `WebServerController` starts the new server only after that. A bind that fails with EADDRINUSE is retried twice, 200 ms apart, before reporting "already in use".
16. **New Code** closes every open event stream (`HTTPServer.closeEventStreams()`), so revoked browsers reconnect and get 401. Changing the scope or port restarts the server, which closes everything.
17. **The web import guard is shared** (a static flag on `WebAPI`), so it survives a server restart during an import. The parser ignores blank CRLF lines before the request line (RFC 9112 §2.2).
18. **The `HTTPServer` sends `100 Continue`** when a client sends `Expect: 100-continue` (curl does for bodies over 1 KB). It drops an event-stream client whose unsent backlog exceeds 2 MB. It extends the parser's 400 cases with obsolete header line folding and malformed `Content-Length`.
19. **The Web Access settings tab lives in `SettingsView.swift` as `WebAccessSettings`.** It shows the address with the code included for LAN scope, and the QR code encodes that link.
