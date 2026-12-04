// SPDX-License-Identifier: Apache-2.0
// The Portfolio's Asset Mix & Risk pane: what each holding is made of (shares, bonds, gold,
// cash), the split of everything, the risk level that amounts to next to the one you chose, and
// what is kept at each bank or broker.
import Charts
import ShareWatchingCore
import SwiftUI

struct RiskView: View {
    @Environment(AppModel.self) private var model
    @State private var asking = false
    @State private var askResult: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let all = model.assetBreakdown
        let held = model.heldInstruments.sorted { $0.1 > $1.1 }
        let balances = model.cashBalances
        let cash = model.cashInBase(balances.byCurrency)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summary(all)
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text("What each holding holds").font(.headline)
                    Spacer()
                    askButton
                }
                Text("From your data provider where it knows the fund, else guessed from the name and type (a gold ETC is gold, a bond ETF bonds, \"60% Equity\" 60/40). Type a split to make it your own.")
                    .font(.caption).foregroundStyle(.secondary)
                if let askResult { Text(askResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                holdingsGrid(held, cash: balances.hasAccount ? cash.total : nil)
                if balances.hasAccount && !cash.missing.isEmpty {
                    Text("Cash in \(cash.missing.joined(separator: ", ")) is left out: no exchange rate to \(model.data.baseCurrency) yet.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Divider()
                banks
                Text("A rough guide from the split alone: Cautious is \(RiskLevel.cautious.band), Balanced \(RiskLevel.balanced.band), Growth \(RiskLevel.growth.band). It is not a bank's suitability test, and not financial advice.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: summary

    func summary(_ b: AssetBreakdown) -> some View {
        let s = model.baseSign + " "
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Asset mix").font(.headline)
                Spacer()
                if let level = b.level {
                    let mine = model.data.profile.risk
                    Text("Your mix: \(level.rawValue)").font(.headline).foregroundStyle(level == mine ? Color.primary : .orange)
                    Text("· your profile: \(mine.rawValue)").foregroundStyle(.secondary)
                        .help("Set in the Advisor's preferences")
                }
            }
            if b.total > 0 {
                Chart(AssetClass.allCases) { c in
                    BarMark(x: .value("Share", b.percent(c)), y: .value("", "Mix"))
                        .foregroundStyle(by: .value("Class", c.rawValue))
                }
                .chartForegroundStyleScale(domain: AssetClass.allCases.map(\.rawValue), range: AssetClass.allCases.map(color))
                .chartXScale(domain: 0...100)
                .chartYAxis(.hidden)
                .frame(height: 64)
                HStack(spacing: 24) {
                    ForEach(AssetClass.allCases) { c in
                        VStack(alignment: .leading) {
                            Text(c.rawValue).font(.caption).foregroundStyle(.secondary)
                            Text(pct(b.percent(c))).font(.title3.monospacedDigit())
                            Text(s + Fmt.money(b.amount(c))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                if let level = b.level, level != model.data.profile.risk {
                    Label("\(pct(b.growthPercent)) is in shares and gold: that is \(level.rawValue), while your profile says \(model.data.profile.risk.rawValue) (\(model.data.profile.risk.band)).",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Everything counts: the holdings at today's prices, the cash account and money held elsewhere (entered in the Allocation groups).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Nothing held yet: add transactions on the Positions pane.").foregroundStyle(.secondary)
            }
        }
    }

    /// Asks the data provider what the held funds hold (only offered when one can say).
    @ViewBuilder var askButton: some View {
        let askable = model.askableForMix
        if !askable.isEmpty {
            let missing = askable.filter { model.data.fundAllocations[$0.id] == nil }.count
            let names = Set(askable.compactMap { (try? model.provider($0.providerID))?.displayName }).sorted().joined(separator: ", ")
            Button(asking ? "Asking \(names)…" : missing > 0 ? "Ask \(names) (\(missing))" : "Ask \(names) Again") {
                asking = true
                Task {
                    let r = await model.askProviderForMixes(again: missing == 0)
                    asking = false
                    askResult = "Asked \(r.asked), got \(r.found)." + (r.errors.isEmpty ? "" : " " + r.errors.joined(separator: "; ") + ".")
                }
            }
            .disabled(asking)
            .help("One request per holding (EODHD counts 10 API calls each, and needs a plan with fundamentals). The answers are kept.")
        }
    }

    func color(_ c: AssetClass) -> Color {
        switch c {
        case .shares: .blue
        case .bonds: .teal
        case .gold: .yellow
        case .cash: .gray
        }
    }

    func pct(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0))) + "%" }

    // MARK: holdings

    func holdingsGrid(_ held: [(Instrument, Double)], cash: Double?) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Holding"); Text("Value")
                ForEach(AssetClass.allCases) { Text($0.rawValue + " %") }
                Text("")
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            ForEach(held, id: \.0.id) { inst, value in
                let own = model.data.assetMix[inst.id] != nil
                GridRow {
                    VStack(alignment: .leading) {
                        Text(inst.symbol).bold()
                        if !inst.name.isEmpty { Text(inst.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                    Text(model.baseSign + " " + Fmt.money(value)).monospacedDigit()
                    ForEach(AssetClass.allCases) { c in
                        TextField("", value: share(inst, c), format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 56).multilineTextAlignment(.trailing)
                    }
                    HStack(spacing: 6) {
                        if own {
                            Text("yours").font(.caption).foregroundStyle(.secondary)
                            Button("Undo") { model.data.assetMix[inst.id] = nil }.controlSize(.small)
                                .help("Back to the data provider's split, or the guess")
                        } else if case .provider(let f) = model.mixSource(inst) {
                            Text("from \(f.source), \(f.date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                            if f.other >= 1 {
                                Text("\(pct(f.other)) other: left out").font(.caption).foregroundStyle(.orange)
                                    .help("\(f.source) puts part of the fund under \"other\" (often commodities or derivatives): type the split if you know it")
                            }
                        } else {
                            Text("guessed").font(.caption).foregroundStyle(.secondary)
                            if let f = model.data.fundAllocations[inst.id], !f.usable {
                                Text("\(f.source): mostly \"other\"").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        if FundPage.applies(to: inst) {
                            Button("Look it up") {
                                Task { openURL(await model.fundPage(inst)) }
                            }
                            .buttonStyle(.link).font(.caption)
                            .help("Opens the fund's page on justETF in your browser: read its split there (Asset allocation, or the holdings for a gold ETC) and type it here. Finding the ISIN can take one API call at EODHD, once a session.")
                        }
                        let t = model.assetMix(inst).total
                        if t < 0.05 {
                            Text("all 0: counted as shares").font(.caption).foregroundStyle(.orange)
                        } else if abs(t - 100) > 0.05 {
                            Text("adds up to \(pct(t)): scaled to 100%").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            if let cash {
                GridRow {
                    Text("Cash account").bold()
                    Text(model.baseSign + " " + Fmt.money(cash)).monospacedDigit()
                    Text("—"); Text("—"); Text("—"); Text("100").monospacedDigit()
                    Text(cash < 0 ? "overdrawn: counted as 0" : "").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(model.data.allocation.filter { $0.outside > 0 }) { g in
                GridRow {
                    Text("\(g.name): held elsewhere").bold()
                    Text(model.baseSign + " " + Fmt.money(g.outside)).monospacedDigit()
                    ForEach(AssetClass.allCases) { c in Text(c == g.outsideClass ? "100" : "—").monospacedDigit() }
                    Text("change in the group (Allocation)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// One class's share of an instrument; typing it makes the split your own.
    func share(_ inst: Instrument, _ c: AssetClass) -> Binding<Double> {
        Binding(get: { model.assetMix(inst)[c] },
                set: { v in
                    var m = model.assetMix(inst)
                    guard abs(m[c] - max(0, min(100, v))) > 1e-9 else { return }  // leaving a field unchanged keeps the guess
                    m.set(c, to: v)
                    model.data.assetMix[inst.id] = m
                })
    }

    // MARK: banks

    var banks: some View {
        let list = model.bankHoldings
        let s = model.baseSign + " "
        return VStack(alignment: .leading, spacing: 8) {
            Text("By bank or broker").font(.headline)
            if list.isEmpty {
                Text("No transactions yet.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text("Bank or broker"); Text("Value")
                        ForEach(AssetClass.allCases) { Text($0.rawValue) }
                        Text("Mix"); Text("Holdings")
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    ForEach(list) { b in
                        GridRow {
                            Text(b.name).bold().foregroundStyle(b.id.isEmpty ? .secondary : .primary)
                            if let p = b.problem {
                                Text(p).font(.caption).foregroundStyle(.red).gridCellColumns(7)
                            } else {
                                Text(s + Fmt.money(b.value)).monospacedDigit()
                                    .help(b.cash.map { "Cash " + s + Fmt.money($0) + ($0 < 0 ? " (overdrawn: counted as 0)" : "") }
                                          ?? "No cash: no deposits or withdrawals are marked with this bank")
                                ForEach(AssetClass.allCases) { c in Text(pct(b.breakdown.percent(c))).monospacedDigit() }
                                Text(b.breakdown.level?.rawValue ?? "—")
                                Text(b.holdings.map(\.instrument.symbol).joined(separator: ", ")
                                     + (b.unpriced.isEmpty ? "" : " (not counted, no price or rate: " + b.unpriced.joined(separator: ", ") + ")"))
                                    .font(.caption).lineLimit(2)
                            }
                        }
                    }
                }
                if list.contains(where: { $0.id.isEmpty }) {
                    Text("Transactions without a bank are under \"Bank not said\": select them on the Positions pane and right-click → Bank or Broker.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.cashBalances.hasAccount {
                    Text("A bank's cash counts once deposits or withdrawals are marked with it; then it follows its deposits, withdrawals, buys and sells.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
