// SPDX-License-Identifier: Apache-2.0
// Settings → Brokers: the brokers the order ticket can use, each with its settings, Keychain
// secrets, the tariff its costs are estimated with, and whether executions go to the Portfolio.
import ShareWatchingCore
import SwiftUI

struct BrokersSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var removing: String?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(model.data.brokers) { c in
                        HStack {
                            Text(c.name)
                            Spacer()
                            if c.id == model.activeBroker?.id {
                                Image(systemName: "star.fill").foregroundStyle(.yellow).help("The order ticket starts with this one")
                            }
                        }
                        .tag(c.id)
                    }
                }
                HStack {
                    Menu {
                        let choices = model.brokerChoices
                        Section("Practice money") {
                            ForEach(choices.filter(\.practice)) { c in
                                Button(c.name) { selected = model.addBroker(kind: c.kind, preset: c.preset) }
                            }
                        }
                        Section("Your broker") {
                            ForEach(choices.filter { !$0.practice }) { c in
                                Button(c.name) { selected = model.addBroker(kind: c.kind, preset: c.preset) }
                            }
                        }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Button { removing = selected } label: { Image(systemName: "minus") }
                        .buttonStyle(.borderless)
                        .disabled(selected == nil)
                        .confirmationDialog("Remove \(model.brokerConfig(removing ?? "")?.name ?? "this broker")?",
                                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                            Button("Remove", role: .destructive) {
                                if let s = removing { model.removeBroker(s); if selected == s { selected = nil } }
                                removing = nil
                            }
                        } message: {
                            let open = model.data.brokerOrders.filter { $0.brokerID == removing && $0.status.isOpen && $0.status != .ticket }.count
                            Text((open > 0 ? "\(open) open order\(open == 1 ? " is" : "s are") no longer followed: cancel them at the broker if needed. " : "")
                                 + "Its keys and sign-in are removed from the Keychain. Its orders stay in the list.")
                        }
                    Spacer()
                }
                .padding(6)
            }
            .frame(minWidth: 220, maxWidth: 280)

            Group {
                if let s = selected, let c = model.brokerConfig(s) {
                    BrokerEditor(config: c).id(c.id)
                } else {
                    ContentUnavailableView("Choose a broker", systemImage: "building.columns",
                                           description: Text("Add one with +: the practice broker to try things, an order ticket (Me.direct) or Saxo Bank."))
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { selected = selected ?? model.activeBroker?.id }
    }
}

struct BrokerEditor: View {
    @Environment(AppModel.self) private var model
    @State var config: BrokerConfiguration
    @State private var drafts: [String: String] = [:]
    @State private var result: (ok: Bool, text: String)?
    @State private var busy = false
    @State private var signedIn: Bool?
    @State private var signInTask: Task<Void, Never>?

    var kind: BrokerKind? { BrokerRegistry.shared.kind(config.kind) }
    var signsIn: Bool { (try? model.broker(config.id)) is any BrowserSignIn }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $config.name)
                LabeledContent("Kind", value: kind?.name ?? config.kind)
                if let s = kind?.summary, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button(config.id == model.activeBroker?.id ? "Used first" : "Use first") { model.data.activeBrokerID = config.id }
                        .disabled(config.id == model.activeBroker?.id)
                    Button(busy ? "Testing…" : "Test connection") { Task { await test() } }.disabled(busy)
                }
                if let r = result {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle" : "xmark.octagon")
                        .foregroundStyle(r.ok ? .green : .red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Settings") {
                ForEach((kind?.choices ?? [:]).keys.sorted(), id: \.self) { key in
                    Picker(label(key), selection: Binding(get: { config.values[key] ?? "" }, set: {
                        let was = model.isPractice(config)
                        config.values[key] = $0.isEmpty ? nil : $0
                        // Moving between practice and real money: real executions belong in the Portfolio, practice ones not.
                        let now = model.isPractice(config)
                        if was != now { config.addToPortfolio = !now }
                    })) {
                        ForEach(kind?.choices[key] ?? [], id: \.value) { Text($0.label).tag($0.value) }
                    }
                }
                ForEach(kind?.fields ?? []) { f in
                    if f.secret { secretField(f) } else {
                        TextField(f.label, text: Binding(get: { config.values[f.key] ?? "" }, set: { config.values[f.key] = $0 }), prompt: Text(f.placeholder))
                    }
                }
                Picker("Estimate costs with", selection: Binding(get: { config.values["tariffID"] ?? "" }, set: { config.values["tariffID"] = $0.isEmpty ? nil : $0 })) {
                    Text("The default tariff (\(model.data.activeTariff.name))").tag("")
                    ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                }
                Toggle("Add executions to the Portfolio", isOn: $config.addToPortfolio)
                if let caps = (try? model.broker(config.id))?.capabilities {
                    Text(caps.practice ? "Practice money: leave this off to keep practice trades out of your Portfolio and tax figures."
                         : "Each execution becomes a Buy or Sell in the Portfolio, with the broker's price and fees (or the estimate when the broker doesn't report them).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if signsIn { signInSection }
            if config.kind == BrokerRegistry.saxo { saxoHelp }
        }
        .formStyle(.grouped)
        .onChange(of: config) { model.updateBroker(config) }
        .task(id: model.secretsRevision) { await refreshSignedIn() }
    }

    func label(_ key: String) -> String {
        switch key {
        case "environment": "Environment"
        case "dayOnly": "Orders"
        case "needsISIN": "Finds instruments"
        default: key
        }
    }

    func secretField(_ f: ProviderField) -> some View {
        let saved = model.hasBrokerSecret(field: f.key, broker: config.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SecureField(f.label, text: Binding(get: { drafts[f.key] ?? "" }, set: { drafts[f.key] = $0 }),
                            prompt: Text(saved ? "Type a new one to replace the saved one" : f.placeholder))
                    .onSubmit { save(f.key) }
                Button("Save") { save(f.key) }.disabled((drafts[f.key] ?? "").isEmpty)
                if saved { Button("Remove") { model.setBrokerSecret("", field: f.key, broker: config.id) } }
            }
            if !(drafts[f.key] ?? "").isEmpty {
                Label("Not saved yet: press Return or Save", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            } else if saved {
                Label("\(f.label) saved in the Keychain", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
            }
        }
    }

    var signInSection: some View {
        Section("Sign-in") {
            HStack {
                switch signedIn {
                case true?: Label("Signed in", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                case false?: Label("Not signed in", systemImage: "xmark.circle").foregroundStyle(.secondary)
                case nil: ProgressView().controlSize(.small)
                }
                Spacer()
                if model.signingIn == config.id {
                    Text("Finish the sign-in in your browser…").foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                    Button("Cancel") { signInTask?.cancel() }
                } else {
                    Button("Sign In in the Browser…") { signInTask = Task { await signIn() } }
                        .disabled(busy || (config.values["appKey"] ?? "").isEmpty)
                    if signedIn == true { Button("Sign Out") { Task { await model.signOut(broker: config.id); await refreshSignedIn() } } }
                }
            }
            Text("You sign in on \(config.name)'s own page in your browser; the app never sees your password. It keeps the session in the Keychain and renews it while you use it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    var saxoHelp: some View {
        Section("Setting up Saxo") {
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Sign in on developer.saxo with your Saxo login and create an application (Apps → Add app).")
                Text("2. Grant type: PKCE. Redirect URL: http://localhost/sharewatching (any port is accepted).")
                Text("3. Copy its App Key into App key above, keep the environment on SIM, and sign in.")
                Text("4. Try orders on SIM (simulated money). For LIVE, Saxo asks you to create a live app once your account is funded; then switch the environment and sign in again.")
                Text("For a quick test on SIM, a 24-hour token from developer.saxo works without an app.")
                Link("developer.saxo", destination: URL(string: "https://www.developer.saxo/openapi/appmanagement")!)
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    func save(_ key: String) {
        guard let v = drafts[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
        model.setBrokerSecret(v, field: key, broker: config.id)
        drafts[key] = nil
    }

    func refreshSignedIn() async {
        guard let b = (try? model.broker(config.id)) as? any BrowserSignIn else { signedIn = nil; return }
        signedIn = await b.isSignedIn()
    }

    func test() async {
        busy = true
        defer { busy = false }
        for k in Array(drafts.keys) { save(k) }
        model.updateBroker(config)
        do {
            result = (true, try await model.broker(config.id).testConnection())
        } catch {
            result = (false, error.localizedDescription)
        }
    }

    func signIn() async {
        busy = true
        defer { busy = false }
        model.updateBroker(config)
        do {
            result = (true, try await model.signIn(broker: config.id))
        } catch is CancellationError {
        } catch {
            result = (false, error.localizedDescription)
        }
        await refreshSignedIn()
    }
}
