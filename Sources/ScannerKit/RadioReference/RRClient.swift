import Foundation

public struct RRCredentials: Codable, Sendable, Equatable {
    public var username: String
    public var password: String
    /// RadioReference Web Service application key (request one at radioreference.com/account/api).
    public var appKey: String

    public init(username: String = "", password: String = "", appKey: String = "") {
        self.username = username; self.password = password; self.appKey = appKey
    }

    public var isComplete: Bool { !username.isEmpty && !password.isEmpty && !appKey.isEmpty }
}

public enum RRError: LocalizedError {
    case missingCredentials
    case http(Int)
    case fault(String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .missingCredentials: return "Enter your RadioReference username, password and API key in Settings."
        case let .http(code): return "RadioReference returned HTTP \(code)."
        case let .fault(msg): return "RadioReference: \(msg)"
        case .badResponse: return "Could not read the RadioReference response."
        }
    }
}

public enum RRParam: Sendable {
    case int(String, Int)
    case string(String, String)
}

/// Client for the RadioReference SOAP web service (rpc/encoded). A premium
/// subscription plus an application key is required.
public final class RRClient: Sendable {
    public static let endpoint = URL(string: "https://api.radioreference.com/soap2/index.php")!
    public static let namespace = "http://api.radioreference.com/soap2"

    public let credentials: RRCredentials
    private let session: URLSession

    public init(credentials: RRCredentials, session: URLSession = .shared) {
        self.credentials = credentials
        self.session = session
    }

    public func call(_ method: String, _ params: [RRParam] = []) async throws -> XMLTree {
        guard credentials.isComplete else { throw RRError.missingCredentials }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(Self.namespace)#\(method)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data(Self.envelope(method: method, params: params, credentials: credentials).utf8)

        let (data, response) = try await session.data(for: request)
        let tree = XMLTree.parse(data)
        if let fault = tree?.first("Fault") {
            let message = fault.string("faultstring")
            throw RRError.fault(message.isEmpty ? fault.allText : message)
        }
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            throw RRError.http(http.statusCode)
        }
        guard let tree, let body = tree.first("Body") else { throw RRError.badResponse }
        return body.first("return") ?? body
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func envelope(method: String, params: [RRParam], credentials: RRCredentials) -> String {
        var body = ""
        for p in params {
            switch p {
            case let .int(name, value): body += "<\(name) xsi:type=\"xsd:int\">\(value)</\(name)>"
            case let .string(name, value): body += "<\(name) xsi:type=\"xsd:string\">\(escape(value))</\(name)>"
            }
        }
        body += """
        <authInfo xsi:type="ns1:authInfo">\
        <username xsi:type="xsd:string">\(escape(credentials.username))</username>\
        <password xsi:type="xsd:string">\(escape(credentials.password))</password>\
        <appKey xsi:type="xsd:string">\(escape(credentials.appKey))</appKey>\
        <version xsi:type="xsd:string">latest</version>\
        <style xsi:type="xsd:string">rpc</style>\
        </authInfo>
        """
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/" \
        xmlns:ns1="\(namespace)" xmlns:xsd="http://www.w3.org/2001/XMLSchema" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" \
        xmlns:SOAP-ENC="http://schemas.xmlsoap.org/soap/encoding/" \
        SOAP-ENV:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <SOAP-ENV:Body><ns1:\(method)>\(body)</ns1:\(method)></SOAP-ENV:Body></SOAP-ENV:Envelope>
        """
    }
}
