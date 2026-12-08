import CryptoKit
import Foundation
import Testing
@testable import ShareWatchingCore

private func json(_ s: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

@Suite struct SyncMergeTests {
    @Test func changesOnEachSideAreBothKept() {
        let base = json(#"{"a":1,"b":"x","list":[{"id":"1","v":1},{"id":"2","v":2}]}"#)
        let local = json(#"{"a":2,"b":"x","list":[{"id":"1","v":1},{"id":"2","v":2},{"id":"3","v":3}]}"#)
        let remote = json(#"{"a":1,"b":"y","list":[{"id":"1","v":10},{"id":"2","v":2}]}"#)
        let r = SyncMerge.merge(base: base, local: local, remote: remote)
        #expect(r.merged == json(#"{"a":2,"b":"y","list":[{"id":"1","v":10},{"id":"2","v":2},{"id":"3","v":3}]}"#))
        #expect(r.conflicts.isEmpty)
    }

    @Test func deletionsComeThroughUnlessChangedOnTheOtherSide() {
        let base = json(#"{"list":[{"id":"1","v":1},{"id":"2","v":2}],"d":{"k":1,"m":2}}"#)
        let local = json(#"{"list":[{"id":"2","v":2}],"d":{"k":1,"m":2}}"#)          // 1 deleted here
        let remote = json(#"{"list":[{"id":"1","v":1},{"id":"2","v":5}],"d":{"k":1}}"#) // 2 changed, m deleted there
        let r = SyncMerge.merge(base: base, local: local, remote: remote)
        #expect(r.merged == json(#"{"list":[{"id":"2","v":5}],"d":{"k":1}}"#))
        // Deleted here but changed there: kept, and said.
        let remote2 = json(#"{"list":[{"id":"1","v":9},{"id":"2","v":2}],"d":{"k":1,"m":2}}"#)
        let r2 = SyncMerge.merge(base: base, local: local, remote: remote2)
        #expect(r2.merged["list"] == json(#"[{"id":"1","v":9},{"id":"2","v":2}]"#))
        #expect(r2.conflicts == ["list[id:1]"])
    }

    @Test func bothChangedKeepsThisSideAndCountsIt() {
        let base = json(#"{"name":"a"}"#)
        let r = SyncMerge.merge(base: base, local: json(#"{"name":"b"}"#), remote: json(#"{"name":"c"}"#))
        #expect(r.merged == json(#"{"name":"b"}"#))
        #expect(r.conflicts == ["name"])
    }

    @Test func withoutBaseListsAreJoined() {
        // A second device joining: nothing in common yet, nothing is lost.
        let r = SyncMerge.merge(base: nil, local: json(#"{"t":[{"id":"a"}],"tags":["x"]}"#),
                                remote: json(#"{"t":[{"id":"b"}],"tags":["y"]}"#))
        #expect(r.merged == json(#"{"t":[{"id":"b"},{"id":"a"}],"tags":["y","x"]}"#))
    }

    @Test func joiningDoesNotDoubleWhatBothSidesHaveUnderOtherIDs() {
        let r = SyncMerge.merge(base: nil, local: json(#"{"w":[{"id":"L","name":"Watchlist","items":[]},{"id":"L2","name":"Mine","items":[]}]}"#),
                                remote: json(#"{"w":[{"id":"R","name":"Watchlist","items":[]}]}"#))
        #expect(r.merged == json(#"{"w":[{"id":"R","name":"Watchlist","items":[]},{"id":"L2","name":"Mine","items":[]}]}"#))
        // With a common base, a copy is a deliberate new item and stays.
        let base = json(#"{"w":[{"id":"R","name":"Watchlist","items":[]}]}"#)
        let r2 = SyncMerge.merge(base: base, local: json(#"{"w":[{"id":"R","name":"Watchlist","items":[]},{"id":"C","name":"Watchlist","items":[]}]}"#),
                                 remote: base)
        #expect(r2.merged["w"] == json(#"[{"id":"R","name":"Watchlist","items":[]},{"id":"C","name":"Watchlist","items":[]}]"#))
    }

    @Test func watchItemsAreKnownByTheirInstrument() {
        let i = { (s: String) in #"{"instrument":{"providerID":"saxo","symbol":"\#(s)"}}"# }
        let base = json("[\(i("A"))]")
        let r = SyncMerge.merge(base: base, local: json("[\(i("A")),\(i("B"))]"), remote: json("[\(i("C")),\(i("A"))]"))
        #expect(r.merged == json("[\(i("C")),\(i("A")),\(i("B"))]"))
    }

    @Test func deviceFieldsStayThisDevices() {
        let base = json(#"{"chartWindows":["a"],"x":1}"#)
        let r = SyncMerge.merge(base: base, local: json(#"{"chartWindows":["a"],"x":1}"#), remote: json(#"{"chartWindows":["b"],"x":2}"#))
        #expect(r.merged == json(#"{"chartWindows":["a"],"x":2}"#))
    }

    @Test func wholeAppDataSurvivesAMerge() throws {
        var a = AppData.initial
        a.journal = [JournalEntry(kind: .note, instrument: nil, price: nil, why: "base")]
        let base = try JSONEncoder.app.encode(a)
        var l = a; l.journal.insert(JournalEntry(kind: .buy, instrument: nil, price: 1, why: "here"), at: 0)
        var r = a; r.baseCurrency = "USD"; r.transactions = []
        let m = try SyncMerge.merge(base: base, local: JSONEncoder.app.encode(l), remote: JSONEncoder.app.encode(r))
        let out = try JSONDecoder.app.decode(AppData.self, from: m.data)
        #expect(out.journal.map(\.why) == ["here", "base"])
        #expect(out.baseCurrency == "USD")
        #expect(m.conflicts.isEmpty)
    }
}

@Suite struct EncryptedDataFileTests {
    let header = DataFileHeader(iterations: 100_000)

    @Test func roundTripAndWrongPassphrase() throws {
        let plain = Data(#"{"hello":"world"}"#.utf8)
        let key = EncryptedDataFile.key(passphrase: "correct horse", header: header)
        let file = try EncryptedDataFile.seal(plain, header: header, key: key)
        #expect(file.range(of: Data("hello".utf8)) == nil)
        #expect(try EncryptedDataFile.open(file, key: EncryptedDataFile.key(passphrase: "correct horse", header: try EncryptedDataFile.header(of: file))) == plain)
        #expect(throws: DataFileError.wrongPassphrase) {
            try EncryptedDataFile.open(file, key: EncryptedDataFile.key(passphrase: "wrong", header: header))
        }
    }

    @Test func tamperedHeaderOrBodyIsRefused() throws {
        let key = EncryptedDataFile.key(passphrase: "p", header: header)
        var file = try EncryptedDataFile.seal(Data("x".utf8), header: header, key: key)
        file[file.count - 1] ^= 1
        #expect(throws: DataFileError.self) { try EncryptedDataFile.open(file, key: key) }
        #expect(throws: DataFileError.notADataFile) { try EncryptedDataFile.open(Data("{}".utf8), key: key) }
    }

    @Test func onlyQuantumSafeSymmetricChoices() throws {
        // 256-bit keys and salt, named in the header; nothing weaker is opened.
        #expect(EncryptedDataFile.key(passphrase: "p", header: header).bitCount == 256)
        #expect(header.salt.count == 32)
        let key = EncryptedDataFile.key(passphrase: "p", header: header)
        let file = try EncryptedDataFile.seal(Data("x".utf8), header: header, key: key)
        let h = try EncryptedDataFile.header(of: file)
        #expect(h.cipher == "ChaCha20-Poly1305-256" && h.kdf == "PBKDF2-SHA256")
        for weaker in [{ (h: inout DataFileHeader) in h.cipher = "AES-128-GCM" }, { $0.iterations = 1_000 }, { $0.salt = Data([1, 2, 3]) }] {
            var w = header
            weaker(&w)
            let f = try EncryptedDataFile.seal(Data("x".utf8), header: w, key: key)
            #expect(throws: DataFileError.self) { try EncryptedDataFile.open(f, key: key) }
        }
    }

    @Test func keyIsDeterministicPerSalt() {
        let a = EncryptedDataFile.key(passphrase: "p", header: header)
        let b = EncryptedDataFile.key(passphrase: "p", header: header)
        let c = EncryptedDataFile.key(passphrase: "p", header: DataFileHeader(iterations: 100_000))
        #expect(a == b)
        #expect(a != c)
    }
}

final class MemorySecrets: SecretStore, @unchecked Sendable {
    var values: [String: String] = [:]
    func get(account: String) -> String? { values[account] }
    @discardableResult func set(_ value: String?, account: String) -> Bool { values[account] = value?.isEmpty == false ? value : nil; return true }
}

@Suite struct DataFileSyncTests {
    func folder() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("swsync-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func encode(_ d: AppData) -> Data { try! JSONEncoder.app.encode(d) }
    func decode(_ d: Data) -> AppData { try! JSONDecoder.app.decode(AppData.self, from: d) }

    @Test func twoDevicesMergeThroughAFolder() async throws {
        let shared = folder().appendingPathComponent("Share Watching.swdata")
        let mac = DataFileSync(transport: FolderTransport(url: shared), keys: DataFileKeyStore(secrets: MemorySecrets()), folder: folder())
        let phone = DataFileSync(transport: FolderTransport(url: shared), keys: DataFileKeyStore(secrets: MemorySecrets()), folder: folder())

        var macData = AppData.initial
        macData.journal = [JournalEntry(kind: .note, instrument: nil, price: nil, why: "mac 1")]
        try await mac.create(from: encode(macData), passphrase: "pw")

        // The phone has its own data, needs the passphrase, then gets the Mac's entries added.
        var phoneData = AppData.initial
        phoneData.baseCurrency = "USD"
        await #expect(throws: DataFileSyncError.self) { _ = try await phone.sync(local: encode(phoneData)) }
        await #expect(throws: DataFileError.wrongPassphrase) { try await phone.unlock(passphrase: "nope") }
        try await phone.unlock(passphrase: "pw")
        let p1 = try await phone.sync(local: encode(phoneData))
        phoneData = decode(try #require(p1.data))
        #expect(phoneData.journal.map(\.why) == ["mac 1"])
        #expect(phoneData.watchlists.count == 1)   // both started with a starter watchlist: one, not two

        // Each adds one; both end with both.
        phoneData.journal.insert(JournalEntry(kind: .note, instrument: nil, price: nil, why: "phone"), at: 0)
        _ = try await phone.sync(local: encode(phoneData))
        macData.journal.insert(JournalEntry(kind: .note, instrument: nil, price: nil, why: "mac 2"), at: 0)
        let m2 = try await mac.sync(local: encode(macData))
        macData = decode(try #require(m2.data))
        #expect(Set(macData.journal.map(\.why)) == ["mac 1", "mac 2", "phone"])
        let p2 = try await phone.sync(local: encode(phoneData))
        phoneData = decode(try #require(p2.data))
        #expect(Set(phoneData.journal.map(\.why)) == Set(macData.journal.map(\.why)))

        // Nothing new: nothing written.
        let quiet = try await phone.sync(local: encode(phoneData))
        #expect(!quiet.wroteFile && quiet.data == nil)
    }

    @Test func writeRefusesWhenTheFileChangedMeanwhile() async throws {
        let t = FolderTransport(url: folder().appendingPathComponent("f.swdata"))
        let v1 = try await t.write(Data("a".utf8), expecting: nil)
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("b".utf8), expecting: nil) }
        try await Task.sleep(nanoseconds: 5_000_000)
        _ = try await t.write(Data("bb".utf8), expecting: v1)
        await #expect(throws: DataFileSyncError.changedMeanwhile) { _ = try await t.write(Data("c".utf8), expecting: v1) }
    }
}

@Suite struct PassphraseChangeTests {
    @Test func otherDevicesNeedTheNewPassphraseAndLoseNothing() async throws {
        let dir = { () -> URL in
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("swsync-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
        }
        let shared = dir().appendingPathComponent("d.swdata")
        let a = DataFileSync(transport: FolderTransport(url: shared), keys: DataFileKeyStore(secrets: MemorySecrets()), folder: dir())
        let b = DataFileSync(transport: FolderTransport(url: shared), keys: DataFileKeyStore(secrets: MemorySecrets()), folder: dir())
        var d = AppData.initial
        d.journal = [JournalEntry(kind: .note, instrument: nil, price: nil, why: "one")]
        let enc = { (x: AppData) in try! JSONEncoder.app.encode(x) }
        try await a.create(from: enc(d), passphrase: "old pass")
        try await b.unlock(passphrase: "old pass")
        _ = try await b.sync(local: enc(AppData.initial))
        try await a.changePassphrase(to: "new pass")
        _ = try await a.sync(local: enc(d))
        await #expect(throws: DataFileSyncError.self) { _ = try await b.sync(local: enc(d)) }
        await #expect(throws: DataFileError.wrongPassphrase) { try await b.unlock(passphrase: "old pass") }
        try await b.unlock(passphrase: "new pass")
        let out = try await b.sync(local: enc(d))
        #expect(out.conflicts.isEmpty)
        let file = try #require(try await FolderTransport(url: shared).read())
        let key = EncryptedDataFile.key(passphrase: "new pass", header: try EncryptedDataFile.header(of: file.data))
        let back = try JSONDecoder.app.decode(AppData.self, from: EncryptedDataFile.open(file.data, key: key))
        #expect(back.journal.map(\.why) == ["one"])
    }
}
