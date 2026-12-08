// SPDX-License-Identifier: Apache-2.0
// Sync & Keys: the data file shared with the Mac (in Google Drive or OneDrive through a sign-in
// here, or picked in Files), and this device's API keys (synced only with full sync on).
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct SyncView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(PhoneSync.self) private var sync
    @State private var picking = false
    @State private var ask: PassphraseAsk?
    @State private var confirmStop = false
    @State private var pickError: String?
    /// Signed in to a cloud drive; the data file still to be found there.
    @State private var cloudAccount: CloudAccount?
    /// Found there; the passphrase is asked once this sheet has closed (one sheet at a time).
    @State private var afterCloud: CloudAccount?

    static let fileType = UTType(importedAs: "com.sharewatching.datafile", conformingTo: .data)

    var body: some View {
        Form {
            if let loc = sync.location {
                Section("Data file") {
                    LabeledContent("File") { Text(loc.label).lineLimit(2).truncationMode(.middle) }
                    HStack(alignment: .firstTextBaseline) {
                        Text("Status")
                        Spacer(minLength: 12)
                        status.multilineTextAlignment(.trailing)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if !sync.conflicts.isEmpty {
                        Text("Changed on two devices at once, this device's version kept: \(sync.conflicts.prefix(5).joined(separator: ", "))\(sync.conflicts.count > 5 ? " and \(sync.conflicts.count - 5) more" : "").")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if sync.status == .needsPassphrase {
                        Button("Enter Passphrase…") { ask = .unlock }
                    } else {
                        Button("Sync Now") { Task { await sync.syncNow() } }.disabled(sync.status == .syncing)
                    }
                    Button("Stop Syncing…", role: .destructive) { confirmStop = true }
                }
            } else {
                Section {
                    Text("Open the encrypted data file your Mac keeps in Google Drive or OneDrive by signing in here: no other app needed. Create the file on the Mac first, under Settings › Sync.")
                        .font(.callout).foregroundStyle(.secondary)
                    CloudSignInButtons { cloudAccount = $0 }
                } header: {
                    Text("Data file")
                }
                Section {
                    Text("Or pick it in the Files app, from any service that shows there (iCloud Drive, Proton Drive, Dropbox, or Google Drive and OneDrive through their apps).")
                        .font(.caption).foregroundStyle(.secondary)
                    Button { picking = true } label: { Label("Open Data File…", systemImage: "doc.badge.plus") }
                        .fileImporter(isPresented: $picking, allowedContentTypes: [Self.fileType, .data]) { result in
                            switch result {
                            case .success(let url):
                                do { ask = .open(try PhoneSync.bookmark(for: url)) } catch { pickError = error.localizedDescription }
                            case .failure(let e):
                                pickError = e.localizedDescription
                            }
                        }
                    if let pickError { Text(pickError).font(.caption).foregroundStyle(.red) }
                }
            }
            KeysSection()
            Section("What is synced") {
                @Bindable var model = model
                Toggle(isOn: $model.data.syncSecrets) {
                    Text("Also sync API keys (full sync)")
                    Text("The keys of your data providers, language models and broker connections go into the encrypted data file, so a new device works at once. The newest change to a key wins; removing one removes it everywhere. This setting syncs too. Broker sign-ins are never synced.")
                }
                .disabled(sync.location == nil)
                Text(model.data.syncSecrets
                     ? "Watchlists, transactions, journal, plan, targets, settings and API keys come from the data file. Changes made here (watchlists, transactions, journal, keys) go back to it. Broker sign-ins aren't synced; alerts stay on the Mac."
                     : "Watchlists, transactions, journal, plan, targets and settings come from the data file. Changes made here (watchlists, transactions, journal) go back to it. API keys and broker sign-ins aren't synced; alerts stay on the Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("The file is encrypted with ChaCha20-Poly1305 and a 256-bit key made from your passphrase; this device keeps the key in its Keychain, so you type the passphrase once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sync & Keys")
        .sheet(item: $ask) { PassphraseSheet(ask: $0) }
        .sheet(item: $cloudAccount, onDismiss: {
            if let a = afterCloud { afterCloud = nil; ask = .open(.cloud(a)) }
        }) { a in
            CloudFileSheet(account: a) { afterCloud = $0 }
        }
        .confirmationDialog("Stop syncing on this device?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop Syncing", role: .destructive) { sync.stop() }
        } message: {
            Text("The data stays on this device and the file stays where it is. This device forgets the file's key.")
        }
    }

    @ViewBuilder var status: some View {
        switch sync.status {
        case .off: Text("Off").foregroundStyle(.secondary)
        case .syncing: HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Syncing…") }.foregroundStyle(.secondary)
        case .synced(let d): Label("Synced \(d.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .needsPassphrase: Label("Needs the passphrase", systemImage: "lock").foregroundStyle(.orange)
        case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.red).lineLimit(4)
        }
    }
}

enum PassphraseAsk: Identifiable {
    case open(SyncLocation), unlock
    var id: String {
        switch self {
        case .open: "open"
        case .unlock: "unlock"
        }
    }
}

struct PassphraseSheet: View {
    @Environment(PhoneSync.self) private var sync
    @Environment(\.dismiss) private var dismiss
    let ask: PassphraseAsk
    @State private var pass = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase", text: $pass)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(go)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Fill it from your password manager (KeePassium, Strongbox or Passwords) with Face ID.")
                        Text("The passphrase you chose when creating the data file on the Mac. It's turned into the key once; only the key is kept, in this device's Keychain.")
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Passphrase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Open", action: go).disabled(pass.isEmpty) }
                }
            }
            .interactiveDismissDisabled(busy)
        }
        .presentationDetents([.medium])
    }

    func go() {
        guard !pass.isEmpty, !busy else { return }
        busy = true
        error = nil
        Task {
            do {
                switch ask {
                case .open(let loc): try await sync.open(loc, passphrase: pass)
                case .unlock: try await sync.unlock(passphrase: pass)
                }
                pass = ""
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// API keys for the providers the watchlists and portfolio use.
struct KeysSection: View {
    @Environment(PhoneModel.self) private var model
    @State private var editing: KeyRef?

    struct KeyRef: Identifiable {
        var providerID: String
        var name: String
        var field: ProviderField
        var id: String { providerID + "." + field.key }
    }

    var body: some View {
        let used = model.providersInUse
        Section {
            if used.isEmpty { Text("No data provider in use yet.").foregroundStyle(.secondary) }
            ForEach(used) { c in
                let fields = model.secretFields(c)
                if c.kind == ProviderRegistry.saxoPrices {
                    SignInRow(title: c.name, brokerID: model.data.saxoPriceConnection(c)?.id)
                } else if c.kind == ProviderRegistry.command {
                    LabeledContent(c.name) { Text("Mac only").foregroundStyle(.secondary) }
                } else if fields.isEmpty {
                    LabeledContent(c.name) { Text("No key needed").foregroundStyle(.secondary) }
                } else {
                    ForEach(fields) { f in
                        Button { editing = KeyRef(providerID: c.id, name: c.name, field: f) } label: {
                            LabeledContent("\(c.name) \(f.label)") {
                                if model.hasKey(c.id, f.key) {
                                    Label("Set", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                } else {
                                    Text(f.optional ? "Not set" : "Add…").foregroundStyle(f.optional ? Color.secondary : Color.accentColor)
                                }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
        } header: {
            Text("Data provider keys")
        } footer: {
            Text(model.data.syncSecrets
                 ? "Keys are kept in this device's Keychain and, with full sync on, in the encrypted data file, so they reach your other devices. Without one, prices show as unavailable."
                 : "Keys stay on this device, in its Keychain; they are not written to the data file unless you turn on full sync below. Without one, prices show as unavailable.")
        }
        .sheet(item: $editing) { KeySheet(ref: $0) }
    }
}

struct KeySheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let ref: KeysSection.KeyRef
    @State private var value = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(ref.field.placeholder.isEmpty ? ref.field.label : ref.field.placeholder, text: $value)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("Paste the key from your password manager. Saving an empty field removes the key from this device.")
                }
            }
            .navigationTitle("\(ref.name) \(ref.field.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.setKey(value, providerID: ref.providerID, field: ref.field.key)
                        value = ""
                        dismiss()
                        Task { await model.refreshQuotes() }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
