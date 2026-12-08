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

public struct SyncOutcome: Sendable {
    /// The data to use from now on, when it differs from this device's (other devices' changes).
    public var data: Data?
    public var wroteFile: Bool
    /// Places changed on two devices differently; this device's version was kept.
    public var conflicts: [String]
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
    /// in between.
    public func sync(local: Data) async throws -> SyncOutcome {
        for _ in 0..<3 {
            do { return try await syncOnce(local: local) } catch DataFileSyncError.changedMeanwhile { continue }
        }
        throw DataFileSyncError.changedMeanwhile
    }

    func syncOnce(local: Data) async throws -> SyncOutcome {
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

        let remoteChanged = file.version == nil || file.version != s.lastVersion || base == nil
        let remote: Data? = remoteChanged ? try EncryptedDataFile.open(file.data, key: key) : nil
        let localChanged = base.map { !Self.same($0, local) } ?? true

        var result = local
        var conflicts: [String] = []
        if let remote {
            let m = try SyncMerge.merge(base: base, local: local, remote: remote)
            result = m.data
            conflicts = m.conflicts
        }
        var wrote = false
        var version = file.version
        let fileNeedsWrite = localChanged || (remote.map { !Self.same($0, result) } ?? false)
        if fileNeedsWrite {
            version = try await transport.write(try EncryptedDataFile.seal(result, header: header, key: key), expecting: file.version)
            wrote = true
        }
        try result.write(to: baseURL, options: .atomic)
        s.lastVersion = version
        s.lastSynced = .now
        s.lastConflicts = conflicts
        state = s
        return SyncOutcome(data: Self.same(result, local) ? nil : result, wroteFile: wrote, conflicts: conflicts)
    }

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
