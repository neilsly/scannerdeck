import Foundation
import ScannerKit

/// The web UI's static files, embedded from `WebUI/` by `scripts/embed-web.sh`.
///
/// Set `SCANNERDECK_WEB_DIR` (e.g. `SCANNERDECK_WEB_DIR=$PWD/WebUI swift run ScannerDeck`) to
/// serve the files from disk on every request while developing.
enum WebAssets {
    private struct Asset {
        var file: String
        var contentType: String
        var embedded: String
    }

    private static let assets: [String: Asset] = {
        let index = Asset(file: "index.html", contentType: MIMEType.forExtension("html"), embedded: WebAssetSources.indexHTML)
        return [
            "/": index,
            "/index.html": index,
            "/app.js": Asset(file: "app.js", contentType: MIMEType.forExtension("js"), embedded: WebAssetSources.appJS),
            "/app.css": Asset(file: "app.css", contentType: MIMEType.forExtension("css"), embedded: WebAssetSources.appCSS),
            "/icon.svg": Asset(file: "icon.svg", contentType: MIMEType.forExtension("svg"), embedded: WebAssetSources.iconSVG),
        ]
    }()

    static let contentSecurityPolicy =
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; media-src 'self'; connect-src 'self'; frame-ancestors 'none'"

    static func isAssetPath(_ path: String) -> Bool { assets[path] != nil }

    private static let devDirectory: URL? = {
        guard let dir = ProcessInfo.processInfo.environment["SCANNERDECK_WEB_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true)
    }()

    private static func body(_ asset: Asset) -> Data {
        if let dir = devDirectory, let data = try? Data(contentsOf: dir.appendingPathComponent(asset.file)) {
            return data
        }
        return Data(asset.embedded.utf8)
    }

    /// The asset at `path` with an ETag (304 when it matches `ifNoneMatch`), or nil if `path`
    /// isn't an asset.
    static func response(for path: String, ifNoneMatch: String?) -> HTTPResponse? {
        guard let asset = assets[path] else { return nil }
        let data = body(asset)
        let etag = "\"\(FNV1a.hex64(data))\""
        var headers = [("ETag", etag), ("Cache-Control", "no-cache")]
        if asset.file == "index.html" {
            headers.append(("Content-Security-Policy", contentSecurityPolicy))
            headers.append(("X-Frame-Options", "DENY"))
        }
        if let ifNoneMatch, ifNoneMatch.split(separator: ",").contains(where: {
            let tag = $0.trimmingCharacters(in: .whitespaces)
            return tag == etag || tag == "W/" + etag || tag == "*"
        }) {
            return HTTPResponse(status: .notModified, headers: headers)
        }
        return HTTPResponse(status: .ok, headers: [("Content-Type", asset.contentType)] + headers, body: .data(data))
    }
}
