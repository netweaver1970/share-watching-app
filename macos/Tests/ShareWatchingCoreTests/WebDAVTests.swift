import Foundation
import Testing
@testable import ShareWatchingCore

// A WebDAV server in memory, reached through a URLProtocol stub: no network. Each test gets its
// own host name, so tests running in parallel don't share a server.

final class StubDAV: @unchecked Sendable {
    struct File { var data: Data; var etag: Int; var modified: Int }
    let lock = NSLock()
    var files: [String: File] = [:]
    var collections: Set<String> = ["/dav"]
    var withETags = true
    let user = "me", password = "test-password"
    var log: [String] = []
    var counter = 0
    var clock = 1_700_000_000
    let host = "dav-\(UUID().uuidString.lowercased()).test"

    init(withETags: Bool = true) {
        self.withETags = withETags
        StubDAV.registry.add(self)
    }

    var server: URL { URL(string: "https://\(host)/dav/")! }

    func account(_ path: String = WebDAVAccount.defaultPath) -> WebDAVAccount {
        WebDAVAccount(server: server, path: path, username: user)
    }

    /// A transport signed in with `password` (from an in-memory store, never the Keychain).
    func transport(_ path: String = WebDAVAccount.defaultPath, password: String? = nil) -> WebDAVTransport {
        let a = account(path)
        let s = MemorySecretStore()
        s.set(password ?? self.password, account: a.secretAccount)
        return WebDAVTransport(account: a, secrets: s, session: StubDAV.session)
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return WebDAVTransport.makeSession(c)
    }()

    final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var servers: [String: StubDAV] = [:]
        func add(_ s: StubDAV) { lock.lock(); servers[s.host] = s; lock.unlock() }
        func get(_ host: String) -> StubDAV? { lock.lock(); defer { lock.unlock() }; return servers[host] }
    }
    static let registry = Registry()

    static func date(_ t: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
    }

    func handle(_ q: URLRequest, body: Data) -> (Int, [String: String], Data) {
        lock.lock(); defer { lock.unlock() }
        let method = q.httpMethod ?? "GET"
        var path = q.url!.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        log.append("\(method) \(path)")
        let auth = "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        guard q.value(forHTTPHeaderField: "Authorization") == auth else { return (401, ["WWW-Authenticate": "Basic realm=\"dav\""], Data()) }
        let parent = (path as NSString).deletingLastPathComponent
        func tag(_ f: File) -> String { "\"\(f.etag)\"" }

        switch method {
        case "GET":
            guard let f = files[path] else { return (404, [:], Data()) }
            var h = ["Last-Modified": Self.date(f.modified)]
            if withETags { h["ETag"] = tag(f) }
            return (200, h, f.data)
        case "PUT":
            guard collections.contains(parent) else { return (409, [:], Data()) }
            let existing = files[path]
            if q.value(forHTTPHeaderField: "If-None-Match") == "*", existing != nil { return (412, [:], Data()) }
            if let m = q.value(forHTTPHeaderField: "If-Match"), existing.map(tag) != m { return (412, [:], Data()) }
            counter += 1
            clock += 1
            let f = File(data: body, etag: counter, modified: clock)
            files[path] = f
            return (existing == nil ? 201 : 204, withETags ? ["ETag": tag(f)] : [:], Data())
        case "MKCOL":
            if collections.contains(path) || files[path] != nil { return (405, [:], Data()) }
            guard collections.contains(parent) else { return (409, [:], Data()) }
            collections.insert(path)
            return (201, [:], Data())
        case "PROPFIND":
            guard q.value(forHTTPHeaderField: "Depth") == "0" else { return (400, [:], Data()) }
            if collections.contains(path) {
                return (207, [:], Data(Self.multistatus(href: path + "/", props: "<d:resourcetype><d:collection/></d:resourcetype>", missing: "").utf8))
            }
            guard let f = files[path] else { return (404, [:], Data()) }
            let props = (withETags ? "<d:getetag>\(tag(f))</d:getetag>" : "")
                + "<d:getlastmodified>\(Self.date(f.modified))</d:getlastmodified><d:getcontentlength>\(f.data.count)</d:getcontentlength><d:resourcetype/>"
            return (207, [:], Data(Self.multistatus(href: path, props: props, missing: withETags ? "" : "<d:getetag/>").utf8))
        default:
            return (405, [:], Data())
        }
    }

    static func multistatus(href: String, props: String, missing: String) -> String {
        """
        <?xml version="1.0"?>
        <d:multistatus xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">
         <d:response><d:href>\(href)</d:href>
          <d:propstat><d:prop>\(props)</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          \(missing.isEmpty ? "" : "<d:propstat><d:prop>\(missing)</d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>")
         </d:response>
        </d:multistatus>
        """
    }
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let server = url.host.flatMap(StubDAV.registry.get) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            while s.hasBytesAvailable {
                let n = s.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
            s.close()
        }
        let (status, headers, data) = server.handle(request, body: body)
        let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct WebDAVTransportTests {
    @Test func getPutETagRoundTrip() async throws {
        let dav = StubDAV()
        let t = dav.transport()
        #expect(try await t.read() == nil)
        let v1 = try #require(try await t.write(Data("one".utf8), expecting: nil))
        #expect(v1 == "etag:\"1\"")
        let r1 = try #require(try await t.read())
        #expect(r1.data == Data("one".utf8) && r1.version == v1)
        let v2 = try await t.write(Data("two".utf8), expecting: v1)
        let r2 = try #require(try await t.read())
        #expect(r2.data == Data("two".utf8) && r2.version == v2 && v2 != v1)
        #expect(dav.log.contains("PUT /dav/SharesWatch.swdata"))
    }

    @Test func preconditionFailedIsChangedMeanwhile() async throws {
        let t = StubDAV().transport()
        let v1 = try await t.write(Data("a".utf8), expecting: nil)
        _ = try await t.write(Data("b".utf8), expecting: v1)
        // Someone else wrote since v1; and a new file where one already is.
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("c".utf8), expecting: v1) }
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("c".utf8), expecting: nil) }
    }

    @Test func unauthorizedAndMissingPassword() async throws {
        let dav = StubDAV()
        await #expect(throws: WebDAVError.unauthorized) { _ = try await dav.transport(password: "wrong").read() }
        await #expect(throws: WebDAVError.unauthorized) { _ = try await dav.transport(password: "wrong").testConnection() }
        let none = WebDAVTransport(account: dav.account(), secrets: MemorySecretStore(), session: StubDAV.session)
        await #expect(throws: WebDAVError.noPassword) { _ = try await none.read() }
        #expect(WebDAVError.unauthorized.errorDescription?.isEmpty == false)
    }

    @Test func withoutETagsTheDateAndSizeAreCheckedFirst() async throws {
        let dav = StubDAV(withETags: false)
        let t = dav.transport()
        let v1 = try #require(try await t.write(Data("one".utf8), expecting: nil))
        #expect(v1.hasPrefix("lm:"))
        #expect(try await t.read()?.version == v1)
        let v2 = try await t.write(Data("two!".utf8), expecting: v1)
        #expect(v2 != v1)
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("x".utf8), expecting: v1) }
        // The check is a PROPFIND before the PUT; the refused write sent no PUT.
        #expect(dav.log.last == "PROPFIND /dav/SharesWatch.swdata")
    }

    @Test func missingFoldersAreMade() async throws {
        let dav = StubDAV()
        let t = dav.transport("Apps/Share Watching/data.swdata")
        _ = try await t.write(Data("x".utf8), expecting: nil)
        #expect(dav.log.contains("MKCOL /dav/Apps") && dav.log.contains("MKCOL /dav/Apps/Share Watching"))
        #expect(try await t.read()?.data == Data("x".utf8))
    }

    @Test func connectionTest() async throws {
        let dav = StubDAV()
        let t = dav.transport()
        #expect(try await t.testConnection() == WebDAVCheck(fileExists: false))
        _ = try await t.write(Data("x".utf8), expecting: nil)
        #expect(try await t.testConnection() == WebDAVCheck(fileExists: true))
        let elsewhere = WebDAVAccount(server: URL(string: "https://\(dav.host)/nope/")!, username: dav.user)
        let s = MemorySecretStore()
        s.set(dav.password, account: elsewhere.secretAccount)
        await #expect(throws: WebDAVError.notFound) {
            _ = try await WebDAVTransport(account: elsewhere, secrets: s, session: StubDAV.session).testConnection()
        }
    }

    @Test func nextcloudStyleMultistatus() {
        let xml = """
        <?xml version="1.0"?>
        <d:multistatus xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">
          <d:response>
            <d:href>/remote.php/dav/files/me/Share%20Watching.swdata</d:href>
            <d:propstat>
              <d:prop>
                <d:getlastmodified>Tue, 08 Dec 2026 10:00:00 GMT</d:getlastmodified>
                <d:getcontentlength>1234</d:getcontentlength>
                <d:resourcetype/>
                <d:getetag>&quot;8d1e0f2c3b4a5&quot;</d:getetag>
                <oc:fileid>42</oc:fileid>
                <oc:getetag>not-this-one</oc:getetag>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
            <d:propstat>
              <d:prop><nc:has-preview/><d:quota-used-bytes/></d:prop>
              <d:status>HTTP/1.1 404 Not Found</d:status>
            </d:propstat>
          </d:response>
          <D:response xmlns:D="DAV:">
            <D:href>/remote.php/dav/files/me/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype><D:getetag>"abc"</D:getetag></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
          </D:response>
          <response xmlns="DAV:">
            <href>/gone</href>
            <propstat><prop><getetag>"no"</getetag></prop><status>HTTP/1.1 404 Not Found</status></propstat>
          </response>
        </d:multistatus>
        """
        let r = WebDAVMultistatus.parse(Data(xml.utf8))
        #expect(r.count == 3)
        #expect(r[0] == WebDAVResource(href: "/remote.php/dav/files/me/Share%20Watching.swdata", etag: "\"8d1e0f2c3b4a5\"",
                                       lastModified: "Tue, 08 Dec 2026 10:00:00 GMT", contentLength: 1234, isCollection: false))
        #expect(r[1].isCollection && r[1].etag == "\"abc\"")
        #expect(r[2].etag == nil)
        #expect(WebDAVTransport.version(of: r[0]) == "etag:\"8d1e0f2c3b4a5\"")
        // Weak ETags can't be used with If-Match: the date and size are used instead.
        #expect(WebDAVTransport.version(etag: "W/\"x\"", lastModified: "Tue, 08 Dec 2026 10:00:00 GMT", length: 5) == "lm:1796724000-5")
    }

    @Test func accountsRequireHTTPSAndKeepPasswordsApart() throws {
        #expect(throws: WebDAVError.insecureURL) { try WebDAVAccount(server: "http://cloud.example.org/dav/", path: "", username: "a") }
        #expect(throws: WebDAVError.invalidURL) { try WebDAVAccount(server: "https://cloud.example.org/", path: "../x", username: "a") }
        _ = try WebDAVAccount(server: "http://localhost:8080/", path: "", username: "a")
        _ = try WebDAVAccount(server: "http://127.0.0.1:8080/", path: "", username: "a")
        let a = try WebDAVAccount(server: "cloud.example.org/remote.php/dav/files/a", path: " ", username: "a")
        #expect(a.server.scheme == "https" && a.path == WebDAVAccount.defaultPath)
        #expect(a.fileURL.absoluteString == "https://cloud.example.org/remote.php/dav/files/a/SharesWatch.swdata")
        let spaced = try WebDAVAccount(server: "cloud.example.org/dav", path: "My Data/Shares Watch.swdata", username: "a")
        #expect(spaced.fileURL.absoluteString == "https://cloud.example.org/dav/My%20Data/Shares%20Watch.swdata")
        let b = try WebDAVAccount(server: "https://cloud.example.org/remote.php/dav/files/a/", path: "x.swdata", username: "b")
        #expect(a.secretAccount != b.secretAccount)
        #expect(a.secretAccount == "a@cloud.example.org/remote.php/dav/files/a/")
        #expect(b.label == "cloud.example.org › x.swdata")
    }

    @Test func locationIsRememberedAndOldPlainPathIsRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swloc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(DataFileLocation.load(from: dir) == nil)
        try "/tmp/x/Share Watching.swdata\n".write(to: dir.appendingPathComponent("sync-location.txt"), atomically: true, encoding: .utf8)
        #expect(DataFileLocation.load(from: dir) == .folder(URL(fileURLWithPath: "/tmp/x/Share Watching.swdata")))
        let w = DataFileLocation.webdav(WebDAVAccount(server: URL(string: "https://cloud.example.org/dav/")!, username: "me"))
        try DataFileLocation.save(w, in: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("sync-location.txt").path))
        #expect(DataFileLocation.load(from: dir) == w)
        let stored = try String(contentsOf: dir.appendingPathComponent("sync-location.json"), encoding: .utf8)
        #expect(stored.contains("\"kind\" : \"webdav\"") && !stored.contains("password"))
        try DataFileLocation.save(nil, in: dir)
        #expect(DataFileLocation.load(from: dir) == nil)
    }
}

@Suite struct WebDAVSyncTests {
    func dir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("swsync-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @Test(arguments: [true, false]) func twoDevicesThroughAWebDAVServer(etags: Bool) async throws {
        let dav = StubDAV(withETags: etags)
        let path = "Share Watching/Share Watching.swdata"
        let mac = DataFileSync(transport: dav.transport(path), keys: DataFileKeyStore(secrets: MemorySecretStore()), folder: dir())
        let phone = DataFileSync(transport: dav.transport(path), keys: DataFileKeyStore(secrets: MemorySecretStore()), folder: dir())
        let enc = { (x: AppData) in try! JSONEncoder.app.encode(x) }
        let dec = { (x: Data) in try! JSONDecoder.app.decode(AppData.self, from: x) }

        var macData = AppData.initial
        macData.journal = [JournalEntry(kind: .note, instrument: nil, price: nil, why: "mac 1")]
        try await mac.create(from: enc(macData), passphrase: "a long passphrase")
        #expect(dav.files.values.first.map { $0.data.range(of: Data("mac 1".utf8)) == nil } == true)   // encrypted on the server

        var phoneData = AppData.initial
        try await phone.unlock(passphrase: "a long passphrase")
        phoneData = dec(try #require(try await phone.sync(local: enc(phoneData)).data))
        #expect(phoneData.journal.map(\.why) == ["mac 1"])

        phoneData.journal.insert(JournalEntry(kind: .note, instrument: nil, price: nil, why: "phone"), at: 0)
        _ = try await phone.sync(local: enc(phoneData))
        macData.journal.insert(JournalEntry(kind: .note, instrument: nil, price: nil, why: "mac 2"), at: 0)
        macData = dec(try #require(try await mac.sync(local: enc(macData)).data))
        #expect(Set(macData.journal.map(\.why)) == ["mac 1", "mac 2", "phone"])
        phoneData = dec(try #require(try await phone.sync(local: enc(phoneData)).data))
        #expect(Set(phoneData.journal.map(\.why)) == Set(macData.journal.map(\.why)))

        let quiet = try await phone.sync(local: enc(phoneData))
        #expect(!quiet.wroteFile && quiet.data == nil)
    }
}
