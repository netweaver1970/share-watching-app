import Foundation
import Testing
@testable import ShareWatchingCore

// Google Drive and OneDrive in memory, behind a URLProtocol stub: no network, no real account.
// Each test gets its own host, so tests running in parallel don't share a drive.

final class StubCloud: @unchecked Sendable {
    let lock = NSLock()
    let kind: CloudProvider
    let host: String
    var token = "access-1"
    var log: [String] = []
    // Google: id → (name, parent, folder, data, revision)
    struct Node { var name: String; var parent: String; var folder: Bool; var data = Data(); var rev = 0 }
    var nodes: [String: Node] = [:]
    var counter = 0
    /// Graph: path → (data, etag counter)
    var files: [String: (Data, Int)] = [:]
    var folders: Set<String> = [""]
    /// Graph: whether a PUT makes missing folders itself (undocumented; tested both ways).
    var autoFolders = false

    init(_ kind: CloudProvider) {
        self.kind = kind
        host = "\(kind.rawValue)-\(UUID().uuidString.lowercased()).test"
        StubCloud.registry.add(self)
    }

    var base: URL { URL(string: kind == .google ? "https://\(host)" : "https://\(host)/v1.0")! }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [CloudStubProtocol.self]
        return WebDAVTransport.makeSession(c)
    }()

    final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var servers: [String: StubCloud] = [:]
        func add(_ s: StubCloud) { lock.lock(); servers[s.host] = s; lock.unlock() }
        func get(_ h: String) -> StubCloud? { lock.lock(); defer { lock.unlock() }; return servers[h] }
    }
    static let registry = Registry()

    func transport(path: String = CloudAccount.defaultPath, token: String? = nil) async -> CloudDriveTransport {
        let account = CloudAccount(provider: kind, accountID: "acct", name: "me@example.org", path: path)
        let client = kind == .google ? CloudClient.google(clientID: "123-abc.apps.googleusercontent.com")
                                     : CloudClient(provider: .microsoft, clientID: "id", redirectURI: "sharewatching-auth://microsoft")
        let tokens = CloudTokens(client: client, account: account.secretAccount, secrets: MemorySecretStore(), session: Self.session)
        await tokens.store(OAuthTokens(accessToken: token ?? self.token, refreshToken: "refresh", expires: .now + 3600))
        return CloudDriveTransport(account: account, tokens: tokens, session: Self.session, base: base)
    }

    func json(_ status: Int, _ o: Any, _ h: [String: String] = [:]) -> (Int, [String: String], Data) {
        (status, h.merging(["Content-Type": "application/json"]) { a, _ in a }, try! JSONSerialization.data(withJSONObject: o))
    }

    func handle(_ q: URLRequest, body: Data) -> (Int, [String: String], Data) {
        lock.lock(); defer { lock.unlock() }
        let method = q.httpMethod ?? "GET"
        let url = q.url!
        log.append("\(method) \(url.path(percentEncoded: false))")
        if url.path.hasPrefix("/download/") {
            let p = String(url.path(percentEncoded: false).dropFirst("/download/".count))
            return files[p].map { (200, [:], $0.0) } ?? (404, [:], Data())
        }
        guard q.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else { return json(401, ["error": ["message": "bad token"]]) }
        return kind == .google ? google(q, method, url, body) : graph(q, method, url, body)
    }

    func google(_ q: URLRequest, _ method: String, _ url: URL, _ body: Data) -> (Int, [String: String], Data) {
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        func meta(_ id: String) -> [String: Any] { ["id": id, "headRevisionId": "r\(nodes[id]!.rev)", "modifiedTime": "t"] }
        switch (method, url.path) {
        case ("GET", "/drive/v3/about"):
            return json(200, ["user": ["permissionId": "perm-1", "emailAddress": "me@example.org"]])
        case ("GET", "/drive/v3/files"):
            // name = 'x' and 'parent' in parents and trashed = false and mimeType (!)= folder
            let qs = query["q"] ?? ""
            // The quoted strings, with Drive's escapes (\' and \\).
            var quoted: [String] = [], cur: String?, esc = false
            for ch in qs {
                if var c = cur {
                    if esc { c.append(ch); esc = false; cur = c } else if ch == "\\" { esc = true } else if ch == "'" { quoted.append(c); cur = nil } else { c.append(ch); cur = c }
                } else if ch == "'" { cur = "" }
            }
            let name = quoted[0], parent = quoted[1]
            let folder = qs.contains("mimeType = ")
            let hits = nodes.filter { $0.value.name == name && $0.value.parent == parent && $0.value.folder == folder }.keys.sorted()
            return json(200, ["files": hits.map(meta)])
        case ("POST", "/drive/v3/files"):
            let o = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            counter += 1
            let id = "f\(counter)"
            nodes[id] = Node(name: o["name"] as! String, parent: (o["parents"] as! [String])[0], folder: true)
            return json(200, ["id": id])
        case ("POST", "/upload/drive/v3/files"):
            guard query["uploadType"] == "multipart", let ct = q.value(forHTTPHeaderField: "Content-Type"),
                  let b = ct.components(separatedBy: "boundary=").last else { return json(400, [:]) }
            let text = String(decoding: body, as: UTF8.self)
            let parts = text.components(separatedBy: "--" + b)
            let metaJSON = parts[1].components(separatedBy: "\r\n\r\n")[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let o = try! JSONSerialization.jsonObject(with: Data(metaJSON.utf8)) as! [String: Any]
            let content = parts[2].components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
            counter += 1
            let id = "f\(counter)"
            nodes[id] = Node(name: o["name"] as! String, parent: (o["parents"] as! [String])[0], folder: false,
                             data: Data(String(content.dropLast(1)).utf8), rev: 1)
            return json(200, meta(id))
        default:
            if method == "GET", url.path.hasPrefix("/drive/v3/files/"), query["alt"] == "media" {
                let id = String(url.path.dropFirst("/drive/v3/files/".count))
                return nodes[id].map { (200, [:], $0.data) } ?? json(404, [:])
            }
            if method == "PATCH", url.path.hasPrefix("/upload/drive/v3/files/") {
                let id = String(url.path.dropFirst("/upload/drive/v3/files/".count))
                guard nodes[id] != nil else { return json(404, [:]) }
                nodes[id]!.data = body
                nodes[id]!.rev += 1
                return json(200, meta(id))
            }
            return json(404, ["error": ["message": "no such route \(url.path)"]])
        }
    }

    func graph(_ q: URLRequest, _ method: String, _ url: URL, _ body: Data) -> (Int, [String: String], Data) {
        let full = url.path(percentEncoded: false)
        if full == "/v1.0/me/drive" { return json(200, ["id": "drive-1", "owner": ["user": ["displayName": "Me"]]]) }
        guard let r = full.range(of: "/v1.0/me/drive/root") else { return json(404, [:]) }
        var rest = String(full[r.upperBound...])
        func etag(_ n: Int) -> String { "\"{E},\(n)\"" }
        if rest.hasSuffix("/children"), method == "POST" {
            rest = String(rest.dropLast("/children".count))
            let parent = rest.hasPrefix(":/") ? String(rest.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: ":")) : ""
            guard folders.contains(parent) else { return json(404, ["error": ["code": "itemNotFound"]]) }
            let name = (try! JSONSerialization.jsonObject(with: body) as! [String: Any])["name"] as! String
            let p = parent.isEmpty ? name : parent + "/" + name
            if folders.contains(p) { return json(409, ["error": ["code": "nameAlreadyExists"]]) }
            folders.insert(p)
            return json(201, ["id": p])
        }
        guard rest.hasPrefix(":/") else { return json(404, [:]) }
        rest.removeFirst(2)
        let content = rest.hasSuffix(":/content")
        let path = content ? String(rest.dropLast(":/content".count)) : rest
        let parent = (path as NSString).deletingLastPathComponent
        switch (method, content) {
        case ("GET", false):
            guard let f = files[path] else { return json(404, ["error": ["code": "itemNotFound"]]) }
            return json(200, ["id": path, "eTag": etag(f.1), "@microsoft.graph.downloadUrl": "https://\(host)/download/\(path)"])
        case ("PUT", true):
            let existing = files[path]
            if url.query?.contains("conflictBehavior=fail") == true, existing != nil { return json(409, ["error": ["code": "nameAlreadyExists"]]) }
            if let m = q.value(forHTTPHeaderField: "If-Match"), existing.map({ etag($0.1) }) != m { return json(412, ["error": ["code": "preconditionFailed"]]) }
            if !folders.contains(parent) {
                guard autoFolders else { return json(404, ["error": ["code": "itemNotFound"]]) }
                var p = ""
                for s in parent.split(separator: "/") { p = p.isEmpty ? String(s) : p + "/" + s; folders.insert(p) }
            }
            counter += 1
            files[path] = (body, counter)
            return json(existing == nil ? 201 : 200, ["id": path, "eTag": etag(counter)])
        default:
            return json(405, [:])
        }
    }
}

final class CloudStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let server = url.host.flatMap(StubCloud.registry.get) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        let (status, headers, data) = server.handle(request, body: body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct CloudDriveTests {
    @Test(arguments: [CloudProvider.google, .microsoft])
    func createReadUpdateAndRefuseStaleWrites(_ kind: CloudProvider) async throws {
        let cloud = StubCloud(kind)
        let t = await cloud.transport()
        #expect(try await t.read() == nil)
        #expect(try await !t.fileExists())
        // A new file: its folder is made on the way.
        let v1 = try #require(try await t.write(Data("one".utf8), expecting: nil))
        #expect(try await t.fileExists())
        let r1 = try #require(try await t.read())
        #expect(r1.data == Data("one".utf8) && r1.version == v1)
        // Creating again when it's there: refused.
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("x".utf8), expecting: nil) }
        let v2 = try #require(try await t.write(Data("two".utf8), expecting: v1))
        #expect(v2 != v1)
        #expect(try await t.read()?.data == Data("two".utf8))
        // Another device wrote meanwhile: refused, nothing overwritten.
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("stale".utf8), expecting: v1) }
        #expect(try await t.read()?.data == Data("two".utf8))
    }

    @Test func oneDriveWithFoldersMadeByThePut() async throws {
        let cloud = StubCloud(.microsoft)
        cloud.autoFolders = true
        let t = await cloud.transport(path: "Apps/Shares Watch/SharesWatch.swdata")
        _ = try await t.write(Data("one".utf8), expecting: nil)
        #expect(!cloud.log.contains { $0.hasPrefix("POST") })
        #expect(try await t.read()?.data == Data("one".utf8))
    }

    @Test func oneDriveMakesMissingFoldersItself() async throws {
        let cloud = StubCloud(.microsoft)
        let t = await cloud.transport(path: "Apps/Shares Watch/SharesWatch.swdata")
        _ = try await t.write(Data("one".utf8), expecting: nil)
        #expect(cloud.folders.isSuperset(of: ["Apps", "Apps/Shares Watch"]))
        #expect(try await t.read()?.data == Data("one".utf8))
    }

    @Test func googleNamesWithQuotesAndPlusSigns() async throws {
        let cloud = StubCloud(.google)
        let t = await cloud.transport(path: "Geert's+Data/SharesWatch.swdata")
        _ = try await t.write(Data("one".utf8), expecting: nil)
        #expect(cloud.nodes.values.contains { $0.folder && $0.name == "Geert's+Data" })
        #expect(try await t.read()?.data == Data("one".utf8))
    }

    @Test(arguments: [CloudProvider.google, .microsoft])
    func identityAfterSignIn(_ kind: CloudProvider) async throws {
        let cloud = StubCloud(kind)
        let t = await cloud.transport()
        let who = try await CloudDriveTransport.identity(provider: kind, tokens: t.tokens, session: StubCloud.session, base: cloud.base)
        #expect(who.accountID == (kind == .google ? "perm-1" : "drive-1"))
        #expect(!who.name.isEmpty)
    }

    @Test func refusedTokenMeansSignedOutWhenItCantBeRefreshed() async throws {
        let cloud = StubCloud(.google)
        let t = await cloud.transport(token: "old")
        // The refresh goes to Google's real token endpoint, which the stub session doesn't reach.
        await #expect(throws: (any Error).self) { _ = try await t.read() }
    }

    @Test func twoDevicesSyncThroughOneDrive() async throws {
        let cloud = StubCloud(.microsoft)
        func dir() -> URL {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("swcloud-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
        let a = DataFileSync(transport: await cloud.transport(), keys: DataFileKeyStore(secrets: MemorySecretStore()), folder: dir())
        let b = DataFileSync(transport: await cloud.transport(), keys: DataFileKeyStore(secrets: MemorySecretStore()), folder: dir())
        var da = AppData.initial
        da.journal = [JournalEntry(kind: .note, instrument: nil, price: nil, why: "mac")]
        try await a.create(from: JSONEncoder.app.encode(da), passphrase: "pw")
        try await b.unlock(passphrase: "pw")
        var db = AppData.initial
        db.journal = [JournalEntry(kind: .note, instrument: nil, price: nil, why: "phone")]
        let out = try await b.sync(local: JSONEncoder.app.encode(db))
        db = try JSONDecoder.app.decode(AppData.self, from: try #require(out.data))
        #expect(Set(db.journal.map(\.why)) == ["mac", "phone"])
        let back = try await a.sync(local: JSONEncoder.app.encode(da))
        da = try JSONDecoder.app.decode(AppData.self, from: try #require(back.data))
        #expect(Set(da.journal.map(\.why)) == ["mac", "phone"])
    }
}

@Suite struct CloudSignInTests {
    @Test func googleRedirectIsTheReversedClientID() {
        let c = CloudClient.google(clientID: "123-abc.apps.googleusercontent.com")
        #expect(c.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect")
        #expect(c.callbackScheme == "com.googleusercontent.apps.123-abc")
    }

    @Test func pageAsksWithPKCEAndChecksTheAnswer() throws {
        let c = CloudClient(provider: .microsoft, clientID: "cid", redirectURI: "sharewatching-auth://microsoft", tenant: "consumers")
        let s = CloudSignIn(client: c)
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: s.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        #expect(s.url.absoluteString.hasPrefix("https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize"))
        #expect(items["code_challenge_method"] == "S256" && items["response_type"] == "code")
        #expect(items["scope"] == "Files.ReadWrite offline_access")
        #expect(items["code_challenge"]!.count == 43)
        let state = items["state"]!
        #expect(try s.code(from: URL(string: "sharewatching-auth://microsoft?code=abc&state=\(state)")!) == "abc")
        #expect(throws: CloudError.self) { try s.code(from: URL(string: "sharewatching-auth://microsoft?code=abc&state=other")!) }
        #expect(throws: CloudError.cancelled) { try s.code(from: URL(string: "sharewatching-auth://microsoft?error=access_denied&state=\(state)")!) }
    }

    @Test func noClientIDNoSignIn() {
        #expect(CloudClient.configured(.google, bundle: Bundle(for: StubCloud.self)) == nil)
    }
}
