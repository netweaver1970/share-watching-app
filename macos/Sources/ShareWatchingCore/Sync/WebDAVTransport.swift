// SPDX-License-Identifier: Apache-2.0
// The data file on a WebDAV server (Nextcloud, ownCloud, a NAS, rclone, Apache mod_dav…), for
// devices that can't mount one as a folder (the iPhone's Files app can't). URLSession only.
//
// The file is encrypted before it travels (EncryptedDataFile), so the server only stores what it
// can't read. The WebDAV password travels inside TLS. On iOS 26, iPadOS 26, macOS Tahoe 26 and
// visionOS 26, URLSession advertises the hybrid post-quantum key exchange X25519MLKEM768 in TLS 1.3
// by default; it is used only when the server supports it too, else the handshake picks a classical
// group. Source: Apple Support, "Prepare your network for quantum-secure encryption in TLS",
// https://support.apple.com/en-us/122756 , and WWDC25 "Get ahead with quantum-secure
// cryptography", https://developer.apple.com/videos/play/wwdc2025/314/ . Earlier OS versions
// (this app runs from macOS 14 / iOS 17) aren't covered there: assume classical TLS on them.
import Foundation

/// Where the data file is on a WebDAV server, and as whom. The password is not in here: it is in
/// the Keychain under `secretAccount`.
public struct WebDAVAccount: Codable, Sendable, Equatable, Hashable {
    /// The WebDAV root, e.g. https://cloud.example.org/remote.php/dav/files/me/
    public var server: URL
    /// The file below `server`, e.g. "Share Watching.swdata" or "Apps/Share Watching.swdata".
    public var path: String
    public var username: String

    public static let defaultPath = "Share Watching.swdata"
    /// The Keychain service WebDAV passwords are kept under.
    public static let keychainService = "com.sharewatching.webdav"

    public init(server: URL, path: String = WebDAVAccount.defaultPath, username: String) {
        self.server = server
        self.path = path
        self.username = username
    }

    /// From what the user typed; throws when it isn't a usable https (or localhost http) URL.
    public init(server text: String, path: String, username: String) throws {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard let u = URL(string: t), u.host != nil else { throw WebDAVError.invalidURL }
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(server: u, path: p.isEmpty ? Self.defaultPath : p, username: username.trimmingCharacters(in: .whitespacesAndNewlines))
        try validate()
    }

    /// https only; plain http only to this device itself (a test server).
    public func validate() throws {
        guard let scheme = server.scheme?.lowercased(), let host = server.host?.lowercased(), !host.isEmpty else { throw WebDAVError.invalidURL }
        switch scheme {
        case "https": break
        case "http": guard Self.isLocal(host) else { throw WebDAVError.insecureURL }
        default: throw WebDAVError.invalidURL
        }
        guard !segments.isEmpty, !segments.contains(where: { $0 == "." || $0 == ".." }) else { throw WebDAVError.invalidURL }
    }

    static func isLocal(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost")
    }

    var segments: [String] { path.split(separator: "/").map(String.init).filter { !$0.isEmpty } }

    /// The server root, ending in "/".
    var root: URL {
        server.path.hasSuffix("/") ? server : server.appendingPathComponent("", isDirectory: true)
    }

    public var fileURL: URL {
        segments.dropLast().reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
            .appendingPathComponent(segments.last ?? Self.defaultPath, isDirectory: false)
    }

    /// The folders the file is in, below the server root, outermost first.
    var parentURLs: [URL] {
        var out: [URL] = []
        var u = root
        for s in segments.dropLast() {
            u = u.appendingPathComponent(s, isDirectory: true)
            out.append(u)
        }
        return out
    }

    /// The Keychain account the password is kept under: one per user and server.
    public var secretAccount: String {
        let port = server.port.map { ":\($0)" } ?? ""
        return "\(username)@\(server.host?.lowercased() ?? "")\(port)\(root.path(percentEncoded: true))"
    }

    /// Shown to the user: "cloud.example.org › Share Watching.swdata".
    public var label: String { (server.host ?? server.absoluteString) + " › " + segments.joined(separator: "/") }
}

public enum WebDAVError: Error, Equatable, LocalizedError {
    case invalidURL
    case insecureURL
    case noPassword
    case unauthorized
    case notFound
    case server(Int)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "That isn't a WebDAV address. Use the full URL, e.g. https://cloud.example.org/remote.php/dav/files/you/"
        case .insecureURL: "The server must use https. Plain http is only allowed for localhost."
        case .noPassword: "There is no password for this WebDAV account on this device. Set up the server again."
        case .unauthorized: "The server refused the username or password."
        case .notFound: "The server has no such folder. Check the server address and the file's path."
        case .server(let status): "The WebDAV server answered with an error (HTTP \(status))."
        case .network(let why): "Can't reach the WebDAV server: \(why)"
        }
    }
}

/// What a connection test found.
public struct WebDAVCheck: Sendable, Equatable {
    /// Whether the data file is already there (open it) or not (create it).
    public var fileExists: Bool
}

/// One resource of a PROPFIND answer.
struct WebDAVResource: Equatable {
    var href: String
    var etag: String?
    var lastModified: String?
    var contentLength: Int?
    var isCollection = false
}

public struct WebDAVTransport: DataFileTransport {
    public let account: WebDAVAccount
    let secrets: any SecretStore
    let session: URLSession

    /// `secrets` holds the password under `account.secretAccount`; `session` is for tests.
    public init(account: WebDAVAccount, secrets: any SecretStore, session: URLSession? = nil) {
        self.account = account
        self.secrets = secrets
        self.session = session ?? Self.makeSession()
    }

    public static func makeSession(_ configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        let c = configuration
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 30
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: c)
    }

    public var label: String { account.label }

    // MARK: DataFileTransport

    public func read() async throws -> (data: Data, version: String?)? {
        let (data, r) = try await send("GET", account.fileURL)
        switch r.statusCode {
        case 200...299:
            if let v = Self.version(etag: r.value(forHTTPHeaderField: "ETag"),
                                    lastModified: r.value(forHTTPHeaderField: "Last-Modified"), length: data.count) {
                return (data, v)
            }
            // No ETag nor date in the GET: ask the way the write will check.
            return (data, try await propfind(account.fileURL).flatMap(Self.version(of:)))
        case 404, 410: return nil
        default: throw Self.error(r.statusCode)
        }
    }

    public func write(_ data: Data, expecting: String?) async throws -> String? {
        var headers = ["Content-Type": "application/octet-stream"]
        if let expecting, let etag = Self.etag(in: expecting) {
            headers["If-Match"] = etag
        } else if let expecting {
            // The server gave no ETag: compare its date and length before writing. (There is a
            // small window between this check and the PUT that only an ETag closes.)
            let now = try await propfind(account.fileURL).flatMap { Self.version(etag: nil, lastModified: $0.lastModified, length: $0.contentLength) }
            guard now == expecting else { throw DataFileSyncError.changedMeanwhile }
        } else {
            headers["If-None-Match"] = "*"
        }

        var (_, r) = try await send("PUT", account.fileURL, body: data, headers: headers)
        if r.statusCode == 409 || (r.statusCode == 404 && expecting == nil) {
            // The folder it goes in isn't there yet.
            try await makeParents()
            (_, r) = try await send("PUT", account.fileURL, body: data, headers: headers)
        }
        switch r.statusCode {
        case 200...299: break
        case 412: throw DataFileSyncError.changedMeanwhile
        default: throw Self.error(r.statusCode)
        }
        if let etag = r.value(forHTTPHeaderField: "ETag"), let v = Self.version(etag: etag, lastModified: nil, length: data.count) {
            return v
        }
        return try await propfind(account.fileURL).flatMap(Self.version(of:))
    }

    // MARK: setting up

    /// Signs in and looks at the server root and the file: throws `WebDAVError` when something's
    /// wrong, else says whether the file is there yet.
    public func testConnection() async throws -> WebDAVCheck {
        try account.validate()
        guard let root = try await propfind(account.root) else { throw WebDAVError.notFound }
        guard root.isCollection else { throw WebDAVError.notFound }
        return WebDAVCheck(fileExists: try await propfind(account.fileURL) != nil)
    }

    /// Creates the folders the file is in, where they are missing (MKCOL).
    func makeParents() async throws {
        for u in account.parentURLs {
            let (_, r) = try await send("MKCOL", u)
            switch r.statusCode {
            case 200...299, 405: continue   // 405: it's already there
            default: throw Self.error(r.statusCode)
            }
        }
    }

    // MARK: HTTP

    static let propfindBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:getetag/><d:getlastmodified/><d:getcontentlength/><d:resourcetype/></d:prop></d:propfind>
        """.utf8)

    /// The resource at `url` (Depth 0), nil when there is none.
    func propfind(_ url: URL) async throws -> WebDAVResource? {
        let (data, r) = try await send("PROPFIND", url, body: Self.propfindBody,
                                       headers: ["Depth": "0", "Content-Type": "application/xml; charset=utf-8"])
        switch r.statusCode {
        case 207, 200: return WebDAVMultistatus.parse(data).first
        case 404, 410: return nil
        default: throw Self.error(r.statusCode)
        }
    }

    func send(_ method: String, _ url: URL, body: Data? = nil, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        try account.validate()
        guard let password = secrets.get(account: account.secretAccount) else { throw WebDAVError.noPassword }
        var q = URLRequest(url: url)
        q.httpMethod = method
        q.httpBody = body
        q.cachePolicy = .reloadIgnoringLocalCacheData
        // Basic auth, sent up front (WebDAV servers expect it; it only ever goes over https or to
        // localhost, and redirects elsewhere are refused below).
        q.setValue("Basic " + Data("\(account.username):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        for (k, v) in headers { q.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await session.data(for: q, delegate: SameOriginRedirects.shared)
            guard let http = response as? HTTPURLResponse else { throw WebDAVError.network("not an HTTP answer") }
            return (data, http)
        } catch let e as URLError {
            throw WebDAVError.network(e.localizedDescription)
        }
    }

    static func error(_ status: Int) -> Error {
        switch status {
        case 401, 403: WebDAVError.unauthorized
        case 404, 409, 410: WebDAVError.notFound
        default: WebDAVError.server(status)
        }
    }

    // MARK: versions
    // A version is "etag:<the ETag as sent>" when the server gives a strong ETag, else
    // "lm:<seconds since 1970>-<length>" from the modification date and the size.

    static func version(etag: String?, lastModified: String?, length: Int?) -> String? {
        if let etag = etag?.trimmingCharacters(in: .whitespaces), !etag.isEmpty, !etag.hasPrefix("W/") { return "etag:" + etag }
        if let lastModified, let d = httpDate(lastModified), let length { return "lm:\(Int(d.timeIntervalSince1970))-\(length)" }
        return nil
    }

    static func version(of r: WebDAVResource) -> String? {
        version(etag: r.etag, lastModified: r.lastModified, length: r.contentLength)
    }

    static func etag(in version: String) -> String? {
        version.hasPrefix("etag:") ? String(version.dropFirst(5)) : nil
    }

    static func httpDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            f.dateFormat = format
            if let d = f.date(from: s.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return nil
    }
}

/// Follows a redirect only to the same scheme, host and port, so the password isn't sent elsewhere.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = SameOriginRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url,
              from.scheme == to.scheme, from.host == to.host, from.port == to.port else { return nil }
        return request
    }
}

/// Reads a PROPFIND answer (207 Multi-Status). Namespace-aware, so `d:`, `D:` or no prefix and
/// Nextcloud's `oc:`/`nc:` extras all read the same; only properties in a 200 propstat count.
enum WebDAVMultistatus {
    static func parse(_ data: Data) -> [WebDAVResource] {
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        let d = Reader()
        p.delegate = d
        _ = p.parse()
        return d.resources
    }

    final class Reader: NSObject, XMLParserDelegate {
        var resources: [WebDAVResource] = []
        var current: WebDAVResource?
        var props: [String: String] = [:]
        var collection = false
        var stack: [String] = []
        var text = ""
        var status: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let dav = namespaceURI == "DAV:"
            stack.append(dav ? name : "")
            text = ""
            guard dav else { return }
            switch name {
            case "response": current = WebDAVResource(href: "")
            case "propstat": props = [:]; collection = false; status = nil
            case "collection" where stack.dropLast().last == "resourcetype": collection = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { stack.removeLast(); text = "" }
            guard namespaceURI == "DAV:" else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "href" where stack.dropLast().last == "response": current?.href = value
            case "getetag", "getlastmodified", "getcontentlength": props[name] = value
            case "status" where stack.dropLast().last == "propstat": status = value
            case "propstat":
                // "HTTP/1.1 200 OK"; a 404 propstat lists what the server doesn't have.
                guard status?.split(separator: " ").dropFirst().first == "200" else { break }
                if let v = props["getetag"], !v.isEmpty { current?.etag = v }
                if let v = props["getlastmodified"], !v.isEmpty { current?.lastModified = v }
                if let v = props["getcontentlength"].flatMap({ Int($0) }) { current?.contentLength = v }
                if collection { current?.isCollection = true }
            case "response":
                if let c = current { resources.append(c) }
                current = nil
            default: break
            }
        }
    }
}
