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
                        ConnectionChoices { selected = $0 }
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
                                           description: Text("Add one with +: the practice broker to try things, or one of your banks and brokers (Settings → Costs & Taxes lists them), with the ways the app can connect to it."))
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
    @State private var signOutFailed = false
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
                Picker("Bank or broker", selection: Binding(get: { config.bankID ?? "" }, set: { config.bankID = $0.isEmpty ? nil : $0 })) {
                    Text("None: costs as at your main bank (\(model.data.activeTariff.name))").tag("")
                    ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                }
                Text("Its costs are estimated with this bank's prices, and executions booked in the Portfolio are marked as bought or sold there.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Add executions to the Portfolio", isOn: $config.addToPortfolio)
                if let caps = (try? model.broker(config.id))?.capabilities {
                    Text(caps.practice ? "Practice money: leave this off to keep practice trades out of your Portfolio and tax figures."
                         : "Each execution becomes a Buy or Sell in the Portfolio, with the broker's price and fees (or the estimate when the broker doesn't report them).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if signsIn { signInSection }
            if let h = kind?.help { helpSection(h) }
        }
        .formStyle(.grouped)
        .onChange(of: config) { model.updateBroker(config) }
        .task(id: model.secretsRevision) { await refreshSignedIn() }
    }

    func label(_ key: String) -> String { kind?.choiceLabels[key] ?? key }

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

    var missingForSignIn: [String] {
        (kind?.signInRequires ?? []).filter { (config.values[$0] ?? "").isEmpty }
            .map { k in kind?.fields.first { $0.key == k }?.label ?? k }
    }

    /// The redirect the app sends, without its port (the port is picked when signing in).
    var redirectShown: String? {
        guard kind?.fields.contains(where: { $0.key == "redirect" }) == true else { return nil }
        // What the sign-in really sends: the broker's redirect path on localhost.
        guard let b = (try? model.broker(config.id)) as? any BrowserSignIn else { return nil }
        return "http://localhost" + (b.redirectTemplate.path.isEmpty ? "/" : b.redirectTemplate.path)
    }

    /// The app catches the sign-in on this Mac over plain http: an https redirect can never match.
    var redirectWarning: String? {
        guard let r = redirectShown, let typed = config.values["redirect"], !typed.isEmpty else { return nil }
        let u = URL(string: typed)
        guard u?.scheme?.lowercased() != "http" || (u?.host() ?? "").lowercased() != "localhost" else { return nil }
        return "This address can't be used: the app catches the sign-in on this Mac over plain http, so it sends \(r) instead. The app registration on the broker's developer site must list that; you can clear this field."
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
                        .disabled(busy || (kind?.signInRequires ?? []).contains { (config.values[$0] ?? "").isEmpty })
                        .help(missingForSignIn.isEmpty ? "" : "Fill in " + missingForSignIn.joined(separator: ", ") + " first")
                    if signedIn == true { Button("Sign Out") { Task { await signOut() } } }
                }
            }
            if signOutFailed && signedIn == true {
                Label("Still signed in: the Keychain kept the session. Open Keychain Access, delete the item “\(config.secretAccount("session"))” or “\(config.secretAccount("session.live"))”, and look again.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let w = redirectWarning {
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.signingIn == config.id, let r = redirectShown {
                Text("If the browser says the redirect is not registered: the app registration on the broker's developer site must list \(r) exactly (any port is accepted).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("You sign in on \(config.name)'s own page in your browser; the app never sees your password. It keeps the session in the Keychain and renews it while you use it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    func helpSection(_ h: BrokerHelp) -> some View {
        Section(h.title) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(h.steps, id: \.self) { Text($0) }
                if let u = h.link { Link(h.linkLabel.isEmpty ? (u.host() ?? u.absoluteString) : h.linkLabel, destination: u) }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    func save(_ key: String) {
        guard let v = drafts[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
        model.setBrokerSecret(v, field: key, broker: config.id)
        drafts[key] = nil
    }

    func signOut() async {
        await model.signOut(broker: config.id)
        await refreshSignedIn()
        signOutFailed = signedIn == true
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

/// The menu items to add a connection: the practice broker, then every bank and broker of the
/// one list, each with the ways to connect to it. Used wherever a connection is added.
struct ConnectionChoices: View {
    @Environment(AppModel.self) private var model
    var added: (String) -> Void

    var body: some View {
        Section("Practice money") {
            ForEach(model.practiceChoices) { c in
                Button(c.name) { added(model.addBroker(kind: c.kind, preset: c.preset)) }
            }
        }
        Section("Your banks and brokers") {
            ForEach(model.data.tariffs) { bank in
                let choices = model.connectionChoices(for: bank)
                if choices.count == 1, let c = choices.first {
                    Button(c.name) { added(model.addBroker(kind: c.kind, preset: c.preset)) }
                } else {
                    Menu(bank.name) {
                        ForEach(choices) { c in Button(c.name) { added(model.addBroker(kind: c.kind, preset: c.preset)) } }
                    }
                }
            }
        }
    }
}
