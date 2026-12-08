// SPDX-License-Identifier: Apache-2.0
// The data file in Google Drive or OneDrive, reached through their web APIs with the account the
// user signed in with in the app (CloudSignIn), so neither the provider's app nor the Files app is
// needed. The same file the Mac keeps through Google Drive for desktop or OneDrive's folder:
// "SharesWatch/SharesWatch.swdata" in My Drive or in OneDrive's root.
import Foundation

/// A signed-in account and where the file is in it. No tokens in here: the refresh token is in the
/// Keychain under `secretAccount`.
public struct CloudAccount: Codable, Sendable, Equatable, Hashable {
    public var provider: CloudProvider
    /// Stable id of the account (Google: the permission id; OneDrive: the drive id).
    public var accountID: String
    /// Shown to the user: the e-mail address or name.
    public var name: String
    /// The file below My Drive / the OneDrive root.
    public var path: String

    public static let defaultPath = "SharesWatch/SharesWatch.swdata"

    public init(provider: CloudProvider, accountID: String, name: String, path: String = CloudAccount.defaultPath) {
        self.provider = provider
        self.accountID = accountID
        self.name = name
        self.path = path
    }

    public var secretAccount: String { provider.rawValue + ":" + accountID }

    var segments: [String] { path.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." } }

    /// "Google Drive › SharesWatch/SharesWatch.swdata".
    public var label: String { provider.name + " › " + segments.joined(separator: "/") }

    /// The way to it, with `client` (this build's registration) and the Keychain for the token.
    public func transport(client: CloudClient, secrets: any SecretStore, session: URLSession? = nil) -> CloudDriveTransport {
        CloudDriveTransport(account: self, tokens: CloudTokenRegistry.shared.tokens(for: self, client: client, secrets: secrets), session: session)
    }
}

/// One token holder per account in this process, so two transports to the same account don't
/// refresh at once (OneDrive replaces the refresh token each time).
public final class CloudTokenRegistry: @unchecked Sendable {
    public static let shared = CloudTokenRegistry()
    let lock = NSLock()
    var holders: [String: CloudTokens] = [:]

    public func tokens(for account: CloudAccount, client: CloudClient, secrets: any SecretStore) -> CloudTokens {
        lock.lock(); defer { lock.unlock() }
        if let t = holders[account.secretAccount], t.client == client { return t }
        let t = CloudTokens(client: client, account: account.secretAccount, secrets: secrets)
        holders[account.secretAccount] = t
        return t
    }

    /// After a sign-in: the holder that starts with these tokens.
    public func register(_ tokens: CloudTokens, for account: CloudAccount) {
        lock.lock(); holders[account.secretAccount] = tokens; lock.unlock()
    }
}

/// Who signed in, as the drive service says.
public struct CloudIdentity: Sendable, Equatable {
    public var accountID: String
    public var name: String
}

public struct CloudDriveTransport: DataFileTransport {
    public let account: CloudAccount
    let tokens: CloudTokens
    let session: URLSession
    /// The API's address (tests point it at a stub).
    let base: URL

    public init(account: CloudAccount, tokens: CloudTokens, session: URLSession? = nil, base: URL? = nil) {
        self.account = account
        self.tokens = tokens
        self.session = session ?? WebDAVTransport.makeSession()
        self.base = base ?? Self.defaultBase(account.provider)
    }

    static func defaultBase(_ p: CloudProvider) -> URL {
        switch p {
        case .google: URL(string: "https://www.googleapis.com")!
        case .microsoft: URL(string: "https://graph.microsoft.com/v1.0")!
        }
    }

    public var label: String { account.label }

    public func read() async throws -> (data: Data, version: String?)? {
        switch account.provider {
        case .google: try await googleRead()
        case .microsoft: try await graphRead()
        }
    }

    public func write(_ data: Data, expecting: String?) async throws -> String? {
        switch account.provider {
        case .google: try await googleWrite(data, expecting: expecting)
        case .microsoft: try await graphWrite(data, expecting: expecting)
        }
    }

    /// Whether the file is there yet (open it) or not.
    public func fileExists() async throws -> Bool {
        switch account.provider {
        case .google: try await googleFind() != nil
        case .microsoft: try await graphItem() != nil
        }
    }

    /// Who is signed in (right after sign-in, to name the account).
    public static func identity(provider: CloudProvider, tokens: CloudTokens, session: URLSession? = nil, base: URL? = nil) async throws -> CloudIdentity {
        let t = CloudDriveTransport(account: CloudAccount(provider: provider, accountID: "", name: ""), tokens: tokens, session: session, base: base)
        switch provider {
        case .google:
            let j = try await t.json("GET", t.url("drive/v3/about", ["fields": "user(emailAddress,displayName,permissionId)"]))
            let u = j["user"] as? [String: Any] ?? [:]
            guard let id = u["permissionId"] as? String else { throw CloudError.signInFailed("Google didn't say who signed in") }
            return CloudIdentity(accountID: id, name: (u["emailAddress"] ?? u["displayName"]) as? String ?? "Google account")
        case .microsoft:
            let j = try await t.json("GET", t.url("me/drive"))
            let owner = (j["owner"] as? [String: Any])?["user"] as? [String: Any] ?? [:]
            guard let id = j["id"] as? String else { throw CloudError.signInFailed("OneDrive didn't say which drive this is") }
            return CloudIdentity(accountID: id, name: (owner["email"] ?? owner["displayName"]) as? String ?? "Microsoft account")
        }
    }

    // MARK: Google Drive (v3)
    // Drive has no conditional upload: the version is checked just before writing. A change in that
    // short window is the only one that can slip through, and only when two devices save within
    // the same second; the next sync merges it in again.

    struct GoogleFile { var id: String; var version: String? }

    func googleVersion(_ f: [String: Any]) -> String? {
        if let r = f["headRevisionId"] as? String { return "rev:" + r }
        if let m = f["md5Checksum"] as? String { return "md5:" + m + "-" + ((f["modifiedTime"] as? String) ?? "") }
        return nil
    }

    static func driveQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    func googleChild(_ name: String, in parent: String, folder: Bool) async throws -> [String: Any]? {
        var q = "name = \(Self.driveQuote(name)) and \(Self.driveQuote(parent)) in parents and trashed = false"
        q += folder ? " and mimeType = 'application/vnd.google-apps.folder'" : " and mimeType != 'application/vnd.google-apps.folder'"
        let j = try await json("GET", url("drive/v3/files", [
            "q": q, "spaces": "drive", "orderBy": "modifiedTime desc", "pageSize": "10",
            "fields": "files(id,headRevisionId,md5Checksum,modifiedTime)",
        ]))
        return (j["files"] as? [[String: Any]])?.first
    }

    /// The folder the file is in; nil when a folder on the way is missing (unless `create`).
    func googleFolder(create: Bool) async throws -> String? {
        var parent = "root"
        for name in account.segments.dropLast() {
            if let f = try await googleChild(name, in: parent, folder: true), let id = f["id"] as? String {
                parent = id
            } else if create {
                let body = try JSONSerialization.data(withJSONObject: ["name": name, "mimeType": "application/vnd.google-apps.folder", "parents": [parent]])
                let j = try await json("POST", url("drive/v3/files", ["fields": "id"]), body: body, contentType: "application/json")
                guard let id = j["id"] as? String else { throw CloudError.server(200, "no folder id") }
                parent = id
            } else {
                return nil
            }
        }
        return parent
    }

    func googleFind() async throws -> GoogleFile? {
        guard let name = account.segments.last, let folder = try await googleFolder(create: false),
              let f = try await googleChild(name, in: folder, folder: false), let id = f["id"] as? String else { return nil }
        return GoogleFile(id: id, version: googleVersion(f))
    }

    func googleRead() async throws -> (data: Data, version: String?)? {
        guard let f = try await googleFind() else { return nil }
        let (data, r) = try await send("GET", url("drive/v3/files/\(f.id)", ["alt": "media"]))
        if r.statusCode == 404 { return nil }
        try check(r, data)
        return (data, f.version)
    }

    func googleWrite(_ data: Data, expecting: String?) async throws -> String? {
        let fields = "id,headRevisionId,md5Checksum,modifiedTime"
        let now = try await googleFind()
        guard now?.version == expecting, (now == nil) == (expecting == nil) else { throw DataFileSyncError.changedMeanwhile }
        let j: [String: Any]
        if let now {
            j = try await json("PATCH", url("upload/drive/v3/files/\(now.id)", ["uploadType": "media", "fields": fields]),
                               body: data, contentType: "application/octet-stream")
        } else {
            guard let name = account.segments.last, let folder = try await googleFolder(create: true) else { throw CloudError.notFound("place for the file") }
            let boundary = "sw-" + UUID().uuidString
            var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
            body += try JSONSerialization.data(withJSONObject: ["name": name, "parents": [folder]])
            body += Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
            body += data
            body += Data("\r\n--\(boundary)--\r\n".utf8)
            j = try await json("POST", url("upload/drive/v3/files", ["uploadType": "multipart", "fields": fields]),
                               body: body, contentType: "multipart/related; boundary=\(boundary)")
        }
        return googleVersion(j)
    }

    // MARK: OneDrive (Microsoft Graph)
    // Conditional writes: If-Match with the item's eTag; a new file only if there is none.

    /// .../me/drive/root:/SharesWatch/SharesWatch.swdata (+ ":/content").
    func graphPath(_ suffix: String = "") -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=%")
        let p = account.segments.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
        return URL(string: base.absoluteString + "/me/drive/root:/" + p + suffix)!
    }

    func graphItem() async throws -> [String: Any]? {
        let (data, r) = try await send("GET", graphPath())
        if r.statusCode == 404 { return nil }
        try check(r, data)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    func graphRead() async throws -> (data: Data, version: String?)? {
        guard let item = try await graphItem() else { return nil }
        let version = (item["eTag"] as? String).map { "etag:" + $0 }
        // The download address is pre-signed: it is fetched without the token.
        if let link = (item["@microsoft.graph.downloadUrl"] as? String).flatMap(URL.init(string:)), link.scheme == "https" || base.host?.hasSuffix(".test") == true {
            var q = URLRequest(url: link)
            q.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (data, r) = try await session.data(for: q)
                let status = (r as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(status) else { throw CloudError.server(status, "") }
                return (data, version)
            } catch let e as URLError { throw CloudError.network(e.localizedDescription) }
        }
        let (data, r) = try await send("GET", graphPath(":/content"))
        if r.statusCode == 404 { return nil }
        try check(r, data)
        return (data, version)
    }

    func graphWrite(_ data: Data, expecting: String?) async throws -> String? {
        var u = graphPath(":/content")
        var headers = ["Content-Type": "application/octet-stream"]
        if let expecting {
            guard expecting.hasPrefix("etag:") else { throw DataFileSyncError.changedMeanwhile }
            headers["If-Match"] = String(expecting.dropFirst(5))
        } else {
            u = URL(string: u.absoluteString + "?@microsoft.graph.conflictBehavior=fail")!
        }
        var (body, r) = try await send("PUT", u, body: data, headers: headers)
        if expecting == nil, r.statusCode == 404 || r.statusCode == 409 && Self.graphCode(body) != "nameAlreadyExists" {
            // The folders it goes in aren't there yet.
            try await graphMakeFolders()
            (body, r) = try await send("PUT", u, body: data, headers: headers)
        }
        if r.statusCode == 412 || (expecting == nil && r.statusCode == 409) { throw DataFileSyncError.changedMeanwhile }
        if expecting != nil, r.statusCode == 404 { throw DataFileSyncError.changedMeanwhile }
        try check(r, body)
        let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return (j?["eTag"] as? String).map { "etag:" + $0 }
    }

    static func graphCode(_ body: Data) -> String? {
        (((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? [String: Any])?["code"] as? String
    }

    /// Creates the folders on the way to the file where they are missing.
    func graphMakeFolders() async throws {
        var parent = base.absoluteString + "/me/drive/root"
        var done: [String] = []
        for name in account.segments.dropLast() {
            let body = try JSONSerialization.data(withJSONObject: ["name": name, "folder": [String: String](), "@microsoft.graph.conflictBehavior": "fail"])
            let (data, r) = try await send("POST", URL(string: parent + (done.isEmpty ? "" : ":") + "/children")!, body: body,
                                           headers: ["Content-Type": "application/json"])
            if r.statusCode != 409 { try check(r, data) }
            done.append(name)
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=%")
            parent = base.absoluteString + "/me/drive/root:/" + done.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
        }
    }

    // MARK: HTTP

    func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        // "+" is a space in a query: encode it, or Drive reads "a+b" as "a b".
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    /// With the access token; once more with a fresh one when it was refused.
    func send(_ method: String, _ url: URL, body: Data? = nil, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var out = try await sendOnce(method, url, body: body, headers: headers, token: try await tokens.accessToken())
        if out.1.statusCode == 401 {
            out = try await sendOnce(method, url, body: body, headers: headers, token: try await tokens.accessToken(forceRefresh: true))
            if out.1.statusCode == 401 { throw CloudError.signedOut }
        }
        return out
    }

    func sendOnce(_ method: String, _ url: URL, body: Data?, headers: [String: String], token: String) async throws -> (Data, HTTPURLResponse) {
        var q = URLRequest(url: url)
        q.httpMethod = method
        q.httpBody = body
        q.cachePolicy = .reloadIgnoringLocalCacheData
        q.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        for (k, v) in headers { q.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, r) = try await session.data(for: q, delegate: SameOriginRedirects.shared)
            guard let http = r as? HTTPURLResponse else { throw CloudError.network("not an HTTP answer") }
            return (data, http)
        } catch let e as URLError {
            throw CloudError.network(e.localizedDescription)
        }
    }

    func json(_ method: String, _ url: URL, body: Data? = nil, contentType: String? = nil) async throws -> [String: Any] {
        let (data, r) = try await send(method, url, body: body, headers: contentType.map { ["Content-Type": $0] } ?? [:])
        try check(r, data)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func check(_ r: HTTPURLResponse, _ data: Data) throws {
        guard !(200...299).contains(r.statusCode) else { return }
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let e = j?["error"]
        let message = (e as? [String: Any])?["message"] as? String ?? e as? String ?? ""
        throw CloudError.server(r.statusCode, message)
    }
}

extension CloudAccount: Identifiable {
    public var id: String { secretAccount }
}
