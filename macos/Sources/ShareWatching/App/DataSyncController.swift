// SPDX-License-Identifier: Apache-2.0
// Settings → Sync: keeps the app's data in step with an encrypted data file in a folder you
// choose (one a sync app keeps up to date: Google Drive, OneDrive, Proton Drive, iCloud Drive,
// Dropbox, Syncthing). Syncs at launch, a few seconds after each change, when the app comes to
// the front, and every two minutes.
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
    private(set) var location: URL?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var engine: DataFileSync?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored let folder: URL

    /// Where the file is, kept next to data.json (not in the app's defaults: a test copy with
    /// its own data folder must not sync into your file).
    private var locationFile: URL { folder.appendingPathComponent("sync-location.txt") }
    private func saveLocation(_ url: URL?) {
        if let url { try? url.path.write(to: locationFile, atomically: true, encoding: .utf8) }
        else { try? FileManager.default.removeItem(at: locationFile) }
    }

    init(folder: URL) {
        self.folder = folder
        if let path = try? String(contentsOf: folder.appendingPathComponent("sync-location.txt"), encoding: .utf8),
           !path.isEmpty { use(URL(fileURLWithPath: path.trimmingCharacters(in: .whitespacesAndNewlines))) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: 0.5) }
        }
    }

    private func use(_ url: URL?) {
        location = url
        engine = url.map { DataFileSync(transport: FolderTransport(url: $0), folder: folder) }
        timer?.invalidate()
        timer = nil
        guard url != nil else { status = .off; return }
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: 0) }
        }
    }

    var isOn: Bool { engine != nil }
    var lastSynced: Date? { engine?.state.lastSynced }

    // MARK: setting up

    /// A new data file at `url` from this Mac's data.
    func create(at url: URL, passphrase: String) async throws {
        let e = DataFileSync(transport: FolderTransport(url: url), folder: folder)
        try await e.create(from: localData(), passphrase: passphrase)
        saveLocation(url)
        use(url)
        status = .synced(.now)
    }

    /// An existing data file (made on another device): this Mac's data is merged into it.
    func open(_ url: URL, passphrase: String) async throws {
        let e = DataFileSync(transport: FolderTransport(url: url), folder: folder)
        try await e.unlock(passphrase: passphrase)
        saveLocation(url)
        use(url)
        await syncNow()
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

    /// Stops syncing on this Mac: the data stays here, the file stays where it is.
    func stop() {
        if let id = engine?.state.fileID { DataFileKeyStore().forget(id) }
        saveLocation(nil)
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
                let out = try await engine.sync(local: sent)
                if let merged = out.data {
                    // Changes made while syncing are kept: merged again on top of what was sent.
                    let now = try JSONEncoder.app.encode(model.data)
                    let final = now == sent ? merged : try SyncMerge.merge(base: sent, local: now, remote: merged).data
                    model.data = try JSONDecoder.app.decode(AppData.self, from: final)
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
