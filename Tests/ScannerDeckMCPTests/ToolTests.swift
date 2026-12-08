import Foundation
@testable import ScannerDeckMCP
import ScannerKit
import XCTest

final class ToolTests: XCTestCase {
    static let mpscs = "Michigan's Public Safety Communications System (MPSCS)"

    static let status: JSONValue = [
        "serverTime": "2026-12-08T04:51:30Z",
        "connection": ["state": "connected", "port": "/dev/cu.usbmodem1", "ports": [], "model": "SDS100",
                       "firmware": "Version 1.27.00", "lastUpdate": "2026-12-08T04:51:30Z", "usbSwitch": "none",
                       "canSwitchToMassStorage": true, "canSwitchToSerial": false],
        "ranges": ["volume": ["min": 0, "max": 15], "squelch": ["min": 0, "max": 15]],
        "scanner": ["mode": "Trunk Scan", "screen": "trunk_scan", "favoritesList": "Kent County", "system": .string(mpscs),
                    "systemType": "P25 Trunk", "department": "Police Dispatch", "site": "Kent County Simulcast",
                    "channel": "03ALTAC", "nameFromRR": true, "frequency": "770.906250MHz", "tgid": "TGID:3359",
                    "unitID": "", "rssi": "-70", "signal": 4, "volume": 11, "squelch": 3, "hold": false, "onChannel": false,
                    "usbModePrompt": false, "flags": ["att": false, "rec": false, "mute": true],
                    "displayText": ["Kent County Simulcast", "ID Searching..."], "inMenu": false],
        "idSearchLost": .string(mpscs),
    ]

    static func hit(_ start: String, tgid: String, channel: String, duration: Double = 2, unit: String = "",
                    site: String = "Kent County Simulcast", clip: String? = nil, rr: Bool = false) -> JSONValue
    {
        .obj(["id": "X", "start": .string(start), "end": .string(start), "durationSeconds": .double(duration),
              "system": .string(mpscs), "department": "Dept", "channel": .string(channel), "frequency": "770.9MHz",
              "tgid": .string(tgid), "unitID": .string(unit), "site": .string(site), "clipURL": clip.map(JSONValue.string),
              "nameFromRR": .bool(rr)])
    }

    // Newest first, as the app serves them.
    static let hits: JSONValue = ["total": 4, "matched": 4, "hits": [
        hit("2026-12-08T04:59:00Z", tgid: "TGID:3359", channel: "03ALTAC", duration: 4.5, unit: "UID:77",
            clip: "/clips/c063b9e8a33edb2f.wav", rr: true),
        hit("2026-12-08T04:50:00Z", tgid: "TGID:11801", channel: "41SPHLSEC1", duration: 1),
        hit("2026-12-08T04:40:00Z", tgid: "TGID:3359", channel: "03ALTAC", duration: 0.5),
        hit("2026-12-08T02:00:00Z", tgid: "TGID:3359", channel: "03ALTAC", duration: 9, site: "Ottawa County"),
    ]]

    static let activity: JSONValue = ["recording": true, "systems": [
        ["name": .string(mpscs), "rr": ["systemId": 100, "name": .string(mpscs)],
         "sites": [["name": "Kent County Simulcast", "calls": 21367, "loggedSince": "2026-12-05T06:09:43Z"]]],
        ["name": "Grand Rapids Trunk", "sites": [["name": "North", "calls": 1], ["name": "South", "calls": 2]]],
    ]]

    static func talkgroup(_ tgid: String, _ name: String, calls: Int, airtime: Double, last: String, enc: String = "none") -> JSONValue {
        ["tgid": .string(tgid), "name": .string(name), "nameSource": "radioreference", "category": "Cat", "encryption": .string(enc),
         "encryptionSource": "radioreference", "pattern": "regular", "patternExplanation": "Heard on more than one day.",
         "calls": .int(calls), "airtimeSeconds": .double(airtime), "firstHeard": "2026-12-04T06:24:04Z", "lastHeard": .string(last),
         "distinctDays": 4, "unitCount": 10, "hourCounts": .array(Array(repeating: 1, count: 24)), "busiestHours": "2 AM–8 AM",
         "clipCount": 5]
    }

    static let talkgroups: JSONValue = ["system": .string(mpscs), "site": "Kent County Simulcast", "favoritesLoaded": false,
                                        "talkgroups": [
                                            talkgroup("11801", "41SPHLSEC1", calls: 1664, airtime: 100, last: "2026-12-08T04:00:00Z"),
                                            talkgroup("3187", "08P911", calls: 925, airtime: 5000, last: "2026-12-08T04:50:00Z", enc: "full"),
                                            talkgroup("3359", "03ALTAC", calls: 10, airtime: 20, last: "2026-12-07T04:50:00Z"),
                                        ]]

    func server(allowControl: Bool = false, clipsRoot: URL = URL(fileURLWithPath: "/nonexistent-clips"),
                extra: [String: JSONValue] = [:]) -> (MCPServer, MockTransport)
    {
        var routes: [String: JSONValue] = ["/api/status": Self.status, "/api/hits": Self.hits, "/api/activity": Self.activity,
                                           "/api/activity/talkgroups": Self.talkgroups]
        routes.merge(extra) { _, b in b }
        let t = MockTransport(routes: routes)
        return (makeServer(t, allowControl: allowControl, clipsRoot: clipsRoot), t)
    }

    // MARK: Status

    func testScannerStatus() async throws {
        let (s, t) = server()
        let out = try await s.callJSON("get_scanner_status")
        XCTAssertEqual(t.requests, [APIRequest(path: "/api/status")])
        XCTAssertEqual(out["connection"]?["state"], "connected")
        let sc = try XCTUnwrap(out["scanner"])
        XCTAssertEqual(sc["system"]?.stringValue, Self.mpscs)
        XCTAssertEqual(sc["channel"], "03ALTAC")
        XCTAssertEqual(sc["nameFromRR"], true)
        XCTAssertEqual(sc["tgid"], "TGID:3359")
        XCTAssertNil(sc["unitID"], "empty fields are left out")
        XCTAssertEqual(sc["idSearch"], true)
        XCTAssertEqual(sc["muted"], true)
        XCTAssertNil(sc["displayText"])
        XCTAssertEqual(out["idSearchLost"]?.stringValue, Self.mpscs)
        XCTAssertEqual(out["ranges"]?["volume"], "0-15")

        let withText = try await s.callJSON("get_scanner_status", ["include_display_text": true])
        XCTAssertEqual(withText["scanner"]?["displayText"]?.arrayValue?.count, 2)
    }

    func testScannerStatusWhenDisconnected() async throws {
        let t = MockTransport(routes: ["/api/status": ["connection": ["state": "disconnected", "model": "", "firmware": ""],
                                                       "ranges": ["volume": ["min": 0, "max": 15], "squelch": ["min": 0, "max": 15]]]])
        let out = try await makeServer(t).callJSON("get_scanner_status")
        XCTAssertEqual(out["connection"]?["state"], "disconnected")
        XCTAssertNil(out["scanner"])
        XCTAssertTrue(out["note"]?.stringValue?.contains("isn't connected") == true)
    }

    func testIDSearchFromDisplay() {
        XCTAssertEqual(ScannerTools.idSearch(displayText: ["ID Scanning..."]), false)
        XCTAssertEqual(ScannerTools.idSearch(displayText: ["x", "MPSCS ID Search On"]), true)
        XCTAssertNil(ScannerTools.idSearch(displayText: ["GRPD Dispatch"]))
    }

    // MARK: Errors

    func testAppNotRunning() async throws {
        let t = MockTransport(webEnabled: nil) { _ in throw TransportError.unreachable("http://127.0.0.1:8888") }
        let (text, isError) = try await makeServer(t).callTool("get_scanner_status")
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("isn't running"), text)
        XCTAssertTrue(text.contains("http://127.0.0.1:8888"), text)
    }

    func testWebAccessOff() async throws {
        let t = MockTransport(webEnabled: false) { _ in throw TransportError.unreachable("http://127.0.0.1:8888") }
        let (text, _) = try await makeServer(t).callTool("get_audio_status")
        XCTAssertTrue(text.contains("turn on Web Access"), text)
    }

    func testTimeout() async throws {
        let t = MockTransport { _ in throw TransportError.timedOut("http://127.0.0.1:8888") }
        let (text, isError) = try await makeServer(t).callTool("tail_console")
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("didn't answer"), text)
    }

    func testWrongAccessCode() async throws {
        let t = MockTransport { _ in APIResponse(status: 401, json: ["error": ["code": "unauthorized", "message": "x"]]) }
        let (text, isError) = try await makeServer(t).callTool("get_scanner_status")
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("access code"), text)
        XCTAssertTrue(text.contains("SCANNERDECK_TOKEN"), text)
    }

    func testAPIErrorMessageIsPassedOn() async throws {
        let t = MockTransport { _ in
            APIResponse(status: 404, json: ["error": ["code": "not_found", "message": "This app has no audio input support."]])
        }
        let (text, isError) = try await makeServer(t).callTool("get_audio_status")
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("This app has no audio input support."), text)
        XCTAssertTrue(text.contains("404"), text)
    }

    // MARK: Hits

    func testSearchHitsDefaults() async throws {
        let (s, t) = server()
        let out = try await s.callJSON("search_hits")
        XCTAssertEqual(t.requests, [APIRequest(path: "/api/hits", query: [("limit", "5000")])])
        XCTAssertEqual(out["matched"], 4)
        XCTAssertEqual(out["returned"], 4)
        XCTAssertEqual(out["system"]?.stringValue, Self.mpscs, "the shared system is hoisted")
        XCTAssertNil(out["site"], "sites differ, so they stay per hit")
        let first = try XCTUnwrap(out["hits"]?[0])
        XCTAssertNil(first["system"])
        XCTAssertEqual(first["site"], "Kent County Simulcast")
        XCTAssertEqual(first["nameFromRR"], true)
        XCTAssertNil(out["hits"]?[1]?["nameFromRR"])
        XCTAssertEqual(first["clipId"], "c063b9e8a33edb2f")
        XCTAssertEqual(first["clipURL"], "http://127.0.0.1:8888/clips/c063b9e8a33edb2f.wav")
        XCTAssertNil(first["clipPath"])
        XCTAssertEqual(first["unitID"], "UID:77")
        XCTAssertNotNil(out["clipNote"])
    }

    func testSearchHitsFilters() async throws {
        let (s, _) = server()
        // TGID in either form, relative time, site substring.
        var out = try await s.callJSON("search_hits", ["talkgroup": "3359", "since": "30m", "site": "kent"])
        XCTAssertEqual(out["matched"], 2)
        out = try await s.callJSON("search_hits", ["talkgroup": "TGID:3359", "min_duration_seconds": 1])
        XCTAssertEqual(out["matched"], 2)
        out = try await s.callJSON("search_hits", ["with_clip_only": true])
        XCTAssertEqual(out["matched"], 1)
        out = try await s.callJSON("search_hits", ["query": "sphl"])
        XCTAssertEqual(out["matched"], 1)
        XCTAssertEqual(out["hits"]?[0]?["tgid"], "TGID:11801")
        out = try await s.callJSON("search_hits", ["query": "ottawa"])
        XCTAssertEqual(out["matched"], 1, "query looks at the site too")
        out = try await s.callJSON("search_hits", ["until": "2026-12-08T04:45:00Z", "since": "2026-12-08T03:00:00Z"])
        XCTAssertEqual(out["matched"], 1)
        out = try await s.callJSON("search_hits", ["unit_id": "uid:77"])
        XCTAssertEqual(out["matched"], 1)
        out = try await s.callJSON("search_hits", ["system": "nope"])
        XCTAssertEqual(out["matched"], 0)
        XCTAssertEqual(out["hits"], [])
    }

    func testSearchHitsLimit() async throws {
        let (s, _) = server()
        let out = try await s.callJSON("search_hits", ["limit": "2"])
        XCTAssertEqual(out["matched"], 4)
        XCTAssertEqual(out["returned"], 2)
        XCTAssertTrue(out["note"]?.stringValue?.contains("2 more matched") == true)
    }

    func testSearchHitsBadTime() async throws {
        let (s, _) = server()
        let (text, isError) = try await s.callTool("search_hits", ["since": "yesterday-ish"])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("since"), text)
    }

    func testSearchHitsClipPaths() async throws {
        let root = try makeClipsFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let rel = "\(Self.mpscs)/Kent County Simulcast/3359/LIVE_1.wav"
        let id = ClipID.make(relativePath: rel)
        let hits: JSONValue = ["total": 1, "matched": 1, "hits": [Self.hit("2026-12-08T04:59:00Z", tgid: "TGID:3359", channel: "A", clip: "/clips/\(id).wav")]]
        let (s, _) = server(clipsRoot: root, extra: ["/api/hits": hits])
        let out = try await s.callJSON("search_hits", ["include_clip_paths": true])
        XCTAssertEqual(resolved(out["hits"]?[0]?["clipPath"]), root.appendingPathComponent(rel).resolvingSymlinksInPath().path)
    }

    // MARK: Activity

    func testActivityOverview() async throws {
        let (s, _) = server()
        let out = try await s.callJSON("get_activity_overview")
        XCTAssertEqual(out["recordingLiveCalls"], true)
        XCTAssertEqual(out["systems"]?[0]?["radioReference"]?["systemId"], 100)
        XCTAssertEqual(out["systems"]?[0]?["sites"]?[0]?["calls"], 21367)
    }

    func testTalkgroupActivityResolvesPartialNamesAndSingleSite() async throws {
        let (s, t) = server()
        let out = try await s.callJSON("get_talkgroup_activity", ["system": "mpscs", "limit": 2])
        XCTAssertEqual(t.requests.last?.queryValue("system"), Self.mpscs)
        XCTAssertEqual(t.requests.last?.queryValue("site"), "Kent County Simulcast")
        XCTAssertEqual(out["talkgroupsLogged"], 3)
        XCTAssertEqual(out["returned"], 2)
        XCTAssertEqual(out["talkgroups"]?[0]?["tgid"], "11801")
        XCTAssertNil(out["talkgroups"]?[0]?["encryption"], "\"none\" is left out")
        XCTAssertEqual(out["talkgroups"]?[1]?["encryption"], "full")
        XCTAssertNil(out["talkgroups"]?[0]?["hourCounts"])
        XCTAssertNotNil(out["patterns"]?["regular"])
    }

    func testTalkgroupActivitySortAndFilter() async throws {
        let (s, _) = server()
        var out = try await s.callJSON("get_talkgroup_activity", ["system": "MPSCS", "sort_by": "airtime", "include_hour_counts": true])
        XCTAssertEqual(out["talkgroups"]?[0]?["tgid"], "3187")
        XCTAssertEqual(out["talkgroups"]?[0]?["hourCounts"]?.arrayValue?.count, 24)
        out = try await s.callJSON("get_talkgroup_activity", ["system": "MPSCS", "sort_by": "last_heard"])
        XCTAssertEqual(out["talkgroups"]?[0]?["tgid"], "3187")
        out = try await s.callJSON("get_talkgroup_activity", ["system": "MPSCS", "talkgroup": "TGID:3359"])
        XCTAssertEqual(out["matched"], 1)
        out = try await s.callJSON("get_talkgroup_activity", ["system": "MPSCS", "encryption": "full"])
        XCTAssertEqual(out["matched"], 1)
        out = try await s.callJSON("get_talkgroup_activity", ["system": "MPSCS", "min_calls": 900])
        XCTAssertEqual(out["matched"], 2)
    }

    func testTalkgroupActivityNeedsSiteWhenSeveral() async throws {
        let (s, _) = server()
        let (text, isError) = try await s.callTool("get_talkgroup_activity", ["system": "grand rapids"])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("\"North\""), text)
        let (text2, isError2) = try await s.callTool("get_talkgroup_activity", ["system": "nowhere"])
        XCTAssertTrue(isError2)
        XCTAssertTrue(text2.contains("No logged system matches"), text2)
    }

    func testTalkgroupActivityRequiresSystem() async throws {
        let (s, _) = server()
        let (text, isError) = try await s.callTool("get_talkgroup_activity")
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("system is required"), text)
    }

    // MARK: Clips

    /// The temporary folder is under /var → /private/var; compare real paths.
    func resolved(_ v: JSONValue?) -> String? {
        v?.stringValue.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    }

    func makeClipsFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-clips-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent("\(Self.mpscs)/Kent County Simulcast/3359", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 1 s of 16 kHz mono 16-bit PCM.
        func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        let data = 32000
        var bytes = Array("RIFF".utf8) + le32(36 + data) + Array("WAVE".utf8)
        bytes += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(16000) + le32(32000) + le16(2) + le16(16)
        bytes += Array("data".utf8) + le32(data) + [UInt8](repeating: 0, count: data)
        try Data(bytes).write(to: dir.appendingPathComponent("LIVE_1.wav"))
        return root
    }

    func testListClipsNewestFirstWithPaths() async throws {
        let root = try makeClipsFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = ClipID.make(relativePath: "\(Self.mpscs)/Kent County Simulcast/3359/LIVE_1.wav")
        let clips: JSONValue = ["system": .string(Self.mpscs), "site": "Kent County Simulcast", "tgid": "3359", "name": "03ALTAC", "clips": [
            ["id": "1111111111111111", "url": "/clips/1111111111111111.wav", "time": "2026-12-07T00:00:00Z", "durationSeconds": 1, "run": "Live", "sizeBytes": 10, "mime": "audio/wav"],
            ["id": .string(id), "url": .string("/clips/\(id).wav"), "time": "2026-12-08T00:00:00Z", "durationSeconds": 1, "run": "Live", "sizeBytes": 32044, "mime": "audio/wav"],
        ]]
        let (s, t) = server(clipsRoot: root, extra: ["/api/clips": clips])
        let out = try await s.callJSON("list_clips", ["system": "MPSCS", "talkgroup": "TGID:3359"])
        XCTAssertEqual(t.requests.last?.queryValue("tgid"), "3359")
        XCTAssertEqual(out["name"], "03ALTAC")
        XCTAssertEqual(out["clips"]?[0]?["id"]?.stringValue, id, "newest first")
        XCTAssertEqual(resolved(out["clips"]?[0]?["path"]),
                       root.appendingPathComponent("\(Self.mpscs)/Kent County Simulcast/3359/LIVE_1.wav").resolvingSymlinksInPath().path)
        XCTAssertNil(out["clips"]?[1]?["path"])
        XCTAssertEqual(out["clips"]?[1]?["url"], "http://127.0.0.1:8888/clips/1111111111111111.wav")
        XCTAssertNotNil(out["pathNote"])

        let since = try await s.callJSON("list_clips", ["system": "MPSCS", "talkgroup": "3359", "since": "2026-12-07T12:00:00Z"])
        XCTAssertEqual(since["matched"], 1)
    }

    func testGetClip() async throws {
        let root = try makeClipsFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = ClipID.make(relativePath: "\(Self.mpscs)/Kent County Simulcast/3359/LIVE_1.wav")
        let (s, t) = server(clipsRoot: root)
        let out = try await s.callJSON("get_clip", ["clip_id": .string("http://127.0.0.1:8888/clips/\(id.uppercased()).wav")])
        XCTAssertTrue(t.requests.isEmpty, "reads the file directly")
        XCTAssertEqual(out["id"]?.stringValue, id)
        XCTAssertTrue(out["path"]?.stringValue?.hasSuffix("/3359/LIVE_1.wav") == true)
        XCTAssertEqual(out["durationSeconds"], 1)
        XCTAssertEqual(out["sizeBytes"], 32044)
        XCTAssertEqual(out["format"], "PCM 16-bit, 16000 Hz, mono")
        XCTAssertEqual(out["folder"]?.stringValue, "\(Self.mpscs)/Kent County Simulcast/3359")

        let (missing, isError) = try await s.callTool("get_clip", ["clip_id": "0123456789abcdef"])
        XCTAssertTrue(isError)
        XCTAssertTrue(missing.contains("No clip file"), missing)
        let (bad, isError2) = try await s.callTool("get_clip", ["clip_id": "../../etc/passwd"])
        XCTAssertTrue(isError2)
        XCTAssertTrue(bad.contains("16-character"), bad)
    }

    // MARK: Favorites, audio, console

    static let favorites: JSONValue = ["loaded": true, "directory": "/Volumes/SDS100/BCDx36HP/favorites_lists", "isDirty": false, "lists": [
        ["id": "L1", "name": "Kent County", "filename": "f_000001.hpd", "systems": [
            ["id": "S1", "name": .string(mpscs), "kind": "trunk", "systemType": "P25Standard", "avoided": false,
             "siteCount": 1, "departmentCount": 2, "channelCount": 3],
            ["id": "S2", "name": "Kent Fire", "kind": "conventional", "systemType": "Conventional", "avoided": true,
             "siteCount": 0, "departmentCount": 1, "channelCount": 1],
        ]],
    ]]

    static let favSystem: JSONValue = ["id": "S1", "name": .string(mpscs), "kind": "trunk", "systemType": "P25Standard", "avoided": false,
                                       "siteCount": 1, "departmentCount": 2, "channelCount": 3,
                                       "sites": [["id": "X", "name": "Kent County Simulcast", "avoided": false, "latitude": "42.9",
                                                  "longitude": "-85.6", "rangeMiles": "20", "frequencies": [["frequencyMHz": 851.0, "lcn": "1"]]]],
                                       "departments": [
                                           ["id": "D1", "name": "Sheriff", "avoided": false, "channels": [
                                               ["id": "C1", "name": "Sheriff Disp", "avoided": false, "kind": "talkgroup", "tgid": "3159",
                                                "serviceType": 3, "serviceTypeName": "Law Dispatch"],
                                               ["id": "C2", "name": "Sheriff Tac", "avoided": true, "kind": "talkgroup", "tgid": "3160",
                                                "serviceType": 4, "serviceTypeName": "Law Tac"],
                                           ]],
                                           ["id": "D2", "name": "Fire", "avoided": false, "channels": [
                                               ["id": "C3", "name": "Fire Disp", "avoided": false, "kind": "talkgroup", "tgid": "3301",
                                                "serviceType": 2, "serviceTypeName": "Fire Dispatch"],
                                           ]],
                                       ]]

    func testListFavorites() async throws {
        let (s, _) = server(extra: ["/api/favorites": Self.favorites])
        var out = try await s.callJSON("list_favorites")
        XCTAssertEqual(out["lists"]?[0]?["systems"]?.arrayValue?.count, 2)
        XCTAssertEqual(out["lists"]?[0]?["systems"]?[1]?["avoided"], true)
        XCTAssertNil(out["lists"]?[0]?["systems"]?[0]?["avoided"])
        out = try await s.callJSON("list_favorites", ["query": "fire"])
        XCTAssertEqual(out["lists"]?[0]?["systems"]?.arrayValue?.count, 1)
    }

    func testListFavoritesNotLoaded() async throws {
        let (s, _) = server(extra: ["/api/favorites": ["loaded": false, "isDirty": false, "lists": []]])
        let out = try await s.callJSON("list_favorites")
        XCTAssertEqual(out["loaded"], false)
        XCTAssertNotNil(out["note"])
    }

    func testFavoritesSystemByName() async throws {
        let (s, t) = server(extra: ["/api/favorites": Self.favorites, "/api/favorites/lists/L1/systems/S1": Self.favSystem])
        var out = try await s.callJSON("get_favorites_system", ["list": "kent county", "system": "MPSCS"])
        XCTAssertEqual(t.requests.last?.path, "/api/favorites/lists/L1/systems/S1")
        XCTAssertEqual(out["channelsMatched"], 3)
        XCTAssertEqual(out["departments"]?[0]?["channels"]?[1]?["avoided"], true)
        XCTAssertNil(out["sites"])
        out = try await s.callJSON("get_favorites_system", ["list": "L1", "system": "S1", "query": "tac", "include_sites": true])
        XCTAssertEqual(out["channelsMatched"], 1)
        XCTAssertEqual(out["departments"]?.arrayValue?.count, 1)
        XCTAssertEqual(out["sites"]?[0]?["frequencies"], 1)
        out = try await s.callJSON("get_favorites_system", ["list": "L1", "system": "S1", "limit": 1])
        XCTAssertEqual(out["channelsReturned"], 1)
        XCTAssertNotNil(out["note"])
        let (text, isError) = try await s.callTool("get_favorites_system", ["list": "L1", "system": "Ottawa"])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("Kent Fire"), "lists the known systems: \(text)")
    }

    func testAudioStatus() async throws {
        let audio: JSONValue = ["available": true, "running": true, "device": "Line In", "level": ["rms": -60.5, "peak": -50.0],
                                "listeners": 1, "maxListeners": 8, "recording": true, "recordingCall": false, "permission": "granted"]
        let (s, _) = server(extra: ["/api/audio": audio])
        let out = try await s.callJSON("get_audio_status")
        XCTAssertEqual(out["capturing"], true)
        XCTAssertEqual(out["levelDBFS"]?["rms"], -60.5)
        XCTAssertNil(out["error"])
    }

    func testTailConsole() async throws {
        let console: JSONValue = ["lastSeq": 12, "showStatusPackets": false, "lines": [
            ["seq": 10, "time": "2026-12-08T04:51:17Z", "direction": "sent", "text": "GSI"],
            ["seq": 11, "time": "2026-12-08T04:51:18Z", "direction": "info", "text": "Recorded LIVE_1.wav"],
            ["seq": 12, "time": "2026-12-08T04:51:19Z", "direction": "received", "text": .string(String(repeating: "x", count: 1000))],
        ]]
        let (s, t) = server(extra: ["/api/console": console])
        var out = try await s.callJSON("tail_console", ["limit": 2, "after_seq": 5])
        XCTAssertEqual(t.requests.last?.queryValue("limit"), "2")
        XCTAssertEqual(t.requests.last?.queryValue("after"), "5")
        XCTAssertEqual(out["returned"], 2)
        let line = try XCTUnwrap(out["lines"]?[0]?.stringValue)
        XCTAssertTrue(line.hasPrefix("11 ") && line.hasSuffix("[info] Recorded LIVE_1.wav"), line)
        XCTAssertLessThan(out["lines"]?[1]?.stringValue?.count ?? 0, 450, "long lines are truncated")
        out = try await s.callJSON("tail_console", ["direction": "sent"])
        XCTAssertEqual(t.requests.last?.queryValue("limit"), "2000", "fetches more when filtering")
        XCTAssertEqual(out["returned"], 1)
        let (text, isError) = try await s.callTool("tail_console", ["direction": "sideways"])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("direction"), text)
    }

    // MARK: Control

    func noContentServer(allowControl: Bool) -> (MCPServer, MockTransport) {
        let t = MockTransport { req in
            req.path == "/api/scanner/id-search" ? APIResponse(status: 200, json: Self.status) : APIResponse(status: 204, body: Data())
        }
        return (makeServer(t, allowControl: allowControl), t)
    }

    func testControlToolsRefusedByDefault() async throws {
        let (s, t) = noContentServer(allowControl: false)
        for (name, args) in [("press_key", ["key": "menu"]), ("set_volume", ["value": 3]), ("set_squelch", ["value": 3]),
                             ("set_id_search", ["enabled": true])] as [(String, JSONValue)]
        {
            let (text, isError) = try await s.callTool(name, args)
            XCTAssertTrue(isError, name)
            XCTAssertTrue(text.contains("SCANNERDECK_MCP_ALLOW_CONTROL=1"), text)
        }
        XCTAssertTrue(t.requests.isEmpty, "nothing reaches the app")
    }

    func testPressKey() async throws {
        let (s, t) = noContentServer(allowControl: true)
        let out = try await s.callJSON("press_key", ["key": "MENU"])
        XCTAssertEqual(out["pressed"], "menu")
        XCTAssertEqual(t.requests, [APIRequest(method: "POST", path: "/api/scanner/key", body: ["key": "menu"])])
        _ = try await s.callJSON("press_key", ["key": "7", "long": true])
        XCTAssertEqual(t.requests.last?.body, ["key": "7", "long": true])
        let (text, isError) = try await s.callTool("press_key", ["key": "selfdestruct"])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("Unknown key"), text)
        XCTAssertEqual(t.requests.count, 2)
    }

    func testLevels() async throws {
        let (s, t) = noContentServer(allowControl: true)
        _ = try await s.callJSON("set_volume", ["value": 9])
        XCTAssertEqual(t.requests.last, APIRequest(method: "POST", path: "/api/scanner/volume", body: ["value": 9]))
        _ = try await s.callJSON("set_squelch", ["value": "2"])
        XCTAssertEqual(t.requests.last, APIRequest(method: "POST", path: "/api/scanner/squelch", body: ["value": 2]))
        let (_, isError) = try await s.callTool("set_volume", ["value": -1])
        XCTAssertTrue(isError)
        let (_, missing) = try await s.callTool("set_volume")
        XCTAssertTrue(missing)
    }

    func testSetIDSearchReturnsStatus() async throws {
        let (s, t) = noContentServer(allowControl: true)
        let out = try await s.callJSON("set_id_search", ["enabled": false])
        XCTAssertEqual(t.requests.last, APIRequest(method: "POST", path: "/api/scanner/id-search", body: ["enabled": false]))
        XCTAssertEqual(out["status"]?["scanner"]?["channel"], "03ALTAC")
    }

    func testControlConflictIsToolError() async throws {
        let t = MockTransport { _ in
            APIResponse(status: 409, json: ["error": ["code": "not_trunked", "message": "The scanner isn't scanning a trunked system."]])
        }
        let (text, isError) = try await makeServer(t, allowControl: true).callTool("set_id_search", ["enabled": true])
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("not_trunked") && text.contains("trunked system"), text)
    }
}
