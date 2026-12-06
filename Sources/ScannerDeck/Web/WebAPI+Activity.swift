import Foundation
import ScannerKit

/// Site activity, Discovery import and clip listings.
extension WebAPI {
    // MARK: Activity

    func talkgroups(_ req: HTTPRequest) -> HTTPResponse {
        guard let system = req.query["system"], let site = req.query["site"] else {
            return Self.badRequest("system and site are required (site may be empty).")
        }
        guard activity.callCount(system: system, site: site) > 0 else {
            return Self.notFound("Nothing has been logged for that system and site.")
        }
        let rows = activity.talkgroupRows(system: system, site: site,
                                          favoritesTGIDs: favorites.trunkTGIDs(forSystem: system))
            .sorted { a, b in
                if a.calls != b.calls { return a.calls > b.calls }
                if a.airtime != b.airtime { return a.airtime > b.airtime }
                return a.tgid < b.tgid
            }
        let dtos = rows.map { r in
            TalkgroupRowDTO(r, clipCount: activity.clips(system: system, site: site, tgid: r.activity.tgid).count)
        }
        return .json(TalkgroupListDTO(system: system, site: site, favoritesLoaded: favorites.directory != nil, talkgroups: dtos))
    }

    func setRecording(_ req: HTTPRequest) -> HTTPResponse {
        guard let body = body(RecordingBody.self, req) else { return Self.badRequest("Send {\"enabled\": true|false}.") }
        activity.recording = body.enabled
        return .noContent
    }

    // MARK: Discovery

    func rescan() -> HTTPResponse {
        activity.scanCard()
        return .json(DiscoveryStateDTO(activity))
    }

    /// Imports runs one at a time, like the Mac's import sheet. The request stays open until
    /// the clip copies finish.
    func importRuns(_ req: HTTPRequest) async -> HTTPResponse {
        guard let body = body(ImportBody.self, req), !body.keys.isEmpty else {
            return Self.badRequest("Send {\"keys\": [\"…\"]} with at least one run key.")
        }
        guard activity.busy == nil, !Self.importing else {
            return Self.conflict("busy", activity.busy ?? "An import is already running.")
        }
        Self.importing = true
        defer { Self.importing = false }
        var imported: [String] = [], notFound: [String] = [], errors: [String] = []
        var last: ImportResultDTO.Place?
        for key in body.keys {
            guard let run = activity.pendingRuns.first(where: { $0.key == key }) else {
                notFound.append(key)
                continue
            }
            activity.errorMessage = nil
            await activity.importRun(run)
            if let message = activity.errorMessage {
                errors.append(message)
                // A run whose calls couldn't be saved is still pending; clips failing still imports it.
                if activity.pendingRuns.contains(where: { $0.key == key }) { continue }
            }
            imported.append(key)
            last = .init(system: run.system, site: run.site)
        }
        return .json(ImportResultDTO(imported: imported, notFound: notFound, errors: errors, lastImported: last,
                                     state: DiscoveryStateDTO(activity)))
    }

    // MARK: Clips

    func clipList(_ req: HTTPRequest) async -> HTTPResponse {
        guard let system = req.query["system"], let site = req.query["site"],
              let tgid = req.query["tgid"]?.trimmingCharacters(in: .whitespaces), !tgid.isEmpty
        else { return Self.badRequest("system, site and tgid are required (site may be empty).") }
        let urls = activity.clips(system: system, site: site, tgid: tgid)
        let name = activity.talkgroupRows(system: system, site: site, favoritesTGIDs: nil)
            .first { $0.activity.tgid == tgid }?.name ?? "TGID \(tgid)"
        let catalog = clips
        let cache = wavCache
        // File sizes and WAV headers are read off the main actor.
        let infos: [(size: Int, info: WAVInfo?)] = await Task.detached {
            urls.map { url in
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                if let cached = cache[url.path], cached.size == size { return cached }
                return (size, size > 0 ? WAVInfo.read(url) : nil)
            }
        }.value
        for (url, info) in zip(urls, infos) { wavCache[url.path] = info }
        if wavCache.count > 20000 { wavCache.removeAll() }
        let dtos = zip(urls, infos).map { url, info -> ClipDTO in
            let id = catalog.id(for: url)
            let duration = info.info.map { ($0.duration * 100).rounded() / 100 }
            var run = DiscoveryLog.clipRunName(url)
            if run.isEmpty, url.lastPathComponent.hasPrefix("LIVE_") { run = "Live" } // as in ClipsWindow
            return ClipDTO(id: id, url: "/clips/\(id).wav", time: DiscoveryLog.clipTime(url), durationSeconds: duration,
                           run: run, sizeBytes: info.size, mime: "audio/wav")
        }
        return .json(ClipListDTO(system: system, site: site, tgid: tgid, name: name, clips: dtos))
    }
}
