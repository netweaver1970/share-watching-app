// SPDX-License-Identifier: Apache-2.0
// Settings → Sync: one encrypted data file, kept in a folder a sync app shares between your
// devices, like a KeePassXC database.
import AppKit
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    enum Ask: Identifiable {
        case create(URL), open(URL), unlock, change
        var id: String {
            switch self {
            case .create: "create"
            case .open: "open"
            case .unlock: "unlock"
            case .change: "change"
            }
        }
    }
    @State private var ask: Ask?
    @State private var confirmStop = false

    var body: some View {
        let sync = model.sync
        Form {
            Section {
                Text("Keep your data in one encrypted file in a folder that a sync app shares between your devices: Google Drive, OneDrive, Proton Drive, iCloud Drive, Dropbox or Syncthing. The file is encrypted with a passphrase you choose, so the service only stores something it can't read. Each device works on its own copy and merges the others' changes, as KeePassXC does with a password database.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let url = sync.location {
                Section("Data file") {
                    LabeledContent("File") {
                        HStack {
                            Text(url.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                                .buttonStyle(.borderless).help("Show in Finder")
                        }
                    }
                    LabeledContent("Status") { status(sync.status) }
                    if !sync.conflicts.isEmpty {
                        Text("Changed on two devices at once, this Mac's version kept: \(sync.conflicts.prefix(5).joined(separator: ", "))\(sync.conflicts.count > 5 ? " and \(sync.conflicts.count - 5) more" : "").")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        if sync.status == .needsPassphrase {
                            Button("Enter Passphrase…") { ask = .unlock }.buttonStyle(.borderedProminent)
                        } else {
                            Button("Sync Now") { Task { await sync.syncNow() } }.disabled(sync.status == .syncing)
                        }
                        Button("Change Passphrase…") { ask = .change }.disabled(sync.status == .needsPassphrase)
                        Spacer()
                        Button("Stop Syncing…", role: .destructive) { confirmStop = true }
                    }
                }
            } else {
                Section("Start") {
                    HStack {
                        Button("Create a Data File…") { if let u = pickNew() { ask = .create(u) } }.buttonStyle(.borderedProminent)
                        Text("from this Mac's data").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Open a Data File…") { if let u = pickExisting() { ask = .open(u) } }
                        Text("made on another device; this Mac's data is merged into it").foregroundStyle(.secondary)
                    }
                }
            }
            Section("What is synced") {
                Text("Everything you set up: watchlists, transactions, orders, plan, targets, alerts, journal, chart setups and drawings, banks and brokers. Not synced: API keys, broker sign-ins and passwords (they stay in each device's Keychain), price history (fetched again), and which chart windows are open.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Encryption: ChaCha20-Poly1305 with a 256-bit key made from your passphrase (PBKDF2-SHA256, 600,000 rounds). Only symmetric encryption with 256-bit keys is used, which stays safe against quantum computers; there is no public-key part for them to break.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Forget the passphrase and the file can't be opened by anyone, us included. Keep it in your password manager. Each device remembers the key in its Keychain, so you type it once per device.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $ask) { a in PassphraseSheet(ask: a) }
        .confirmationDialog("Stop syncing on this Mac?", isPresented: $confirmStop) {
            Button("Stop Syncing", role: .destructive) { sync.stop() }
        } message: {
            Text("Your data stays on this Mac and the data file stays where it is; other devices keep using it. This Mac forgets the file's key.")
        }
    }

    @ViewBuilder func status(_ s: DataSyncController.Status) -> some View {
        switch s {
        case .off: Text("Off").foregroundStyle(.secondary)
        case .syncing: HStack { ProgressView().controlSize(.small); Text("Syncing…") }
        case .synced(let d): Label("Synced \(d.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .needsPassphrase: Label("Needs the passphrase on this Mac", systemImage: "lock").foregroundStyle(.orange)
        case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.red).lineLimit(3)
        }
    }

    static let fileType = UTType(filenameExtension: "swdata") ?? .data

    func pickNew() -> URL? {
        let p = NSSavePanel()
        p.title = "Create a Data File"
        p.message = "Choose a folder your sync app shares, for example Google Drive, OneDrive, Proton Drive or iCloud Drive."
        p.nameFieldStringValue = "Share Watching"
        p.allowedContentTypes = [Self.fileType]
        p.canCreateDirectories = true
        return p.runModal() == .OK ? p.url : nil
    }

    func pickExisting() -> URL? {
        let p = NSOpenPanel()
        p.title = "Open a Data File"
        p.allowedContentTypes = [Self.fileType]
        p.allowsMultipleSelection = false
        return p.runModal() == .OK ? p.url : nil
    }
}

struct PassphraseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let ask: SyncSettings.Ask
    @State private var pass = ""
    @State private var again = ""
    @State private var busy = false
    @State private var error: String?

    var isNew: Bool {
        switch ask {
        case .create, .change: true
        default: false
        }
    }

    var title: String {
        switch ask {
        case .create: "Passphrase for the new data file"
        case .open: "Passphrase of the data file"
        case .unlock: "Passphrase of the data file"
        case .change: "New passphrase"
        }
    }

    var problem: String? {
        guard isNew else { return pass.isEmpty ? "" : nil }
        if pass.count < 12 { return "At least 12 characters; a few unrelated words work well." }
        if pass != again { return again.isEmpty ? "" : "The two don't match." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            SecureField("Passphrase", text: $pass)
            if isNew { SecureField("Again", text: $again) }
            if let p = problem, !p.isEmpty { Text(p).font(.caption).foregroundStyle(.secondary) }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if isNew {
                Text("There is no way to recover a forgotten passphrase. Store it in your password manager.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Save" : "Open") { Task { await go() } }
                    .keyboardShortcut(.defaultAction).disabled(problem != nil || busy)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    func go() async {
        busy = true
        defer { busy = false }
        error = nil
        let p = pass
        do {
            switch ask {
            case .create(let u): try await model.sync.create(at: u, passphrase: p)
            case .open(let u): try await model.sync.open(u, passphrase: p)
            case .unlock: try await model.sync.unlock(passphrase: p)
            case .change: try await model.sync.changePassphrase(p)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
