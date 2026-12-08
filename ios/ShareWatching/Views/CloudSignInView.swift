// SPDX-License-Identifier: Apache-2.0
// Sign in to Google Drive or OneDrive inside the app (their own sign-in page in a browser sheet),
// then find the data file there: no Google Drive or OneDrive app, no Files app.
import AuthenticationServices
import ShareWatchingCore
import SwiftUI

struct CloudSignInButtons: View {
    @Environment(\.webAuthenticationSession) private var webAuth
    let signedIn: (CloudAccount) -> Void
    @State private var busy: CloudProvider?
    @State private var error: String?

    var body: some View {
        ForEach(CloudProvider.allCases) { p in
            Button { Task { await signIn(p) } } label: {
                HStack {
                    Label("Sign in to \(p.name)", systemImage: p == .google ? "g.circle" : "cloud")
                    Spacer()
                    if busy == p { ProgressView() }
                }
            }
            .disabled(busy != nil || CloudClient.configured(p) == nil)
        }
        if CloudProvider.allCases.contains(where: { CloudClient.configured($0) == nil }) {
            Text("Sign-in for \(CloudProvider.allCases.filter { CloudClient.configured($0) == nil }.map(\.company).formatted(.list(type: .and))) isn't set up in this build yet (it needs the app's registration with them).")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }

    func signIn(_ p: CloudProvider) async {
        guard let client = CloudClient.configured(p) else { return }
        busy = p
        error = nil
        defer { busy = nil }
        do {
            let s = CloudSignIn(client: client)
            let callback: URL
            do {
                callback = try await webAuth.authenticate(using: s.url, callbackURLScheme: s.client.callbackScheme, preferredBrowserSession: .shared)
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
                return
            }
            let tokens = try await s.finish(callback: callback)
            // Who signed in (tokens held in memory until the account is known).
            let probe = CloudTokens(client: client, account: "sign-in", secrets: MemorySecretStore())
            await probe.store(tokens)
            let who = try await CloudDriveTransport.identity(provider: p, tokens: probe)
            let account = CloudAccount(provider: p, accountID: who.accountID, name: who.name)
            let holder = CloudTokens(client: client, account: account.secretAccount, secrets: cloudKeychain)
            await holder.store(tokens)
            CloudTokenRegistry.shared.register(holder, for: account)
            signedIn(account)
        } catch CloudError.cancelled {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// After sign-in: where the data file is in that drive, then open it with the passphrase.
struct CloudFileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var account: CloudAccount
    let found: (CloudAccount) -> Void
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Account", value: account.name)
                    TextField("Path", text: $account.path)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { Task { await look() } }
                } header: {
                    Text("Data file in \(account.provider.name)")
                } footer: {
                    Text(account.provider == .google
                         ? "From My Drive: the folder and file name the Mac uses, \(CloudAccount.defaultPath) unless you chose another."
                         : "From your OneDrive's top folder: the folder and file name the Mac uses, \(CloudAccount.defaultPath) unless you chose another.")
                }
                if let message { Text(message).foregroundStyle(.orange) }
            }
            .navigationTitle(account.provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        // Not used after all: sign out again.
                        cloudKeychain.set(nil, account: account.secretAccount)
                        dismiss()
                    }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Open") { Task { await look() } }.disabled(account.path.isEmpty) }
                }
            }
            .interactiveDismissDisabled(busy)
        }
        .presentationDetents([.medium])
    }

    func look() async {
        guard let client = CloudClient.configured(account.provider) else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            if try await account.transport(client: client, secrets: cloudKeychain).fileExists() {
                dismiss()
                found(account)
            } else {
                message = "There's no file at \(account.path) in \(account.provider.name). Create the data file on the Mac first (Settings › Sync), in the folder the \(account.provider.name) app syncs, or check the path."
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
