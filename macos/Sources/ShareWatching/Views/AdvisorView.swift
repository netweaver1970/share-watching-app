// SPDX-License-Identifier: Apache-2.0
// The advisor page: your preferences, what the app's own checks suggest, and (optionally) a
// second opinion from a language model on the same facts. Suggestions only: you decide.
import ShareWatchingCore
import SwiftUI

struct AdvisorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var contexts: [String: MarketContext] = [:]
    @State private var asking = false
    @State private var reply: AdvisorReply?
    @State private var replyModel = ""
    @State private var replyAt: Date?
    @State private var error: String?
    @State private var showPrompt = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        let snapshot = model.advisorSnapshot(contexts: contexts)
        let rules = AdvisorRules.suggestions(snapshot, profile: model.data.profile)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Advisor").font(.title2.bold())
                Text("Next steps from your portfolio, target mix, monthly plan, tax allowance and the preferences below. The app's own checks always run; a language model can give a second opinion.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                preferences
                section("From the app's checks", systemImage: "checklist") {
                    ForEach(rules) { SuggestionCard(s: $0, currency: snapshot.baseCurrency) }
                }
                aiSection(snapshot, rules: rules)
                Text("Not financial advice. The app and the model only see the figures shown here and can be wrong; check prices, costs and taxes before you trade. You decide and place the orders yourself.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .navigationTitle("Advisor")
        .task(id: snapshot.holdings.map(\.id)) { await loadContexts(snapshot.holdings) }
        .onDisappear { task?.cancel() }
    }

    // MARK: preferences

    var preferences: some View {
        @Bindable var model = model
        let p = $model.data.profile
        return GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow {
                    Text("Risk")
                    Picker("", selection: p.risk) { ForEach(RiskLevel.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 280)
                }
                GridRow {
                    Text("Money needed in")
                    HStack {
                        TextField("", value: p.horizonYears, format: .number).frame(width: 50).multilineTextAlignment(.trailing)
                        Stepper("", value: p.horizonYears, in: 0...60).labelsHidden()
                        Text("years")
                    }
                }
                GridRow {
                    Text("Cash to invest now")
                    HStack {
                        Text(model.baseSign)
                        TextField("", value: p.cashToInvest, format: .number).frame(width: 100)
                        Text("on top of the monthly plan").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Largest holding")
                    HStack {
                        TextField("", value: p.maxPosition, format: .number).frame(width: 50).multilineTextAlignment(.trailing)
                        Text("% of the portfolio · flag a drift over")
                        TextField("", value: p.driftBand, format: .number).frame(width: 40).multilineTextAlignment(.trailing)
                        Text("points")
                    }
                }
                GridRow {
                    Text("")
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Rebalance with new money rather than by selling", isOn: p.avoidSelling)
                        Toggle("Suggest using the yearly tax-free allowance (sell and buy back)", isOn: p.useTaxAllowance)
                    }
                }
                GridRow(alignment: .top) {
                    Text("In your own words")
                    VStack(alignment: .leading, spacing: 3) {
                        TextEditor(text: p.notes)
                            .font(.body).frame(height: 56)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
                        Text("Goals, things to avoid, how you feel about risk. Only the language model reads this.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(6)
        } label: { Label("Your preferences", systemImage: "person.crop.circle") }
    }

    // MARK: language model

    func aiSection(_ snapshot: AdvisorSnapshot, rules: [AdvisorSuggestion]) -> some View {
        @Bindable var model = model
        let kind = model.data.llm.kind
        let ready = !kind.needsKey || model.hasLLMKey(kind)
        return section("Second opinion from a language model", systemImage: "sparkles") {
            HStack {
                Picker("", selection: $model.data.llm.kind) { ForEach(LLMKind.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().frame(width: 190)
                Text(model.data.llm.model(kind)).font(.callout.monospaced()).foregroundStyle(.secondary)
                Spacer()
                if asking {
                    ProgressView().controlSize(.small)
                    Button("Stop") { task?.cancel(); asking = false }
                } else if ready {
                    Button("Ask \(kind == .anthropic ? "Claude" : kind.rawValue)") { ask(snapshot, rules: rules) }
                        .buttonStyle(.borderedProminent)
                        .disabled(snapshot.holdings.isEmpty)
                } else {
                    Button("Add an API key…") { openSettings() }
                }
            }
            Text(kind == .ollama
                 ? "Runs on this Mac through Ollama: nothing leaves your computer."
                 : "Sends your holdings, amounts, targets, plan, tax figures and preferences to \(kind.rawValue) (no names or account numbers). Their terms apply; API calls are billed to your key.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("What is sent", isExpanded: $showPrompt) {
                ScrollView {
                    Text(AdvisorPrompt.user(snapshot, profile: model.data.profile, rules: rules))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 200)
            }
            .font(.callout)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if asking { Text("Thinking it over… this can take a minute.").foregroundStyle(.secondary) }
            if let reply {
                if !reply.summary.isEmpty {
                    Text(reply.summary).fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach(reply.suggestions) { SuggestionCard(s: $0, currency: snapshot.baseCurrency) }
                if !reply.cautions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Check").font(.headline)
                        ForEach(reply.cautions, id: \.self) { Label($0, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true) }
                    }
                }
                if let replyAt {
                    Text("Answered by \(replyModel) at \(replyAt.formatted(date: .omitted, time: .shortened)).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func ask(_ s: AdvisorSnapshot, rules: [AdvisorSuggestion]) {
        error = nil
        asking = true
        task = Task {
            defer { asking = false }
            do {
                let r = try await model.askAdvisor(s, rules: rules)
                guard !Task.isCancelled else { return }
                reply = r.reply
                replyModel = r.model
                replyAt = .now
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func section<C: View>(_ title: String, systemImage: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage).font(.headline)
            content()
        }
    }

    func loadContexts(_ hs: [AdvisorHolding]) async {
        for h in hs where contexts[h.id] == nil {
            guard let inst = model.instrument(h.id),
                  let bars = try? await RequestPriority.$current.withValue(.backfill, operation: { try await model.dailyBars(inst) }), !bars.isEmpty,
                  let c = ContextAnalysis.context(bars, livePrice: model.quotes[h.id]?.price) else { continue }
            contexts[h.id] = c
        }
    }
}

struct SuggestionCard: View {
    var s: AdvisorSuggestion
    var currency: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.title3).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(s.action.rawValue.uppercased()).font(.caption2.bold()).foregroundStyle(color)
                    Text(s.title).bold()
                    Spacer()
                    if let a = s.amount, a > 0 {
                        Text(Currencies.symbol(currency) + " " + Fmt.money(a)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if let u = s.units, u > 0 { Text("\(u.formatted()) units").monospacedDigit().foregroundStyle(.secondary) }
                }
                if !s.reason.isEmpty {
                    Text(s.reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    }

    var icon: String {
        switch s.action {
        case .buy: "plus.circle.fill"
        case .sell: "minus.circle.fill"
        case .hold: "pause.circle.fill"
        case .review: "eye.circle.fill"
        case .info: "info.circle.fill"
        }
    }

    var color: Color {
        switch s.action {
        case .buy: .green
        case .sell: .red
        case .hold: .blue
        case .review: .orange
        case .info: .secondary
        }
    }
}
