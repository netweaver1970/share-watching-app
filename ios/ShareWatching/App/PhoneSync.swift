// SPDX-License-Identifier: Apache-2.0
// Sync on iPhone and iPad: the same encrypted data file the Mac keeps in a folder a sync app
// shares (Google Drive, OneDrive, Proton Drive, iCloud Drive, Dropbox), picked once in the Files
// picker and remembered with a bookmark. Mirrors the Mac's DataSyncController: the app works on
// its own data.json and merges the file at launch, when it comes to the front, a few seconds
// after a change, on pull-to-refresh and every two minutes while open.
import Foundation
import Observation
import ShareWatchingCore

/// Where the data file is. New kinds (a WebDAV server) are added as cases here, with their
/// transport in `PhoneSync.transport(for:)`.
enum SyncLocation: Codable, Equatable, Sendable {
    /// A file picked in the Files app; the bookmark gets access to it again after a relaunch.
    case file(bookmark: Data, name: String)
    /// In Google Drive or OneDrive, through the account signed in here (no Files app needed).
    case cloud(CloudAccount)

    var label: String {
        switch self {
        case .file(_, let name): name
        case .cloud(let a): a.label
        }
    }
}

/// Where cloud sign-ins keep their refresh tokens: this device's Keychain.
let cloudKeychain = KeychainStore(service: CloudTokens.keychainService)

/// A cloud account this build has no registration for (no client ID): every call says so.
struct UnconfiguredCloud: DataFileTransport {
    let account: CloudAccount
    var label: String { account.label }
    func read() async throws -> (data: Data, version: String?)? { throw CloudError.notConfigured(account.provider) }
    func write(_ data: Data, expecting: String?) async throws -> String? { throw CloudError.notConfigured(account.provider) }
}

/// A picked file, read and written through the bookmark with security-scoped access around each
/// read and write (iOS only lets the app at a file outside its container while it asks for access).
struct PickedFileTransport: DataFileTransport {
    let bookmark: Data
    let name: String
    var label: String { name }

    func resolve() throws -> URL {
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    func scoped<T>(_ body: (FolderTransport) async throws -> T) async throws -> T {
        let url = try resolve()
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        return try await body(FolderTransport(url: url))
    }

    func read() async throws -> (data: Data, version: String?)? {
        try await scoped { try await $0.read() }
    }

    func write(_ data: Data, expecting: String?) async throws -> String? {
        try await scoped { try await $0.write(data, expecting: expecting) }
    }
}

@MainActor @Observable
final class PhoneSync {
    enum Status: Equatable {
        case off, syncing, synced(Date), needsPassphrase, failed(String)
    }

    private(set) var status: Status = .off
    private(set) var conflicts: [String] = []
    private(set) var location: SyncLocation?
    @ObservationIgnored weak var model: PhoneModel?
    @ObservationIgnored private var engine: DataFileSync?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored let folder: URL

    private var locationFile: URL { folder.appendingPathComponent("sync-location.json") }
    private var baseFile: URL { folder.appendingPathComponent("sync-base.json") }

    init(folder: URL, model: PhoneModel) {
        self.folder = folder
        self.model = model
        if let d = try? Data(contentsOf: locationFile), let loc = try? JSONDecoder().decode(SyncLocation.self, from: d) {
            use(loc)
        }
    }

    nonisolated static func transport(for location: SyncLocation) -> any DataFileTransport {
        switch location {
        case .file(let bookmark, let name): PickedFileTransport(bookmark: bookmark, name: name)
        case .cloud(let a):
            if let client = CloudClient.configured(a.provider) { a.transport(client: client, secrets: cloudKeychain) } else { UnconfiguredCloud(account: a) }
        }
    }

    private func use(_ loc: SyncLocation?) {
        location = loc
        engine = loc.map { DataFileSync(transport: Self.transport(for: $0), folder: folder) }
        timer?.invalidate()
        timer = nil
        if let loc { try? JSONEncoder().encode(loc).write(to: locationFile, options: .atomic) }
        else { try? FileManager.default.removeItem(at: locationFile) }
        guard loc != nil else { status = .off; return }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: 0) }
        }
    }

    var isOn: Bool { engine != nil }
    var label: String { engine?.transport.label ?? "" }
    var lastSynced: Date? { engine?.state.lastSynced }

    // MARK: setting up

    /// A bookmark for a file picked in the Files picker (the URL is only usable while accessed).
    static func bookmark(for url: URL) throws -> SyncLocation {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let b = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let parent = url.deletingLastPathComponent().lastPathComponent
        return .file(bookmark: b, name: parent.isEmpty ? url.lastPathComponent : parent + " › " + url.lastPathComponent)
    }

    /// Opens the data file made on the Mac. A device that hasn't synced before takes the file's
    /// data as it is (its own start data is the demo), keeping only journal entries written here.
    func open(_ loc: SyncLocation, passphrase: String) async throws {
        let e = DataFileSync(transport: Self.transport(for: loc), folder: folder)
        try await e.unlock(passphrase: passphrase)
        // No common base (never synced, stopped since, or another file): nothing to merge against.
        let firstTime = !FileManager.default.fileExists(atPath: baseFile.path)
        if firstTime, let model {
            let plain = try await Self.decrypt(e.transport)
            var theirs = try JSONDecoder.app.decode(AppData.self, from: plain)
            let known = Set(theirs.journal.map(\.id))
            let mine = model.hasLocalFile ? model.data.journal.filter { !known.contains($0.id) } : []
            theirs.journal = mine + theirs.journal
            // The file as it is becomes the common base: what this device adds is a change to send.
            // Without the synced keys: they live in the encrypted file only, never in a plain file.
            try Self.withoutSecrets(plain).write(to: baseFile, options: .atomic)
            model.replaceFromSync(theirs)
        }
        use(loc)
        await syncNow()
    }

    nonisolated static func decrypt(_ transport: any DataFileTransport) async throws -> Data {
        guard let file = try await transport.read() else { throw DataFileSyncError.unreadable("there is no data file there") }
        let header = try EncryptedDataFile.header(of: file.data)
        guard let key = DataFileKeyStore().key(for: header.fileID) else { throw DataFileSyncError.needsPassphrase(header) }
        return try EncryptedDataFile.open(file.data, key: key)
    }

    /// The file's plain data without the API keys full sync keeps in it.
    nonisolated static func withoutSecrets(_ plain: Data) throws -> Data {
        guard var o = try JSONSerialization.jsonObject(with: plain) as? [String: Any],
              o.removeValue(forKey: DataFileSync.secretsKey) != nil else { return plain }
        return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }

    /// The passphrase, when this device doesn't have the file's key (yet, or any more).
    func unlock(passphrase: String) async throws {
        guard let engine else { return }
        try await engine.unlock(passphrase: passphrase)
        await syncNow()
    }

    /// Stops syncing on this device: its data stays, the file stays where it is.
    func stop() {
        if let id = engine?.state.fileID { DataFileKeyStore().forget(id) }
        // Signed out of the cloud account too: its refresh token leaves the Keychain.
        if case .cloud(let a) = location { cloudKeychain.set(nil, account: a.secretAccount) }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("sync-state.json"))
        try? FileManager.default.removeItem(at: baseFile)
        use(nil)
        conflicts = []
    }

    // MARK: syncing

    /// After a change: wait a little, so a burst of changes is one sync.
    func syncSoon(after seconds: Double = 3) {
        guard engine != nil, status != .needsPassphrase else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard let engine, let model else { return }
        if running { again = true; return }
        running = true
        defer { running = false }
        repeat {
            again = false
            status = .syncing
            do {
                let sent = try JSONEncoder.app.encode(model.data)
                // Full sync: this device's keys go along (read only when it's switched on).
                let keys = model.secrets as? TrackingSecretStore
                let mine = model.data.syncSecrets ? keys?.snapshot(model.data.syncableSecretAccounts) ?? [:] : [:]
                let out = try await engine.sync(local: sent, secrets: mine)
                if let merged = out.data {
                    // Changes made while syncing are kept: merged again on top of what was sent.
                    let now = try JSONEncoder.app.encode(model.data)
                    let final = now == sent ? merged : try SyncMerge.merge(base: sent, local: now, remote: merged).data
                    model.replaceFromSync(try JSONDecoder.app.decode(AppData.self, from: final))
                    if now != sent { again = true }
                }
                if let synced = out.secrets, let keys, keys.apply(synced, accounts: model.data.syncableSecretAccounts) {
                    model.secretsArrived()
                }
                conflicts = out.conflicts
                status = .synced(.now)
            } catch DataFileSyncError.needsPassphrase {
                status = .needsPassphrase
            } catch {
                status = .failed(error.localizedDescription)
            }
        } while again
    }
}
