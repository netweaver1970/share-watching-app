// SPDX-License-Identifier: Apache-2.0
import AppKit
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    enum Tab: String { case providers, brokers, costs, advisor, sync, general }
    /// Kept so a button elsewhere (Trade → Brokers…) can open Settings on its tab.
    @AppStorage("settingsTab") private var tab = Tab.providers.rawValue

    var body: some View {
        TabView(selection: $tab) {
            ProvidersSettings().tabItem { Label("Data Providers", systemImage: "antenna.radiowaves.left.and.right") }.tag(Tab.providers.rawValue)
            BrokersSettings().tabItem { Label("Brokers", systemImage: "building.columns") }.tag(Tab.brokers.rawValue)
            CostsTaxSettings().tabItem { Label("Costs & Taxes", systemImage: "eurosign.circle") }.tag(Tab.costs.rawValue)
            AdvisorSettings().tabItem { Label("Advisor", systemImage: "sparkles") }.tag(Tab.advisor.rawValue)
            SyncSettings().tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }.tag(Tab.sync.rawValue)
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(Tab.general.rawValue)
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var cleared = false

    var body: some View {
        @Bindable var model = model
        Form {
            Stepper("Refresh quotes every \(model.data.refreshSeconds) s", value: $model.data.refreshSeconds, in: 2...3600, step: 5)
            Text("Each provider is also held to its own minimum poll interval.").font(.caption).foregroundStyle(.secondary)
            Picker("Portfolio cost method", selection: $model.data.costMethod) {
                ForEach(CostMethod.allCases) { Text($0.rawValue).tag($0) }
            }
            Section("Currency") {
                Picker("Base currency", selection: $model.data.baseCurrency) {
                    ForEach(Currencies.common, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Convert other currencies with ECB reference rates", isOn: $model.data.convertCurrencies)
                Text("Portfolio totals, rebalancing and the monthly plan are in the base currency. Rates are the European Central Bank's daily reference rates: free, no key, and no requests from your data provider's allowance. Capital gains tax always uses euro.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let d = model.fx?.latestDay {
                        Text("Rates of \(d.formatted(date: .abbreviated, time: .omitted)), \(model.fx!.days.count) days of history").foregroundStyle(.secondary)
                    } else {
                        Text("No rates loaded yet").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Update Rates") { Task { await model.refreshFX(force: true) } }
                }
            }
            HStack {
                Button("Clear bar cache") { Task { await model.clearBarCache(); cleared = true } }
                if cleared { Text("Cleared").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.data.refreshSeconds) { model.startRefreshing() }
    }
}

struct ProvidersSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var removing: String?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(model.data.providers) { c in
                        HStack {
                            Text(c.name)
                            Spacer()
                            if c.id == model.data.activeProviderID {
                                Image(systemName: "star.fill").foregroundStyle(.yellow).help("Default for new symbols")
                            }
                        }
                        .tag(c.id)
                    }
                }
                HStack {
                    Menu {
                        ForEach(ProviderRegistry.shared.allKinds, id: \.id) { k in
                            Button(k.name) { add(ProviderConfiguration(kind: k.id, name: k.name, http: k.id == ProviderRegistry.customHTTP ? CustomHTTPProfile() : nil,
                                                                       command: k.id == ProviderRegistry.command ? CommandProfile() : nil)) }
                        }
                        Divider()
                        Menu("From template") {
                            ForEach(ProviderTemplates.all, id: \.config.id) { t in
                                Button(t.config.name) { var c = t.config; c.id = UUID().uuidString; add(c) }
                            }
                        }
                        Button("Import profile…") { importProfile() }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Button {
                        removing = selected
                    } label: { Image(systemName: "minus") }
                        .buttonStyle(.borderless)
                        .disabled(selected == nil || selected == "demo")
                        .confirmationDialog("Remove \(model.config(removing ?? "")?.name ?? "this provider")?",
                                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                            Button("Remove", role: .destructive) {
                                if let s = removing { model.removeProvider(s); if selected == s { selected = nil } }
                                removing = nil
                            }
                        } message: {
                            let n = model.providerUse(removing ?? "")
                            Text((n > 0 ? "\(n) watch items, transactions or alerts use it and will have no prices. " : "")
                                 + "Its keys are removed from the Keychain and its stored prices from this Mac. "
                                 + "Export the profile first: importing it again brings it back for them (the key has to be entered again).")
                        }
                    Spacer()
                }
                .padding(6)
            }
            .frame(minWidth: 220, maxWidth: 280)

            Group {
                if let s = selected, let c = model.config(s) {
                    ProviderEditor(config: c).id(c.id)
                } else {
                    ContentUnavailableView("Choose a provider", systemImage: "antenna.radiowaves.left.and.right",
                                           description: Text("Add your own with +: a Custom HTTP / JSON API, your own program, or a template."))
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { selected = selected ?? model.data.activeProviderID }
    }

    func add(_ c: ProviderConfiguration) {
        model.updateProvider(c)
        selected = c.id
    }

    func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var c = try JSONDecoder.app.decode(ProviderConfiguration.self, from: Data(contentsOf: url))
            // A profile exported before its provider was removed comes back with its own id, so the
            // watch items and trades that used it have prices again; a copy next to it gets a new id.
            if model.config(c.id) != nil || c.id == "demo" { c.id = UUID().uuidString }
            add(c)
        } catch {
            showError("Could not import the profile", error)
        }
    }
}

struct ProviderEditor: View {
    @Environment(AppModel.self) private var model
    @State var config: ProviderConfiguration
    @State private var secretDrafts: [String: String] = [:]
    @State private var testResult: (ok: Bool, text: String)?
    @State private var testing = false

    var kind: ProviderKind? { ProviderRegistry.shared.kind(config.kind) }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $config.name)
                LabeledContent("Kind", value: kind?.name ?? config.kind)
                if let s = kind?.summary, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button(config.id == model.data.activeProviderID ? "Default provider" : "Make default") {
                        model.data.activeProviderID = config.id
                    }
                    .disabled(config.id == model.data.activeProviderID)
                    Button(testing ? "Testing…" : "Test connection") { Task { await test() } }.disabled(testing)
                    Button("Export profile…") { export() }
                }
                if let r = testResult {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle" : "xmark.octagon")
                        .foregroundStyle(r.ok ? .green : .red).textSelection(.enabled)
                }
            }

            let fields = ProviderRegistry.shared.fields(for: config)
            if !fields.isEmpty {
                Section("Settings") {
                    ForEach(fields) { f in
                        if f.secret {
                            let saved = model.hasSecret(field: f.key, provider: config.id)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    SecureField(f.label, text: Binding(get: { secretDrafts[f.key] ?? "" }, set: { secretDrafts[f.key] = $0 }),
                                                prompt: Text(saved ? "Type a new key to replace the saved one" : f.placeholder))
                                        .onSubmit { saveDraft(f.key) }
                                    Button("Save") { saveDraft(f.key) }
                                        .disabled((secretDrafts[f.key] ?? "").isEmpty)
                                    if saved {
                                        Button("Remove") { model.setSecret("", field: f.key, provider: config.id) }
                                    }
                                }
                                if !(secretDrafts[f.key] ?? "").isEmpty {
                                    Label("Not saved yet: press Return or Save", systemImage: "exclamationmark.circle")
                                        .font(.caption).foregroundStyle(.orange)
                                } else if saved {
                                    Label("\(f.label) saved in the Keychain", systemImage: "checkmark.seal.fill")
                                        .font(.caption).foregroundStyle(.green)
                                } else if !f.optional {
                                    Label("\(f.label) not set", systemImage: "xmark.circle")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            TextField(f.label, text: Binding(get: { config.values[f.key] ?? "" }, set: { config.values[f.key] = $0 }),
                                      prompt: Text(f.placeholder))
                        }
                    }
                }
            }

            Section("Quotes") {
                let minimum = (try? model.provider(config.id))?.capabilities.minPollSeconds ?? 30
                Picker("Refresh quotes", selection: Binding(
                    get: { config.values["pollSeconds"].flatMap(Int.init) ?? -1 },
                    set: { config.values["pollSeconds"] = $0 < 0 ? nil : String($0) })) {
                    Text("Default (every \(max(model.data.refreshSeconds, minimum)) s)").tag(-1)
                    ForEach([60, 300, 900, 1_800, 3_600].filter { $0 >= minimum }, id: \.self) { s in
                        Text(s < 60 ? "Every \(s) s" : "Every \(s / 60) min").tag(s)
                    }
                    Text("Only with ⌘R").tag(0)
                }
                Text("Every refresh costs requests from your plan. EODHD's free plan allows 20 a day: choose \"Only with ⌘R\" there. When the limit is reached, quotes pause until the next day by themselves.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if config.kind == ProviderRegistry.eodhd { APICallsSection(config: $config) }
            if config.kind == ProviderRegistry.saxoPrices { SaxoPricesSection(config: $config) }

            if config.http != nil { CustomHTTPEditor(profile: Binding($config.http)!, extraFields: $config.extraFields) }
            if config.command != nil { CommandEditor(profile: Binding($config.command)!) }
        }
        .formStyle(.grouped)
        .onChange(of: config) { model.updateProvider(config) }
    }

    func saveDraft(_ key: String) {
        guard let v = secretDrafts[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return }
        model.setSecret(v, field: key, provider: config.id)
        secretDrafts[key] = nil
    }

    func test() async {
        testing = true
        defer { testing = false }
        for k in Array(secretDrafts.keys) { saveDraft(k) }  // test with what was typed
        model.updateProvider(config)
        do {
            let p = try model.provider(config.id)
            testResult = (true, try await p.testConnection())
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = config.name.replacingOccurrences(of: "/", with: "-") + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Secrets are in the Keychain, never in the profile.
        do { try JSONEncoder.app.encode(config).write(to: url) } catch { showError("Could not export the profile", error) }
    }
}

struct CustomHTTPEditor: View {
    @Binding var profile: CustomHTTPProfile
    @Binding var extraFields: [ProviderField]
    @State private var newHeader = ""

    var body: some View {
        Section {
            TextField("Base URL", text: $profile.baseURL)
            KeyValueEditor(title: "Headers", values: $profile.headers, keyPrompt: "Authorization", valuePrompt: "Bearer {apiKey}")
            Text("Placeholders: {symbol} {symbols} {query} {interval} {from} {to} {apiKey} and any extra field below.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("HTTP") }

        Section("Bars") {
            TextField("URL template", text: $profile.barsURLTemplate)
            Picker("{from} / {to} format", selection: $profile.rangeFormat) {
                ForEach(TimeFormat.allCases.filter { $0 != .auto }) { Text($0.rawValue).tag($0) }
            }
            IntervalNamesEditor(names: $profile.intervalNames)
            Picker("Response layout", selection: $profile.bars.layout) {
                ForEach(CustomHTTPProfile.Layout.allCases) { Text($0.rawValue).tag($0) }
            }
            TextField("Path to the bars", text: $profile.bars.listPath, prompt: Text("$ = the whole response, e.g. data.values"))
            HStack {
                if profile.bars.layout != .keyedByTime { TextField("Time", text: $profile.bars.time) }
                TextField("Open", text: $profile.bars.open)
                TextField("High", text: $profile.bars.high)
                TextField("Low", text: $profile.bars.low)
                TextField("Close", text: $profile.bars.close)
                TextField("Volume", text: $profile.bars.volume)
            }
            Picker("Time format", selection: $profile.bars.timeFormat) {
                ForEach(TimeFormat.allCases) { Text($0.rawValue).tag($0) }
            }
            TextField("Test symbol", text: $profile.testSymbol)
        }

        Section("Quotes (optional — without, the last daily bars are used)") {
            TextField("URL template", text: $profile.quotes.urlTemplate, prompt: Text("/quote?symbol={symbol}  or  /quotes?symbols={symbols}"))
            TextField("Path to the quote(s)", text: $profile.quotes.listPath)
            HStack {
                TextField("Symbol", text: $profile.quotes.symbol)
                TextField("Price", text: $profile.quotes.price)
                TextField("Previous close", text: $profile.quotes.previousClose)
                TextField("Time", text: $profile.quotes.time)
            }
            Picker("Time format", selection: $profile.quotes.timeFormat) {
                ForEach(TimeFormat.allCases) { Text($0.rawValue).tag($0) }
            }
            Stepper("Poll at most every \(profile.minPollSeconds) s", value: $profile.minPollSeconds, in: 1...3600)
        }

        Section("Search (optional)") {
            TextField("URL template", text: $profile.search.urlTemplate, prompt: Text("/search?q={query}"))
            TextField("Path to the results", text: $profile.search.listPath)
            HStack {
                TextField("Symbol", text: $profile.search.symbol)
                TextField("Name", text: $profile.search.name)
                TextField("Exchange", text: $profile.search.exchange)
                TextField("Currency", text: $profile.search.currency)
                TextField("Type", text: $profile.search.type)
            }
        }

        ExtraFieldsEditor(fields: $extraFields)
    }
}

struct CommandEditor: View {
    @Binding var profile: CommandProfile

    var body: some View {
        Section {
            HStack {
                TextField("Executable", text: $profile.executable)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK, let url = panel.url { profile.executable = url.path }
                }
            }
            TextField("Fixed arguments (one per line)", text: Binding(get: { profile.arguments.joined(separator: "\n") },
                                                                      set: { profile.arguments = $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }),
                      axis: .vertical)
                .lineLimit(1...4)
            Text("e.g. executable /usr/bin/python3 with argument ~/my_provider.py. The program is called with "
                 + "`search <query>`, `bars <symbol> <interval> <from> <to>` or `quotes <symbols…>` and prints JSON. "
                 + "Settings arrive as SWA_<FIELD> environment variables. See Examples/command-provider.py.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Program") }

        Section("Capabilities") {
            HStack {
                ForEach(BarInterval.allCases) { iv in
                    Toggle(iv.rawValue, isOn: Binding(get: { profile.intervals.contains(iv) },
                                                      set: { if $0 { profile.intervals.insert(iv) } else { profile.intervals.remove(iv) } }))
                        .toggleStyle(.checkbox)
                }
            }
            Toggle("Supports search", isOn: $profile.supportsSearch)
            Stepper("Poll at most every \(profile.minPollSeconds) s", value: $profile.minPollSeconds, in: 1...3600)
            Stepper("Timeout \(Int(profile.timeoutSeconds)) s", value: $profile.timeoutSeconds, in: 5...300, step: 5)
        }
    }
}

struct IntervalNamesEditor: View {
    @Binding var names: [BarInterval: String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Intervals the API serves, and its name for each ({interval}); leave empty if not served")
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading) {
                GridRow {
                    ForEach(BarInterval.allCases) { Text($0.rawValue).font(.caption.bold()) }
                }
                GridRow {
                    ForEach(BarInterval.allCases) { iv in
                        TextField("", text: Binding(get: { names[iv] ?? "" }, set: { names[iv] = $0.isEmpty ? nil : $0 }))
                            .frame(minWidth: 44)
                    }
                }
            }
        }
    }
}

struct KeyValueEditor: View {
    let title: String
    @Binding var values: [String: String]
    var keyPrompt = "", valuePrompt = ""
    @State private var newKey = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(values.keys.sorted(), id: \.self) { k in
                HStack {
                    Text(k).frame(width: 140, alignment: .leading)
                    TextField("", text: Binding(get: { values[k] ?? "" }, set: { values[k] = $0 }))
                    Button { values[k] = nil } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Header name", text: $newKey, prompt: Text(keyPrompt)).frame(width: 140)
                Button("Add header") { values[newKey] = valuePrompt; newKey = "" }.disabled(newKey.isEmpty)
            }
        }
    }
}

struct ExtraFieldsEditor: View {
    @Binding var fields: [ProviderField]
    @State private var key = ""
    @State private var secret = false

    var body: some View {
        Section("Extra fields") {
            Text("Add your own settings, used as {key} in URLs and headers. Secret ones go to the Keychain.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(fields) { f in
                HStack {
                    Text("{\(f.key)}").monospaced()
                    if f.secret { Image(systemName: "lock") }
                    Spacer()
                    Button { fields.removeAll { $0.key == f.key } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Key", text: $key)
                Toggle("Secret", isOn: $secret).toggleStyle(.checkbox)
                Button("Add") {
                    fields.append(ProviderField(key: key, label: key, secret: secret, optional: true))
                    key = ""
                }
                .disabled(key.isEmpty || key == "apiKey" || fields.contains { $0.key == key })
            }
        }
    }
}

struct CostsTaxSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var restoringTariffs = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Capital gains tax") {
                LabeledContent("Rate") { TextField("", value: $model.data.taxRules.rate, format: .percent).frame(width: 80) }
                LabeledContent("Allowance per taxpayer per year (€)") { TextField("", value: $model.data.taxRules.baseExemption, format: .number).frame(width: 100) }
                LabeledContent("Carry-forward per unused year (€)") { TextField("", value: $model.data.taxRules.carryForwardPerYear, format: .number).frame(width: 100) }
                LabeledContent("Maximum allowance (€)") { TextField("", value: $model.data.taxRules.maxExemption, format: .number).frame(width: 100) }
                LabeledContent("First taxed year") { TextField("", value: $model.data.taxRules.firstYear, format: .number.grouping(.never)).frame(width: 80) }
                Stepper("Taxpayers on this account: \(model.data.taxRules.taxpayers)", value: $model.data.taxRules.taxpayers, in: 1...4)
                Button("Reset to the 2026 rules") { model.data.taxRules = CapitalGainsRules() }
            }
            Section {
                Picker("Your main bank or broker", selection: $model.data.activeTariffID) {
                    ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                }
                ForEach(model.data.tariffs) { t in
                    DisclosureGroup(t.name) {
                        TariffEditor(tariff: $model.data.tariffs.element(t.id, fallback: t))
                        if !BrokerTariff.alwaysPresent.contains(t.id) {
                            let uses = model.bankUses(t.id)
                            Button("Remove \(t.name)", role: .destructive) { model.removeBank(t.id) }
                                .disabled(!uses.isEmpty)
                                .help(uses.isEmpty ? "Remove this bank or broker" : "Still used by " + uses.joined(separator: ", "))
                        }
                    }
                }
                HStack {
                    Button("Add Bank or Broker") { model.addBank(name: "My bank") }
                    Button("Restore Built-in Banks") { restoringTariffs = true }
                        .confirmationDialog("Restore the built-in banks and brokers?", isPresented: $restoringTariffs) {
                            Button("Restore") { model.restoreBuiltInBanks() }
                        } message: { Text("Your changes to their prices are replaced; banks you added stay.") }
                }
            } header: {
                Text("Banks and brokers")
            } footer: {
                Text("One list for the whole app: cost estimates, the plan, rebalancing, connections in Settings → Brokers, and the bank of each transaction.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct TariffEditor: View {
    @Binding var tariff: BrokerTariff

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $tariff.name)
            TextField("Website", text: Binding(get: { tariff.website ?? "" }, set: { tariff.website = $0 }), prompt: Text("https://… (opened by its order ticket)"))
            if !tariff.note.isEmpty { Text(tariff.note).font(.caption).foregroundStyle(.secondary) }
            if let u = URL(string: tariff.source), !tariff.source.isEmpty { Link("Tariff source", destination: u).font(.caption) }
            HStack {
                Text("Currency conversion fee (%)")
                TextField("", value: $tariff.fxFeePercent, format: .number, prompt: Text("unknown"))
                    .labelsHidden().frame(width: 90)
                Text("leave empty if unknown").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Venue.allCases) { v in
                VenueTiers(venue: v, tiers: Binding(get: { tariff.venues[v] }, set: { tariff.venues[v] = $0 }))
            }
            Text("A venue without tiers falls back to \"Other\"; with neither, the broker shows no price for it. "
                 + "Fee per tier = fixed + per block × number of started blocks + percent of the amount, and at least the minimum.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct VenueTiers: View {
    let venue: Venue
    @Binding var tiers: [CommissionTier]?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(venue.rawValue).bold()
                Spacer()
                if tiers == nil {
                    Button("Add prices") { tiers = [CommissionTier(upTo: nil)] }
                } else {
                    Button("Add tier") { tiers?.append(CommissionTier(upTo: nil)) }
                    Button("Remove venue") { tiers = nil }
                }
            }
            if let list = tiers {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    GridRow {
                        Group {
                            Text("Up to (€)"); Text("Fixed (€)"); Text("Per block (€)"); Text("Block (€)"); Text("% of amount"); Text("At least (€)")
                        }
                        .lineLimit(1).fixedSize()
                        Text("")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(list.indices, id: \.self) { i in
                        GridRow {
                            TextField("", value: tier(i).upTo, format: .number, prompt: Text("no limit")).labelsHidden().frame(width: 80)
                            TextField("", value: tier(i).fixed, format: .number).labelsHidden().frame(width: 70)
                            TextField("", value: tier(i).perBlock, format: .number).labelsHidden().frame(width: 80)
                            TextField("", value: tier(i).blockSize, format: .number).labelsHidden().frame(width: 80)
                            TextField("", value: tier(i).percent, format: .number).labelsHidden().frame(width: 80)
                            TextField("", value: tier(i).minimum, format: .number, prompt: Text("none")).labelsHidden().frame(width: 80)
                            Button { if tiers?.indices.contains(i) == true { tiers?.remove(at: i) }; if tiers?.isEmpty == true { tiers = nil } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Tier i, safe after a removal (the grid may read a row once more after it is gone).
    func tier(_ i: Int) -> Binding<CommissionTier> {
        Binding(get: { tiers.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? CommissionTier(upTo: nil) },
                set: { v in if tiers?.indices.contains(i) == true { tiers?[i] = v } })
    }
}

/// The language models the advisor may ask: one key per provider, kept in the Keychain.
struct AdvisorSettings: View {
    @Environment(AppModel.self) private var model
    @State private var drafts: [LLMKind: String] = [:]
    @State private var failed: LLMKind?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Ask", selection: $model.data.llm.kind) { ForEach(LLMKind.allCases) { Text($0.rawValue).tag($0) } }
                Text("The advisor's own checks need nothing here. A language model gives a second opinion on the same facts: pick one and add its API key. Calls are billed to your key by the provider.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(LLMKind.allCases) { k in
                Section(k.rawValue) {
                    TextField("Model", text: Binding(get: { model.data.llm.models[k.rawValue] ?? "" },
                                                     set: { model.data.llm.models[k.rawValue] = $0 }),
                              prompt: Text(k.defaultModel))
                    if k.needsKey {
                        let saved = model.hasLLMKey(k)
                        HStack {
                            SecureField("API key", text: Binding(get: { drafts[k] ?? "" }, set: { drafts[k] = $0 }),
                                        prompt: Text(saved ? "Type a new key to replace the saved one" : "Paste your key"))
                                .onSubmit { save(k) }
                            Button("Save") { save(k) }.disabled((drafts[k] ?? "").isEmpty)
                            if saved { Button("Remove") { _ = model.setLLMKey("", for: k) } }
                        }
                        if failed == k {
                            Label("Could not write the key to the Keychain", systemImage: "xmark.octagon").font(.caption).foregroundStyle(.red)
                        } else if !(drafts[k] ?? "").isEmpty {
                            Label("Not saved yet: press Return or Save", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                        } else if saved {
                            Label("Key saved in the Keychain", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                        }
                    } else {
                        TextField("Address", text: $model.data.llm.ollamaURL)
                    }
                    if let url = URL(string: k.keyPage) {
                        Link(k.needsKey ? "Get a key…" : "Get Ollama…", destination: url).font(.caption)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    func save(_ k: LLMKind) {
        guard let v = drafts[k], !v.isEmpty else { return }
        failed = model.setLLMKey(v, for: k) ? nil : k
        drafts[k] = nil
    }
}

/// EODHD: the daily allowance and the reserve kept for what you open.
struct APICallsSection: View {
    @Environment(AppModel.self) private var model
    @Binding var config: ProviderConfiguration

    var reserve: Binding<Double> {
        Binding(get: { config.values["reservePercent"].flatMap(Double.init) ?? 10 },
                set: { config.values["reservePercent"] = $0 == 10 ? nil : String($0) })
    }

    var body: some View {
        Section("API calls") {
            Picker("Keep in reserve", selection: reserve) {
                ForEach([0.0, 5, 10, 20, 30], id: \.self) { v in Text("\(Int(v))% of the daily allowance").tag(v) }
            }
            if let b = model.apiBudgets[config.id], b.known {
                Text(BudgetBadge.details(b, pacing: model.pacing[config.id])).font(.caption).foregroundStyle(.secondary)
            }
            Text("Requests are planned by priority: what you open first, then the pages you are on, exchange rates, price refreshes and background checks (alerts, triggers). Identical requests share one answer, calls are paced under the per-minute limit, and price refreshes and background checks stop when only the reserve is left. Price refreshes are spread over the trading hours left, so the calls last until the allowance resets: a listing is refreshed while its market is open, once after its close, and not at night or at the weekend.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A plain error message for file actions started from a panel.
@MainActor func showError(_ title: String, _ error: Error) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = error.localizedDescription
    a.alertStyle = .warning
    a.runModal()
}

/// The Saxo price source: which Saxo connection it reads through, and which instruments take
/// their prices from it.
struct SaxoPricesSection: View {
    @Environment(AppModel.self) private var model
    @Binding var config: ProviderConfiguration
    @State private var signedIn: Bool?
    @State private var candidates: [String: [PriceRoute]] = [:]
    @State private var finding: Set<String> = []
    @State private var note: String?

    var connections: [BrokerConfiguration] { model.data.brokers.filter { $0.kind == BrokerRegistry.saxo } }
    var instruments: [Instrument] { model.knownInstruments.filter { $0.providerID != config.id } }

    var body: some View {
        Section("Saxo connection") {
            if connections.isEmpty {
                Text("Add a Saxo connection under Brokers and sign in: the prices come through it. A SIM (test) connection linked to your live account on developer.saxo gets delayed prices for everything the live account can trade, and can't trade real money.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Connection", selection: Binding(get: { config.values["connection"] ?? "" },
                                                       set: { config.values["connection"] = $0.isEmpty ? nil : $0 })) {
                    Text("Automatic (a SIM connection first)").tag("")
                    ForEach(connections) { Text($0.name).tag($0.id) }
                }
                if let c = model.saxoPriceConnection(config) {
                    Label(signedIn == nil ? "Checking \(c.name)…" : signedIn! ? "Signed in to \(c.name)" : "Not signed in to \(c.name): sign in under Brokers",
                          systemImage: signedIn == true ? "checkmark.seal.fill" : "person.crop.circle.badge.questionmark")
                        .font(.caption).foregroundStyle(signedIn == true ? .green : .secondary)
                }
                Text("Read-only: this source only asks for instruments, prices and price history. Saxo has no daily allowance, only a limit per minute.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: model.saxoPriceConnection(config)?.id) { await checkSignIn() }

        Section("Prices from Saxo") {
            HStack {
                Text("Instruments you hold or watch keep their own data; only their prices come from Saxo.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(finding.isEmpty ? "Find All at Saxo" : "Finding…") { Task { await findAll() } }
                    .disabled(!finding.isEmpty || signedIn != true)
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            ForEach(instruments, id: \.id) { inst in row(inst) }
        }
    }

    @ViewBuilder func row(_ inst: Instrument) -> some View {
        let route = model.data.priceRoutes[inst.id].flatMap { $0.providerID == config.id ? $0 : nil }
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading) {
                Text(inst.symbol).bold()
                if !inst.name.isEmpty { Text(inst.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(width: 220, alignment: .leading)
            if let route {
                Label(route.label, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green).lineLimit(1)
            } else if let other = model.data.priceRoutes[inst.id] {
                Text("prices from \(model.config(other.providerID)?.name ?? "another source")").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("prices from \(model.config(inst.providerID)?.name ?? inst.providerID)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if finding.contains(inst.id) { ProgressView().controlSize(.small) }
            let options = candidates[inst.id] ?? []
            if !options.isEmpty {
                Menu(route == nil ? "Choose…" : "Change") {
                    ForEach(options, id: \.symbol) { r in Button(r.label) { model.setPriceRoute(inst, r) } }
                }
                .fixedSize()
            } else if route == nil {
                Button("Find") { Task { await find(inst, apply: false) } }.disabled(signedIn != true || finding.contains(inst.id))
            }
            if route != nil { Button("Stop") { model.setPriceRoute(inst, nil) } }
        }
    }

    func checkSignIn() async {
        signedIn = nil
        guard let c = model.saxoPriceConnection(config), let b = try? model.broker(c.id) as? (any BrowserSignIn) else { signedIn = false; return }
        signedIn = await b.isSignedIn()
    }

    /// Saxo's listings of an instrument (by its ISIN when known); the best first. `apply` takes the
    /// best when its code is the same.
    @discardableResult
    func find(_ inst: Instrument, apply: Bool) async -> Bool {
        guard let p = try? model.provider(config.id) as? SaxoPriceProvider else { note = "Sign in to the Saxo connection first."; return false }
        finding.insert(inst.id)
        defer { finding.remove(inst.id) }
        let isin = model.data.costInfo(for: inst).isin ?? ISIN.find(in: inst.name)
        do {
            let found = try await p.matches(for: inst, isin: isin)
            let routes = found.map { c, k in
                PriceRoute(providerID: config.id, symbol: k.symbol,
                           label: [c.symbol, c.exchange, c.currency, c.name].filter { !$0.isEmpty }.joined(separator: " · "))
            }
            candidates[inst.id] = routes
            let code = (inst.symbol.split(separator: ".").first.map(String.init) ?? inst.symbol).lowercased()
            if apply, let best = found.first, isin != nil || best.0.symbol.split(separator: ":").first.map({ $0.lowercased() == code }) == true {
                model.setPriceRoute(inst, routes[0])
                return true
            }
            if routes.isEmpty { note = "\(inst.symbol): not found at Saxo." }
        } catch {
            note = "\(inst.symbol): \(error.localizedDescription)"
        }
        return false
    }

    func findAll() async {
        note = nil
        var set = 0, open = 0
        for inst in instruments where model.data.priceRoutes[inst.id] == nil {
            if await find(inst, apply: true) { set += 1 } else if !(candidates[inst.id] ?? []).isEmpty { open += 1 }
        }
        note = "\(set) now take their prices from Saxo." + (open > 0 ? " \(open) to choose yourself (Choose…)." : "")
    }
}
