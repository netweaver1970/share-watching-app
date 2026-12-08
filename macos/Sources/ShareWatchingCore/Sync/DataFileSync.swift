// SPDX-License-Identifier: Apache-2.0
// Keeping this device's data and the synced data file the same. The app keeps working on its own
// data.json (fast, and offline); syncing reads the file, merges what other devices changed since
// the last sync (SyncMerge, with that last synced version as the common base), and writes the
// result back to both. Where the file lives is a transport: a synced folder, or a WebDAV server.
import CryptoKit
import Foundation

/// Where the data file is read from and written to.
public protocol DataFileTransport: Sendable {
    /// The file and a version tag (changes whenever the file does); nil when there is no file yet.
    func read() async throws -> (data: Data, version: String?)?
    /// Writes only if the file is still at `expecting` (nil: only if there is none); otherwise
    /// throws `DataFileSyncError.changedMeanwhile`. Returns the new version tag.
    func write(_ data: Data, expecting: String?) async throws -> String?
    /// Shown to the user: "Google Drive › Share Watching.swdata", "nextcloud.example.org".
    var label: String { get }
}

public enum DataFileSyncError: Error, Equatable, LocalizedError {
    /// The file exists but this device has no key for it yet: ask for the passphrase.
    case needsPassphrase(DataFileHeader)
    case changedMeanwhile
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .needsPassphrase: "Enter the data file's passphrase to open it on this Mac."
        case .changedMeanwhile: "The data file changed while saving; try again."
        case .unreadable(let why): "The data file can't be read: \(why)"
        }
    }
}

/// What this device remembers about the sync (not synced itself): the file's id and the version
/// last agreed on, which is the base for merging.
public struct DataFileSyncState: Codable, Sendable, Equatable {
    public var fileID: UUID?
    public var lastVersion: String?
    public var lastSynced: Date?
    public var lastConflicts: [String] = []
    public init() {}
}

/// An API key as synced: its value (nil once removed, so the removal reaches other devices too)
/// and when it was last changed. The newest wins.
/// Times are kept as plain seconds (to the fraction): to the second only, two changes in the
/// same second could make the older one win.
public struct SyncedSecret: Codable, Equatable, Sendable {
    public var value: String?
    public var modified: Date
    public init(value: String?, modified: Date) {
        self.value = value
        self.modified = modified
    }

    /// Per key, the newer of the two. On a tie the file's, so two devices settle on one value
    /// (keys saved before full sync existed have no time and tie).
    public static func merge(local: [String: SyncedSecret], remote: [String: SyncedSecret]) -> [String: SyncedSecret] {
        var out = remote
        for (k, l) in local where out[k].map({ l.modified > $0.modified }) ?? true { out[k] = l }
        return out
    }
}

public struct SyncOutcome: Sendable {
    /// The data to use from now on, when it differs from this device's (other devices' changes).
    public var data: Data?
    public var wroteFile: Bool
    /// Places changed on two devices differently; this device's version was kept.
    public var conflicts: [String]
    /// The API keys in the file, when they are synced (nil: they are not).
    public var secrets: [String: SyncedSecret]? = nil
}

public final class DataFileSync: @unchecked Sendable {
    public let transport: any DataFileTransport
    let keys: DataFileKeyStore
    /// The local folder for the state and the merge base (next to data.json).
    let folder: URL
    let lock = NSLock()

    public init(transport: any DataFileTransport, keys: DataFileKeyStore = DataFileKeyStore(), folder: URL) {
        self.transport = transport
        self.keys = keys
        self.folder = folder
    }

    var stateURL: URL { folder.appendingPathComponent("sync-state.json") }
    /// The version of the data last agreed on (plain JSON, like data.json beside it).
    var baseURL: URL { folder.appendingPathComponent("sync-base.json") }

    public var state: DataFileSyncState {
        get { (try? JSONDecoder().decode(DataFileSyncState.self, from: Data(contentsOf: stateURL))) ?? DataFileSyncState() }
        set { try? JSONEncoder().encode(newValue).write(to: stateURL, options: .atomic) }
    }

    /// Starts a new data file from this device's data, encrypted with a new passphrase.
    public func create(from local: Data, passphrase: String) async throws {
        let header = DataFileHeader()
        let key = EncryptedDataFile.key(passphrase: passphrase, header: header)
        let version = try await transport.write(try EncryptedDataFile.seal(local, header: header, key: key), expecting: nil)
        keys.remember(key, for: header.fileID)
        try local.write(to: baseURL, options: .atomic)
        var s = DataFileSyncState()
        s.fileID = header.fileID
        s.lastVersion = version
        s.lastSynced = .now
        state = s
    }

    /// Opens an existing data file on this device with its passphrase (wrong: `.wrongPassphrase`).
    /// The next `sync` merges this device's data into it.
    public func unlock(passphrase: String) async throws {
        guard let file = try await transport.read() else { throw DataFileSyncError.unreadable("there is no data file there") }
        let header = try EncryptedDataFile.header(of: file.data)
        let key = EncryptedDataFile.key(passphrase: passphrase, header: header)
        _ = try EncryptedDataFile.open(file.data, key: key)
        keys.remember(key, for: header.fileID)
        var s = state
        if s.fileID != header.fileID {
            // Another file than before: nothing in common yet.
            s = DataFileSyncState()
            s.fileID = header.fileID
            try? FileManager.default.removeItem(at: baseURL)
        }
        state = s
    }

    /// Changes the passphrase (on this device; other devices ask for the new one). Sync first:
    /// the file's content is kept as it is, only encrypted anew.
    public func changePassphrase(to passphrase: String) async throws {
        guard let file = try await transport.read() else { throw DataFileSyncError.unreadable("there is no data file there") }
        let old = try EncryptedDataFile.header(of: file.data)
        guard let oldKey = keys.key(for: old.fileID) else { throw DataFileSyncError.needsPassphrase(old) }
        let plain = try EncryptedDataFile.open(file.data, key: oldKey)
        let header = DataFileHeader(fileID: UUID())
        let key = EncryptedDataFile.key(passphrase: passphrase, header: header)
        let version = try await transport.write(try EncryptedDataFile.seal(plain, header: header, key: key), expecting: file.version)
        keys.remember(key, for: header.fileID)
        keys.forget(old.fileID)
        var s = state
        s.fileID = header.fileID
        s.lastVersion = version
        state = s
    }

    /// One round: read the file, merge, write what changed. Retries when another device wrote
    /// in between. `secrets`: this device's API keys, sent only when the data says to sync them
    /// (`syncSecrets`, a setting that syncs like any other, so one switch covers every device).
    public func sync(local: Data, secrets: [String: SyncedSecret] = [:]) async throws -> SyncOutcome {
        for _ in 0..<3 {
            do { return try await syncOnce(local: local, secrets: secrets) } catch DataFileSyncError.changedMeanwhile { continue }
        }
        throw DataFileSyncError.changedMeanwhile
    }

    /// The key the API keys are kept under in the file (never in data.json or the merge base).
    public static let secretsKey = "_secrets"
    /// The setting in the data that switches it on.
    public static let secretsFlag = "syncSecrets"

    func syncOnce(local: Data, secrets localSecrets: [String: SyncedSecret]) async throws -> SyncOutcome {
        var s = state
        let base = try? Data(contentsOf: baseURL)
        guard let file = try await transport.read() else {
            throw DataFileSyncError.unreadable("the data file is gone from \(transport.label)")
        }
        let header = try EncryptedDataFile.header(of: file.data)
        guard let key = keys.key(for: header.fileID) else { throw DataFileSyncError.needsPassphrase(header) }
        if s.fileID != header.fileID {
            // Replaced by a file with another id (new passphrase on another device): no common base.
            s.fileID = header.fileID
            s.lastVersion = nil
        }

        let localValue = try JSONDecoder().decode(JSONValue.self, from: local)
        let localPlain = Self.strip(localValue).plain
        let remoteChanged = file.version == nil || file.version != s.lastVersion || base == nil
        // With API keys synced, the file is always read: theirs may be newer than ours.
        let wantSecrets = remoteChanged || Self.flag(localPlain)
        let remoteValue: JSONValue? = wantSecrets ? try JSONDecoder().decode(JSONValue.self, from: EncryptedDataFile.open(file.data, key: key)) : nil
        let remote = remoteValue.map(Self.strip)

        var resultPlain = localPlain
        var conflicts: [String] = []
        if let remote, remoteChanged {
            let r = SyncMerge.merge(base: try base.map { try JSONDecoder().decode(JSONValue.self, from: $0) }, local: localPlain, remote: remote.plain)
            resultPlain = r.merged
            conflicts = r.conflicts
        } else if let remote {
            resultPlain = SyncMerge.merge(base: remote.plain, local: localPlain, remote: remote.plain).merged
        }
        // The keys: when the (merged) setting is on, the newest of each, else none in the file.
        let secretsOn = Self.flag(resultPlain)
        let resultSecrets: [String: SyncedSecret]? = secretsOn ? SyncedSecret.merge(local: localSecrets, remote: remote?.secrets ?? [:]) : nil

        var resultFull = resultPlain
        if let resultSecrets, case .object(var o) = resultFull {
            o[Self.secretsKey] = try JSONDecoder().decode(JSONValue.self, from: Self.encoder.encode(resultSecrets))
            resultFull = .object(o)
        }
        var wrote = false
        var version = file.version
        let localChanged = try base.map { try JSONDecoder().decode(JSONValue.self, from: $0) != localPlain } ?? true
        let fileNeedsWrite = remoteValue.map { $0 != resultFull } ?? localChanged
        if fileNeedsWrite {
            let data = try Self.encoder.encode(resultFull)
            version = try await transport.write(try EncryptedDataFile.seal(data, header: header, key: key), expecting: file.version)
            wrote = true
        }
        let plainData = try Self.encoder.encode(resultPlain)
        try plainData.write(to: baseURL, options: .atomic)
        s.lastVersion = version
        s.lastSynced = .now
        s.lastConflicts = conflicts
        state = s
        return SyncOutcome(data: resultPlain == localPlain ? nil : plainData, wroteFile: wrote, conflicts: conflicts,
                           secrets: resultSecrets)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static func strip(_ v: JSONValue) -> (plain: JSONValue, secrets: [String: SyncedSecret]?) {
        guard case .object(var o) = v, let s = o.removeValue(forKey: secretsKey) else { return (v, nil) }
        let secrets = (try? encoder.encode(s)).flatMap { try? JSONDecoder().decode([String: SyncedSecret].self, from: $0) }
        return (.object(o), secrets)
    }

    static func flag(_ v: JSONValue) -> Bool { v[secretsFlag] == .bool(true) }

    /// The same data, whatever the formatting.
    static func same(_ a: Data, _ b: Data) -> Bool {
        if a == b { return true }
        let d = JSONDecoder()
        guard let x = try? d.decode(JSONValue.self, from: a), let y = try? d.decode(JSONValue.self, from: b) else { return false }
        return x == y
    }
}

/// A data file in a folder on this device: one a sync app keeps in step (Google Drive, OneDrive,
/// Proton Drive, iCloud Drive, Dropbox, Syncthing, a mounted WebDAV share).
public struct FolderTransport: DataFileTransport {
    public let url: URL
    public init(url: URL) { self.url = url }
    public var label: String { url.deletingLastPathComponent().lastPathComponent + " › " + url.lastPathComponent }

    static func version(of url: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let m = a[.modificationDate] as? Date, let size = a[.size] as? Int else { return nil }
        return "\(Int(m.timeIntervalSince1970 * 1000))-\(size)"
    }

    public func read() async throws -> (data: Data, version: String?)? {
        try coordinated(writing: false) { u in
            guard FileManager.default.fileExists(atPath: u.path) else { return nil }
            return (try Data(contentsOf: u), Self.version(of: u))
        }
    }

    public func write(_ data: Data, expecting: String?) async throws -> String? {
        try coordinated(writing: true) { u in
            let now = FileManager.default.fileExists(atPath: u.path) ? Self.version(of: u) : nil
            guard now == expecting else { throw DataFileSyncError.changedMeanwhile }
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: u, options: .atomic)
            return Self.version(of: u)
        }
    }

    /// Through a file coordinator, so a sync app doesn't swap the file mid-read or mid-write.
    func coordinated<T>(writing: Bool, _ body: (URL) throws -> T) throws -> T {
        var coordError: NSError?
        var result: Result<T, Error>?
        let c = NSFileCoordinator()
        if writing {
            c.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in result = Result { try body(u) } }
        } else {
            c.coordinate(readingItemAt: url, options: [], error: &coordError) { u in result = Result { try body(u) } }
        }
        if let coordError { throw coordError }
        return try result!.get()
    }
}
