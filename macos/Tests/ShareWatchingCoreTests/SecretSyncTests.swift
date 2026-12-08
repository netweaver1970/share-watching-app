// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct SecretSyncTests {
    func folder() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("swsecrets-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func encode(_ d: AppData) -> Data { try! JSONEncoder.app.encode(d) }
    func decode(_ d: Data) -> AppData { try! JSONDecoder.app.decode(AppData.self, from: d) }

    struct Device {
        let sync: DataFileSync
        let keys: TrackingSecretStore
        let fileKeys: MemorySecretStore
        let dir: URL
        var data: AppData
    }

    func device(_ shared: URL) -> Device {
        let dir = folder()
        let fileKeys = MemorySecretStore()
        return Device(sync: DataFileSync(transport: FolderTransport(url: shared), keys: DataFileKeyStore(secrets: fileKeys), folder: dir),
                      keys: TrackingSecretStore(MemorySecretStore(), timesFile: dir.appendingPathComponent("secret-times.json")),
                      fileKeys: fileKeys, dir: dir, data: .initial)
    }

    /// One sync round as the app does it.
    func round(_ d: inout Device) async throws -> SyncOutcome {
        let accounts = d.data.syncableSecretAccounts
        let out = try await d.sync.sync(local: encode(d.data), secrets: d.data.syncSecrets ? d.keys.snapshot(accounts) : [:])
        if let m = out.data { d.data = decode(m) }
        if let s = out.secrets { d.keys.apply(s, accounts: d.data.syncableSecretAccounts) }
        return out
    }

    func plainFile(_ shared: URL, _ d: Device) throws -> String {
        let file = try Data(contentsOf: shared)
        let header = try EncryptedDataFile.header(of: file)
        let key = try #require(DataFileKeyStore(secrets: d.fileKeys).key(for: header.fileID))
        return String(decoding: try EncryptedDataFile.open(file, key: key), as: UTF8.self)
    }

    @Test func keysTravelOnlyWhenSwitchedOnNewestWinsAndRemovalsSpread() async throws {
        let shared = folder().appendingPathComponent("SharesWatch.swdata")
        var mac = device(shared), phone = device(shared)
        let acct = LLMKind.anthropic.keyAccount
        #expect(mac.data.syncableSecretAccounts.contains(acct))

        mac.keys.set("key-one", account: acct)
        try await mac.sync.create(from: encode(mac.data), passphrase: "pw")
        try await phone.sync.unlock(passphrase: "pw")
        _ = try await round(&mac)
        _ = try await round(&phone)
        // Off (the default): the key stays on the Mac.
        #expect(phone.keys.get(account: acct) == nil)
        #expect(try !plainFile(shared, mac).contains("key-one"))

        // Switched on at the Mac: the setting and the key reach the phone.
        mac.data.syncSecrets = true
        _ = try await round(&mac)
        #expect(try plainFile(shared, mac).contains("key-one"))
        _ = try await round(&phone)
        #expect(phone.data.syncSecrets)
        #expect(phone.keys.get(account: acct) == "key-one")
        // Never in the plain files beside the data, nor readable in the encrypted file.
        for d in [mac.dir, phone.dir] {
            for f in try FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil) {
                #expect(!String(decoding: try Data(contentsOf: f), as: UTF8.self).contains("key-one"), "\(f.lastPathComponent)")
            }
        }
        #expect(!String(decoding: try Data(contentsOf: shared), as: UTF8.self).contains("key-one"))

        // Settled: nothing written.
        let quiet = try await round(&mac)
        #expect(!quiet.wroteFile)

        // A newer key on the phone replaces the Mac's.
        phone.keys.set("key-two", account: acct)
        _ = try await round(&phone)
        _ = try await round(&mac)
        #expect(mac.keys.get(account: acct) == "key-two")
        let quiet2 = try await round(&phone)
        #expect(!quiet2.wroteFile)

        // Removed on the Mac: removed on the phone.
        mac.keys.set(nil, account: acct)
        _ = try await round(&mac)
        _ = try await round(&phone)
        #expect(phone.keys.get(account: acct) == nil)

        // Switched off on the phone: the keys leave the file; each device keeps its own.
        phone.keys.set("key-three", account: acct)
        _ = try await round(&phone)
        _ = try await round(&mac)
        #expect(mac.keys.get(account: acct) == "key-three")
        phone.data.syncSecrets = false
        let off = try await round(&phone)
        #expect(off.secrets == nil)
        #expect(try !plainFile(shared, phone).contains("key-three"))
        _ = try await round(&mac)
        #expect(!mac.data.syncSecrets)
        #expect(mac.keys.get(account: acct) == "key-three")
    }

    @Test func onlyAllowedAccountsAreTakenOver() {
        let dir = folder()
        let keys = TrackingSecretStore(MemorySecretStore(), timesFile: dir.appendingPathComponent("t.json"))
        let now = Date()
        keys.apply(["broker.x.session": SyncedSecret(value: "token", modified: now),
                    "llm.anthropic": SyncedSecret(value: "k", modified: now)], accounts: ["llm.anthropic"])
        #expect(keys.get(account: "broker.x.session") == nil)
        #expect(keys.get(account: "llm.anthropic") == "k")
        // Times survive a restart; values never go into that file.
        let again = TrackingSecretStore(MemorySecretStore(), timesFile: dir.appendingPathComponent("t.json"))
        #expect(again.snapshot(["llm.anthropic"])["llm.anthropic"] == SyncedSecret(value: nil, modified: now))
    }

    @Test func brokerSessionsAreNotSyncable() {
        var d = AppData.initial
        d.brokers = [BrokerConfiguration(id: "saxo", kind: BrokerRegistry.saxo, name: "Saxo Bank")]
        let accounts = d.syncableSecretAccounts
        #expect(accounts.contains("broker.saxo.token"))
        #expect(!accounts.contains { $0.hasSuffix(".session") || $0.hasSuffix(".session.live") })
    }

    @Test func newestWinsAndTiesGoToTheFile() {
        let t = Date(timeIntervalSinceReferenceDate: 1000)
        let m = SyncedSecret.merge(local: ["a": .init(value: "mine", modified: t), "b": .init(value: "mine", modified: t + 0.001)],
                                   remote: ["a": .init(value: "file", modified: t), "b": .init(value: "file", modified: t), "c": .init(value: nil, modified: t)])
        #expect(m["a"]?.value == "file")
        #expect(m["b"]?.value == "mine")
        #expect(m["c"] == SyncedSecret(value: nil, modified: t))
    }
}
