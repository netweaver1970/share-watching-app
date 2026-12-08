// SPDX-License-Identifier: Apache-2.0
// Evidence for decisions, not signals: what a buying rhythm costs, what the funds hold together,
// and what the price history says about holding for a while.
import AppKit
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: how often to buy

struct RhythmSection: View {
    @Environment(AppModel.self) private var model
    func money(_ v: Double) -> String { model.baseSign + " " + v.formatted(.number.precision(.fractionLength(0))) }
    let monthly: Double
    @State private var tariffID: String?

    /// The funds a purchase goes to: the target mix, else what you hold.
    var funds: [(Instrument, Double)] {
        let t = model.effectiveTargets.filter { $0.value > 0 }.compactMap { id, w in model.instrument(id).map { ($0, w) } }
        if !t.isEmpty { return t }
        return model.heldInstruments.filter { !$0.0.isCash && $0.1 > 0 }
    }

    var tariff: BrokerTariff { model.data.tariffs.first { $0.id == tariffID } ?? model.planTariff }

    var body: some View {
        let info = { (i: Instrument) in model.data.costInfo(for: i) }
        let options = BuyingRhythm.options(monthly: monthly, funds: funds, tariff: tariff, info: info)
        let best = options.min { $0.costPercent < $1.costPercent }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("How often to buy").font(.headline)
                Spacer()
                Picker("Broker", selection: Binding(get: { tariff.id }, set: { tariffID = $0 })) {
                    ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                }
                .frame(width: 220)
            }
            Text("What \(model.baseSign) \(monthly.formatted()) a month loses to costs at \(tariff.name), by how often you buy and whether each purchase is spread over \(funds.count == 1 ? "the fund" : "all \(funds.count) funds") or goes into one of them in turn. Fixed and minimum fees weigh on small orders; buying less often lowers them but leaves money waiting.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if options.isEmpty {
                Text("Set a target mix (Rebalance) or hold funds to see this.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text("How often").gridColumnAlignment(.leading)
                        Text("Each time").gridColumnAlignment(.leading)
                        Text("Orders a year"); Text("Order"); Text("Costs a year"); Text("Of what you invest"); Text("Money waits")
                    }
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(options) { o in
                        GridRow {
                            Text(o.label)
                            Text(o.spread ? (funds.count == 1 ? "the fund" : "all funds") : "one fund")
                            Text("\(o.ordersPerYear)")
                            Text(money(o.orderSize))
                            Text(money(o.costPerYear) + (o.complete ? "" : "*"))
                            Text(o.costPercent.formatted(.number.precision(.fractionLength(2))) + "%")
                                .foregroundStyle(o == best ? Color.green : .primary).bold(o == best)
                            Text(o.averageWait == 0 ? "–" : "\(o.averageWait.formatted(.number.precision(.fractionLength(0...1)))) mo")
                        }
                        .monospacedDigit()
                    }
                }
                let floor = BuyingRhythm.floorPercent(funds: funds, tariff: tariff, info: info)
                Text("Of that, \(floor.formatted(.number.precision(.fractionLength(2))))% is the stock exchange tax, half the spread and currency conversion: a percentage whatever the size, so no rhythm gets below it. \"Money waits\" is the average time an amount sits as cash before it is invested.\(options.contains { !$0.complete } ? " * \(tariff.name) has no price for one of the exchanges: that fee is left out." : "")")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                others
            }
        }
    }

    /// Every month, spread over the funds, at each broker: where the same plan costs least.
    var others: some View {
        let info = { (i: Instrument) in model.data.costInfo(for: i) }
        let rows = model.data.tariffs.compactMap { t -> (BrokerTariff, RhythmOption)? in
            BuyingRhythm.options(monthly: monthly, funds: funds, tariff: t, info: info, cadences: [1]).first.map { (t, $0) }
        }.sorted { $0.1.costPercent < $1.1.costPercent }
        return VStack(alignment: .leading, spacing: 2) {
            Text("Every month, spread over the funds, at each broker:").font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(rows, id: \.0.id) { t, o in
                Text("\(t.name): \(money(o.costPerYear)) a year, \(o.costPercent.formatted(.number.precision(.fractionLength(2))))%\(o.complete ? "" : " (incomplete)")")
                    .font(.caption).monospacedDigit()
            }
        }
    }
}

// MARK: what history says

struct OddsSection: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument
    /// The instrument's own daily bars.
    let bars: [Bar]
    @State private var source = "self"
    @State private var indexBars: [Bar] = []
    @State private var indexNote: String?
    @State private var threshold = 10.0

    var shown: [Bar] { source == "self" ? bars : indexBars }

    var body: some View {
        let odds = HistoricalOdds.horizons(shown)
        let dec = HistoricalOdds.declines(shown, threshold: threshold)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("What history says").font(.headline)
                Spacer()
                Picker("", selection: $source) {
                    Text(instrument.symbol).tag("self")
                    Divider()
                    ForEach(MarketIndex.all) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().frame(width: 150)
                .help("A fund's own history is often short: an index it follows usually goes back further")
            }
            if let first = shown.first, let last = shown.last {
                let years = last.time.timeIntervalSince(first.time) / (365.25 * 86_400)
                Text("\(years.formatted(.number.precision(.fractionLength(1)))) years of prices, from \(first.time.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption).foregroundStyle(.secondary)
            } else if source != "self" {
                Text(indexNote ?? "Loading…").font(.caption).foregroundStyle(.secondary)
            }
            if odds.isEmpty, !shown.isEmpty {
                Text("Needs at least two years of prices.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(odds) { o in
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text("Held \(o.years) year\(o.years == 1 ? "" : "s")").bold()
                        Spacer()
                        Text("lower at the end: \(Int((o.lossShare * 100).rounded()))%")
                            .foregroundStyle(o.lossShare > 0.25 ? Color.red : o.lossShare > 0.1 ? Color.orange : Color.green)
                    }
                    Text("Per year: worst \(pct(o.worst)) (from \(o.worstStart.formatted(.dateTime.month(.abbreviated).year()))), middle \(pct(o.median)), best \(pct(o.best))")
                        .font(.caption).foregroundStyle(.secondary)
                    if o.independent < 4 {
                        Text("Only \(o.independent) separate \(o.years)-year period\(o.independent == 1 ? "" : "s") in this history: little evidence.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .monospacedDigit()
            }
            if !shown.isEmpty {
                HStack {
                    Text("Declines of")
                    Picker("", selection: $threshold) {
                        Text("10%").tag(10.0); Text("20%").tag(20.0); Text("30%").tag(30.0)
                    }
                    .labelsHidden().frame(width: 70)
                    Text("or more")
                }
                .font(.callout)
                Text(dec.count == 0 ? "None in this history."
                     : "\(dec.count) in this history, about one every \(dec.perYear > 0 ? (1 / dec.perYear).formatted(.number.precision(.fractionLength(1))) : "–") years. Middle depth \(dec.medianDepth.map(pct) ?? "–"); middle time from the low back to the old high \(dec.medianDaysToRecover.map { "\($0) days" } ?? "–"); longest below the old high \(dec.longestUnderWater.map { "\($0) days" } ?? "–").")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            Text("Every stretch starting each week, so they overlap. Prices only: dividends paid out are not included (accumulating funds have them in the price). The past does not say what comes next. Not financial advice.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: source) {
            guard source != "self" else { return }
            indexBars = []
            indexNote = nil
            do { indexBars = try await model.indexBars(source, interval: .d1, for: instrument).bars }
            catch { indexNote = "No prices: " + error.localizedDescription }
        }
    }

    func pct(_ v: Double) -> String { (v >= 0 ? "+" : "") + v.formatted(.number.precision(.fractionLength(1))) + "%" }
}

// MARK: X-ray

struct XRayView: View {
    @Environment(AppModel.self) private var model
    func money(_ v: Double) -> String { model.baseSign + " " + v.formatted(.number.precision(.fractionLength(0))) }
    @State private var message: String?

    var funds: [(Instrument, Double)] { model.heldInstruments.filter { !$0.0.isCash }.sorted { $0.1 > $1.1 } }

    var body: some View {
        let positions = Dictionary(funds.map { ($0.0.id, $0.1) }, uniquingKeysWith: +)
        let x = XRay.of(positions: positions, holdings: model.data.fundHoldings)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("What you own through your funds: each issuer publishes the full holdings list on the fund's page. Download it (CSV, or open an Excel file in Numbers and export as CSV) and read it in, or copy the holdings table from the page and paste it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                fundList
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if x.covered > 0 {
                    Divider()
                    if x.uncovered > 0 {
                        Text("Covers \(money(x.covered)) of \(money(x.covered + x.uncovered)) in funds: read in the other funds' holdings for the full picture.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    HStack(alignment: .top, spacing: 24) {
                        exposure("Largest companies", x.companies, top: 15, showFunds: true)
                        VStack(alignment: .leading, spacing: 14) {
                            exposure("Sectors", x.sectors, top: 10)
                            exposure("Countries", x.countries, top: 10)
                            exposure("Currencies", x.currencies, top: 6)
                        }
                    }
                    if !x.overlaps.isEmpty { overlaps(x.overlaps) }
                    Text("Weights as of each file's date; the issuer updates them daily or monthly. A company is matched across funds by ISIN, else by name. Not financial advice.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    var fundList: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(funds, id: \.0.id) { inst, value in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(inst.symbol).bold()
                        Text(inst.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: 260, alignment: .leading)
                    Text(money(value)).monospacedDigit()
                    if let h = model.data.fundHoldings[inst.id] {
                        Text("\(h.rows.count) holdings, \(h.source), \(h.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("no holdings yet").font(.caption).foregroundStyle(.orange)
                    }
                    HStack(spacing: 6) {
                        Button("Read File…") { readFile(inst) }
                        Button("Paste") { paste(inst) }
                            .help("Paste the holdings table copied from the fund's page")
                        if model.data.fundHoldings[inst.id] != nil {
                            Button("Remove", role: .destructive) { model.data.fundHoldings[inst.id] = nil }
                        }
                        ForEach(links(inst), id: \.url) { l in Link(l.title, destination: l.url).font(.caption) }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    /// The fund's pages: by its ISIN (saved, or written in its name), else a search by name.
    func links(_ inst: Instrument) -> [(title: String, url: URL)] {
        if let isin = model.data.costInfo(for: inst).isin.flatMap({ $0.isEmpty ? nil : $0 }) ?? ISIN.find(in: inst.name) {
            return XRay.links(isin: isin, name: inst.name)
        }
        var q = URLComponents(string: "https://www.justetf.com/en/search.html")!
        q.queryItems = [URLQueryItem(name: "query", value: inst.name)]
        return q.url.map { [("justETF search", $0)] } ?? []
    }

    func store(_ text: String, source: String, for inst: Instrument) {
        do {
            let rows = try HoldingsImport.parse(text)
            model.data.fundHoldings[inst.id] = FundHoldings(rows: rows, date: .now, source: source)
            let total = rows.map(\.weight).reduce(0, +)
            message = "\(inst.symbol): \(rows.count) holdings read, \(total.formatted(.number.precision(.fractionLength(0))))% of the fund."
        } catch {
            message = "\(inst.symbol): " + error.localizedDescription
        }
    }

    func readFile(_ inst: Instrument) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText, .text]
        panel.message = "The holdings file of \(inst.symbol) (CSV)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else { message = "Couldn't read \(url.lastPathComponent)."; return }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        store(text, source: url.lastPathComponent, for: inst)
    }

    func paste(_ inst: Instrument) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            message = "Nothing to paste: copy the holdings table on the fund's page first."
            return
        }
        store(text, source: "pasted", for: inst)
    }

    func exposure(_ title: String, _ lines: [ExposureLine], top: Int, showFunds: Bool = false) -> some View {
        let maxP = lines.first?.percent ?? 1
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            ForEach(lines.prefix(top)) { l in
                HStack(spacing: 8) {
                    Text(l.name).lineLimit(1).frame(width: showFunds ? 200 : 150, alignment: .leading)
                    GeometryReader { g in
                        Capsule().fill(Color.accentColor.opacity(0.5)).frame(width: max(2, g.size.width * l.percent / max(maxP, 0.0001)))
                    }
                    .frame(width: 70, height: 6)
                    Text(l.percent.formatted(.number.precision(.fractionLength(l.percent < 10 ? 1 : 0))) + "%").frame(width: 48, alignment: .trailing)
                    Text(money(l.value)).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                    if showFunds {
                        Text(l.funds.compactMap { model.instrument($0)?.symbol }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .font(.callout).monospacedDigit()
            }
        }
    }

    func overlaps(_ o: [Overlap]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Overlap between funds").font(.headline)
            ForEach(o) { p in
                Text("\(model.instrument(p.a)?.symbol ?? p.a) and \(model.instrument(p.b)?.symbol ?? p.b): \(p.percent.formatted(.number.precision(.fractionLength(1))))% in common")
                    .monospacedDigit()
            }
            Text("The weight two funds share: 0% none, 100% the same holdings.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
