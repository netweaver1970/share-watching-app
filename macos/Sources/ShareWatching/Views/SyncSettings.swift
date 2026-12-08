// SPDX-License-Identifier: Apache-2.0
// Settings → Sync: one encrypted data file, kept in a folder a sync app shares between your
// devices or on a WebDAV server, like a KeePassXC database.
import AppKit
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    enum Ask: Identifiable {
        /// `password`: a WebDAV password typed in the setup sheet, stored once the file is set up.
        case create(DataFileLocation, password: String?), open(DataFileLocation, password: String?), unlock, change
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
    @State private var showWebDAV = false
    /// Asked for once the WebDAV sheet has closed (one sheet at a time).
    @State private var afterWebDAV: Ask?

    var body: some View {
        let sync = model.sync
        Form {
            Section {
                Text("Keep your data in one encrypted file in a folder that a sync app shares between your devices (Google Drive, OneDrive, Proton Drive, iCloud Drive, Dropbox or Syncthing) or on your own WebDAV server, such as Nextcloud. The file is encrypted with a passphrase you choose, so the service only stores something it can't read. Each device works on its own copy and merges the others' changes, as KeePassXC does with a password database.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let location = sync.location {
                Section("Data file") {
                    switch location {
                    case .folder(let url):
                        LabeledContent("File") {
                            HStack {
                                Text(url.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                                    .buttonStyle(.borderless).help("Show in Finder")
                            }
                        }
                    case .webdav(let account):
                        LabeledContent("WebDAV") {
                            Text(account.fileURL.absoluteString.removingPercentEncoding ?? account.fileURL.absoluteString)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                        LabeledContent("User") { Text(account.username).textSelection(.enabled) }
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
                        Button("Create a Data File…") { if let u = pickNew() { ask = .create(.folder(u), password: nil) } }.buttonStyle(.borderedProminent)
                        Text("from this Mac's data").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Open a Data File…") { if let u = pickExisting() { ask = .open(.folder(u), password: nil) } }
                        Text("made on another device; this Mac's data is merged into it").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Use a WebDAV Server…") { showWebDAV = true }
                        Text("Nextcloud, ownCloud, a NAS: creates the file there, or opens it").foregroundStyle(.secondary)
                    }
                }
            }
            Section("What is synced") {
                @Bindable var model = model
                Toggle(isOn: $model.data.syncSecrets) {
                    Text("Also sync API keys (full sync)")
                    Text("The keys of your data providers, language models and broker connections go into the encrypted data file, so a new device works at once. The newest change to a key wins, removing one removes it everywhere. This setting syncs too: switch it off and the keys leave the file (each device keeps its own). Broker sign-ins are never synced.")
                }
                Text(model.data.syncSecrets
                     ? "Everything you set up, API keys included: watchlists, transactions, orders, plan, targets, alerts, journal, chart setups and drawings, banks and brokers. Not synced: broker sign-ins and passwords (they stay in each device's Keychain), price history (fetched again), and which chart windows are open."
                     : "Everything you set up: watchlists, transactions, orders, plan, targets, alerts, journal, chart setups and drawings, banks and brokers. Not synced: API keys, broker sign-ins and passwords (they stay in each device's Keychain), price history (fetched again), and which chart windows are open.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Encryption: ChaCha20-Poly1305 with a 256-bit key made from your passphrase (PBKDF2-SHA256, 600,000 rounds). Only symmetric encryption with 256-bit keys is used, which stays safe against quantum computers; there is no public-key part for them to break.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Forget the passphrase and the file can't be opened by anyone, us included. Keep it in your password manager. Each device remembers the key in its Keychain, so you type it once per device.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $ask) { a in PassphraseSheet(ask: a) }
        .sheet(isPresented: $showWebDAV, onDismiss: {
            if let next = afterWebDAV { afterWebDAV = nil; ask = next }
        }) {
            WebDAVSheet { account, password, exists in
                afterWebDAV = exists ? .open(.webdav(account), password: password) : .create(.webdav(account), password: password)
            }
        }
        .confirmationDialog("Stop syncing on this Mac?", isPresented: $confirmStop) {
            Button("Stop Syncing", role: .destructive) { sync.stop() }
        } message: {
            Text("Your data stays on this Mac and the data file stays where it is; other devices keep using it. This Mac forgets the file's key and any WebDAV password.")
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
        p.nameFieldStringValue = "SharesWatch"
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
            // Marked as a password, so a password manager can fill it: Apple Passwords (Touch ID)
            // from the key in the field, KeePassXC with Auto-Type, KeePassium or Strongbox on iPhone.
            SecureField("Passphrase", text: $pass).textContentType(.password)
            if isNew { SecureField("Again", text: $again).textContentType(.password) }
            Text(isNew ? "Save it in your password manager (a KeePassXC entry, for example) before you continue."
                       : "Fill it from your password manager: KeePassXC's Auto-Type, or Apple Passwords with Touch ID.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
            case .create(let l, let pw): try await model.sync.create(at: l, password: pw, passphrase: p)
            case .open(let l, let pw): try await model.sync.open(l, password: pw, passphrase: p)
            case .unlock: try await model.sync.unlock(passphrase: p)
            case .change: try await model.sync.changePassphrase(p)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The WebDAV server and account; checks them, then hands over to the passphrase sheet.
struct WebDAVSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// The account, its password (stored in the Keychain once the file is set up), and whether
    /// the file is already there.
    let ready: (WebDAVAccount, String, Bool) -> Void
    @State private var server = ""
    @State private var path = WebDAVAccount.defaultPath
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var result: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Use a WebDAV server").font(.headline)
            Form {
                TextField("Server", text: $server, prompt: Text("https://cloud.example.org/remote.php/dav/files/you/"))
                TextField("File", text: $path)
                TextField("Username", text: $username).textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
            }
            .disabled(busy)
            Text("Nextcloud shows the address under Files › Settings › WebDAV; use an app password made for this. The password is kept in this Mac's Keychain.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("The data file is encrypted before it leaves this Mac. Only the WebDAV password travels as such, inside TLS (https): from macOS 26 that uses a hybrid post-quantum key exchange (X25519MLKEM768) when the server supports it too, else classical TLS.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let result { Label(result, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green) }
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Test Connection") { Task { _ = await check() } }.disabled(incomplete || busy)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue") {
                    Task {
                        guard let (account, check) = await check() else { return }
                        ready(account, password, check.fileExists)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(incomplete || busy)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onChange(of: [server, path, username, password]) { result = nil; error = nil }
    }

    var incomplete: Bool { server.trimmingCharacters(in: .whitespaces).isEmpty || username.isEmpty || password.isEmpty }

    /// Signs in with what was typed (the password only in memory, not yet in the Keychain).
    func check() async -> (WebDAVAccount, WebDAVCheck)? {
        busy = true
        defer { busy = false }
        result = nil
        error = nil
        do {
            let account = try WebDAVAccount(server: server, path: path, username: username)
            let secrets = MemorySecretStore()
            secrets.set(password, account: account.secretAccount)
            let c = try await WebDAVTransport(account: account, secrets: secrets).testConnection()
            result = c.fileExists ? "Connected. The data file is there: you'll open it with its passphrase."
                                  : "Connected. There's no data file yet: you'll create it from this Mac's data."
            return (account, c)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}
