// SPDX-License-Identifier: Apache-2.0
// Settings → Sync: keeps the app's data in step with an encrypted data file in a folder you
// choose (one a sync app keeps up to date: Google Drive, OneDrive, Proton Drive, iCloud Drive,
// Dropbox, Syncthing) or on a WebDAV server (Nextcloud and the like). Syncs at launch, a few
// seconds after each change, when the app comes to the front, and every two minutes.
import AppKit
import Foundation
import ShareWatchingCore

@MainActor @Observable
final class DataSyncController {
    enum Status: Equatable {
        case off, syncing, synced(Date), needsPassphrase, failed(String)
    }

    private(set) var status: Status = .off
    private(set) var conflicts: [String] = []
    /// Where the file is, as set up on this Mac (nil: not syncing).
    private(set) var location: DataFileLocation?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var engine: DataFileSync?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored let folder: URL
    /// WebDAV passwords, in the Keychain (read once per run).
    @ObservationIgnored let webdavSecrets: any SecretStore = CachingSecretStore(KeychainStore(service: WebDAVAccount.keychainService))

    /// Where the file is, kept next to data.json (not in the app's defaults: a test copy with
    /// its own data folder must not sync into your file).
    private func saveLocation(_ location: DataFileLocation?) throws {
        try DataFileLocation.save(location, in: folder)
    }

    init(folder: URL) {
        self.folder = folder
        use(DataFileLocation.load(from: folder))
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: 0.5) }
        }
    }

    private func use(_ l: DataFileLocation?) {
        location = l
        engine = l.map { DataFileSync(transport: $0.transport(secrets: webdavSecrets), folder: folder) }
        timer?.invalidate()
        timer = nil
        guard l != nil else { status = .off; return }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: 0) }
        }
    }

    var isOn: Bool { engine != nil }
    var lastSynced: Date? { engine?.state.lastSynced }

    // MARK: setting up

    /// A new data file at `location` from this Mac's data. For WebDAV, `password` goes in the
    /// Keychain (and out again when this fails).
    func create(at location: DataFileLocation, password: String? = nil, passphrase: String) async throws {
        try await settingUp(location, password: password) { e in
            try await e.create(from: localData(), passphrase: passphrase)
        }
        status = .synced(.now)
    }

    /// An existing data file (made on another device): this Mac's data is merged into it.
    func open(_ location: DataFileLocation, password: String? = nil, passphrase: String) async throws {
        try await settingUp(location, password: password) { e in
            try await e.unlock(passphrase: passphrase)
        }
        await syncNow()
    }

    private func settingUp(_ location: DataFileLocation, password: String?, _ body: (DataFileSync) async throws -> Void) async throws {
        if case .webdav(let a) = location, let password { webdavSecrets.set(password, account: a.secretAccount) }
        do {
            try await body(DataFileSync(transport: location.transport(secrets: webdavSecrets), folder: folder))
            try saveLocation(location)
        } catch {
            if password != nil { forgetPassword(location) }
            throw error
        }
        use(location)
    }

    private func forgetPassword(_ location: DataFileLocation?) {
        if case .webdav(let a) = location { webdavSecrets.set(nil, account: a.secretAccount) }
    }

    /// The passphrase for the file in use, when this Mac doesn't have its key (yet, or any more).
    func unlock(passphrase: String) async throws {
        guard let engine else { return }
        try await engine.unlock(passphrase: passphrase)
        await syncNow()
    }

    func changePassphrase(_ passphrase: String) async throws {
        guard let engine else { return }
        await syncNow()
        if case .failed(let why) = status { throw DataFileSyncError.unreadable(why) }
        guard status != .needsPassphrase else { throw DataFileSyncError.needsPassphrase(DataFileHeader()) }
        try await engine.changePassphrase(to: passphrase)
        status = .synced(.now)
    }

    /// Stops syncing on this Mac: the data stays here, the file stays where it is. Forgets the
    /// file's key and the WebDAV password.
    func stop() {
        if let id = engine?.state.fileID { DataFileKeyStore().forget(id) }
        forgetPassword(location)
        try? saveLocation(nil)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("sync-state.json"))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("sync-base.json"))
        use(nil)
        conflicts = []
    }

    // MARK: syncing

    private func localData() throws -> Data {
        guard let model else { throw DataFileSyncError.unreadable("the app isn't ready") }
        return try JSONEncoder.app.encode(model.data)
    }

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
                // Full sync: this Mac's keys go along (read only when it's switched on).
                let keys = model.secrets as? TrackingSecretStore
                let mine = model.data.syncSecrets ? keys?.snapshot(model.data.syncableSecretAccounts) ?? [:] : [:]
                let out = try await engine.sync(local: sent, secrets: mine)
                if let merged = out.data {
                    // Changes made while syncing are kept: merged again on top of what was sent.
                    let now = try JSONEncoder.app.encode(model.data)
                    let final = now == sent ? merged : try SyncMerge.merge(base: sent, local: now, remote: merged).data
                    model.data = try JSONDecoder.app.decode(AppData.self, from: final)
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
