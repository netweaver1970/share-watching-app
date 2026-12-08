// SPDX-License-Identifier: Apache-2.0
import Foundation
import Observation
import ShareWatchingCore
import SwiftUI

enum SidebarItem: Hashable {
    case instrument(String)  // Instrument.id
    case portfolio
    case costs
    case taxes
    case alerts
    case rebalance
    case compare
    case backtest
    case plan
    case advisor
    case triggers
    case trade
    case journal
}

/// What the order ticket should open with (from a watch row's menu or a chart).
struct TradeIntent: Equatable {
    var instrument: Instrument
    var side: OrderSide
}

@MainActor @Observable
final class AppModel {
    var data: AppData { didSet { scheduleSave() } }
    var quotes: [String: Quote] = [:]          // by Instrument.id
    var quoteErrors: [String: String] = [:]    // by provider config id
    var selection: SidebarItem?
    /// The drawings layer new drawings go to, by Instrument.id (not saved).
    var drawingTarget: [String: UUID] = [:]
    var lastRefresh: Date?
    var lastPoll: [String: Date] = [:]
    /// When each instrument last got a price (for pacing a counted allowance).
    var lastAsked: [String: Date] = [:]
    /// How the timed refreshes of a provider with a counted allowance are paced (tooltip note).
    var pacing: [String: String] = [:]
    /// Market indexes found at Saxo, by MarketIndex id and asset type: the Saxo symbol ("" = not there).
    var saxoIndexes: [String: String] = [:]
    var pausedUntil: [String: Date] = [:]
    var showSearch = false
    /// Instrument to open the order-cost sheet for, and the alert being edited.
    var costSheetFor: Instrument?
    /// ISINs data providers gave this session, by instrument id (nil: the provider had none).
    /// Not saved: they are saved once you place an order with one or press Save.
    var providerISINs: [String: String?] = [:]
    /// Provider lookups under way, shared by whoever asks (a cancelled screen doesn't lose them).
    var isinLookups: [String: Task<Result<String?, Error>, Never>] = [:]
    /// Holdings whose provider had no price for the tax start (not asked again this session).
    var taxStartMissing: Set<String> = []
    /// The what-if on the Portfolio's Allocation pane (not saved: a scenario is a try-out).
    var allocationScenario = AllocationScenario()
    var editingAlert: AlertRule?
    /// Drawing being placed on the chart: the tool and the points clicked so far.
    var drawTool: DrawTool? { didSet { drawPending = [] } }
    var drawPending: [DrawingAnchor] = []
    private var dailyHistory: [String: (at: Date, bars: [Bar], includesToday: Bool)] = [:]
    /// Bumped on every secret change: Keychain reads are not observable, this makes views refresh.
    var secretsRevision = 0
    /// ECB exchange rates (cached on disk; nil until first loaded).
    var fx: FXTable?
    private var fxFetching = false
    /// EODHD real-time streams by provider id, and the bookkeeping of what they deliver.
    var streams: [String: EODHDStream] = [:]
    var streamLastTick: [String: Date] = [:]       // by Instrument.id
    var streamSilentOpen: [String: TimeInterval] = [:]
    var streamFallback: Set<String> = []          // silent while the market was open: polled again
    var planAccountRead: Set<String> = []         // provider ids, this run
    var planProbed: Set<String> = []
    var planProbeRetry: [String: Date] = [:]
    var lastSilenceCheck: Date?
    /// Each EODHD key's daily allowance as the request planner sees it, by provider id.
    var apiBudgets: [String: APIBudget] = [:]
    var budgetSynced: [String: Date] = [:]
    /// Brokers built from their configurations (rebuilt when one changes), the task that follows
    /// open orders, what the order ticket opens with, and the broker being signed in to.
    var brokerInstances: [String: any Broker] = [:]
    var orderTask: Task<Void, Never>?
    var tradeIntent: TradeIntent?
    var signingIn: String?
    /// An order on its way to a broker (one at a time), and when each open order was last asked about.
    var placingOrder = false
    var sendingOrder: UUID?
    var orderAsked: [UUID: Date] = [:]

    let secrets: any SecretStore
    let cache: BarCache
    private let store: AppDataStore
    /// Settings → Sync: the encrypted data file shared with other devices.
    let sync: DataSyncController
    private var providers: [String: any MarketDataProvider] = [:]
    private var refreshTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    init(store: AppDataStore = AppDataStore(), secrets: (any SecretStore)? = nil, cache: BarCache = BarCache()) {
        self.store = store
        // Change times beside the data, for full sync (newest key wins).
        self.secrets = secrets ?? TrackingSecretStore(CachingSecretStore(KeychainStore()),
                                                      timesFile: store.url.deletingLastPathComponent().appendingPathComponent("secret-times.json"))
        self.cache = cache
        store.backup()   // before this launch saves anything over the file
        EODHDPlanner.spentFile = store.url.deletingLastPathComponent().appendingPathComponent("eodhd-spent.json")
        self.data = store.load()
        self.sync = DataSyncController(folder: store.url.deletingLastPathComponent())
        // Settings from before the indicator builder: convert once, so the specs keep stable ids.
        if data.chart.indicators == nil { data.chart.indicators = data.chart.specs }
        // Connections from before every connection named its bank: the bank of their kind's presets.
        for (i, c) in data.brokers.enumerated() where c.bankID == nil {
            if let b = BrokerRegistry.shared.kind(c.kind)?.presetBankID, data.bank(b) != nil { data.brokers[i].bankID = b }
        }
        if let first = data.watchlists.first?.items.first { selection = .instrument(first.id) }
        fx = Self.loadFXCache()
        startRefreshing()
        watchOrders()
        AppDelegate.keepRunning = needsBackground
        if !data.alerts.isEmpty || planReminders { Notifier.shared.requestAuthorization() }
        sync.model = self
        sync.syncSoon(after: 1)
    }

    // MARK: persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            try? self.store.save(self.data)
            self.sync.syncSoon()
        }
    }

    // MARK: providers

    var activeProvider: ProviderConfiguration? { config(data.activeProviderID) }

    func config(_ id: String) -> ProviderConfiguration? { data.providers.first { $0.id == id } }

    func provider(_ configID: String) throws -> any MarketDataProvider {
        if let p = providers[configID] { return p }
        guard let c = config(configID) else { throw ProviderError.notConfigured("provider \(configID) was removed") }
        if c.kind == ProviderRegistry.saxoPrices {
            guard let b = saxoPriceConnection(c).flatMap({ try? broker($0.id) }) as? SaxoBroker else {
                throw ProviderError.notConfigured("a Saxo connection: add one under Settings → Brokers and sign in")
            }
            let p = SaxoPriceProvider(id: c.id, name: c.name, broker: b)
            providers[configID] = p
            return p
        }
        var cfg = c
        // The provider's capabilities follow what the plan was found to allow.
        if let f = data.planFeatures[configID] { cfg.values.merge(f.providerValues) { _, new in new } }
        let p = try ProviderRegistry.shared.make(cfg, secrets: secrets)
        providers[configID] = p
        return p
    }

    func updateProvider(_ c: ProviderConfiguration) {
        // A secret field that was removed takes its Keychain item with it.
        if let old = config(c.id) {
            let keep = Set(ProviderRegistry.shared.fields(for: c).filter(\.secret).map(\.key))
            for f in ProviderRegistry.shared.fields(for: old) where f.secret && !keep.contains(f.key) {
                secrets.set(nil, account: c.id + "." + f.key)
            }
        }
        if let i = data.providers.firstIndex(where: { $0.id == c.id }) { data.providers[i] = c } else { data.providers.append(c) }
        providers[c.id] = nil
    }

    func removeProvider(_ id: String) {
        guard id != "demo" else { return }
        for f in ProviderRegistry.shared.fields(for: config(id) ?? ProviderConfiguration(kind: "", name: "")) where f.secret {
            secrets.set(nil, account: id + "." + f.key)
        }
        data.providers.removeAll { $0.id == id }
        providers[id] = nil
        if data.activeProviderID == id { data.activeProviderID = "demo" }
        // Its live stream, plan, budget and errors go with it.
        forgetPlan(id)
        quoteErrors[id] = nil
        lastPoll[id] = nil
        pausedUntil[id] = nil
        dailyHistory = dailyHistory.filter { !$0.key.hasPrefix(id + ":") }
        Task { await cache.removeAll(provider: id) }
    }

    /// Empties the local store of bars, and the in-memory daily bars that came from it.
    func clearBarCache() async {
        dailyHistory.removeAll()
        await cache.clear()
    }

    /// How many watch items, transactions and alerts use a provider (what a removal strands).
    func providerUse(_ id: String) -> Int {
        allItems.filter { $0.instrument.providerID == id }.count
            + data.transactions.filter { $0.instrument.providerID == id }.count
            + data.alerts.filter { $0.instrument.providerID == id }.count
    }

    func setSecret(_ value: String, field: String, provider id: String) {
        let ok = secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: id + "." + field)
        if !ok { quoteErrors[id] = "Could not write the key to the Keychain" } else if quoteErrors[id] == "Could not write the key to the Keychain" { quoteErrors[id] = nil }
        providers[id] = nil
        secretsRevision += 1
        pausedUntil[id] = nil  // a new key may come with a new allowance
        // A new key may come with another plan: learn it again.
        forgetPlan(id)
        // Only this provider is asked again: the others keep their own polling (and allowance).
        Task {
            await checkPlans()
            await refreshQuotes(force: true, only: id)
        }
    }

    func hasSecret(field: String, provider id: String) -> Bool {
        _ = secretsRevision
        return secrets.exists(account: id + "." + field)
    }

    // MARK: chart setups

    /// The chart setup a symbol is shown with: its own, or the general one.
    func chart(for id: String?) -> ChartSettings { data.chart(for: id) }

    func setChart(_ c: ChartSettings, for id: String?) { data.setChart(c, for: id) }

    func chartBinding(_ id: String?) -> Binding<ChartSettings> {
        Binding(get: { self.chart(for: id) }, set: { self.setChart($0, for: id) })
    }

    func hasOwnSetup(_ id: String) -> Bool { data.symbolCharts[id] != nil }

    /// On: the symbol keeps its own indicators, triggers and style, starting from the general ones.
    /// Off: it goes back to the general setup.
    func setOwnSetup(_ on: Bool, for id: String) { data.setOwnSetup(on, for: id) }

    /// Applies a saved setup to a symbol's chart, keeping the interval it is on. `ownSetup` gives
    /// the symbol its own setup first, so the general chart (other symbols) stays as it is.
    func apply(_ setup: NamedChartSetup, to id: String?, ownSetup: Bool = false) {
        if ownSetup, let id, !hasOwnSetup(id) { setOwnSetup(true, for: id) }
        var c = setup.chart
        c.interval = chart(for: id).interval
        setChart(c, for: id)
    }

    var selectedInstrumentID: String? {
        if case .instrument(let id) = selection { return id }
        return nil
    }

    // MARK: instruments

    var allItems: [WatchItem] { data.watchlists.flatMap(\.items) }

    func instrument(_ id: String) -> Instrument? {
        allItems.first { $0.id == id }?.instrument
            ?? data.transactions.first { $0.instrument.id == id }?.instrument
    }

    func add(_ inst: Instrument, to listID: UUID? = nil) {
        guard let li = data.watchlists.firstIndex(where: { $0.id == (listID ?? data.watchlists.first?.id) }) else {
            data.watchlists.append(Watchlist(name: "Watchlist", items: [WatchItem(instrument: inst)]))
            return
        }
        if !data.watchlists[li].items.contains(where: { $0.id == inst.id }) {
            data.watchlists[li].items.append(WatchItem(instrument: inst))
        }
        selection = .instrument(inst.id)
        Task { await refreshQuotes(force: true) }
    }

    func remove(_ itemID: String, from listID: UUID) {
        guard let li = data.watchlists.firstIndex(where: { $0.id == listID }) else { return }
        data.watchlists[li].items.removeAll { $0.id == itemID }
        forgetUnused([itemID])
    }

    /// After symbols leave the watchlists: those no longer on any list nor in the portfolio drop
    /// their target weight and Compare place (nothing can price them), and stop being selected.
    func forgetUnused(_ ids: [String]) {
        for id in ids where instrument(id) == nil {
            data.targets[id] = nil
            for g in data.allocation.indices { data.allocation[g].members.removeAll { $0 == id } }
            data.compareIDs?.removeAll { $0 == id }
            if selection == .instrument(id) { selection = .portfolio }
        }
    }

    /// Deletes a watchlist (not the last one); a symbol selected from it is no longer shown.
    func deleteWatchlist(_ id: UUID) {
        guard data.watchlists.count > 1, let list = data.watchlists.first(where: { $0.id == id }) else { return }
        data.watchlists.removeAll { $0.id == id }
        forgetUnused(list.items.map(\.id))
    }

    // MARK: data

    func bars(for inst: Instrument, interval: BarInterval) async throws -> [Bar] {
        let src = priceSource(inst)
        let p = try provider(src.providerID)
        let range = DateInterval(start: .now.addingTimeInterval(-interval.defaultLookback), end: .now)
        do {
            let b = try await cache.bars(provider: p, symbol: src.symbol, interval: interval, range: range)
            if interval.isIntraday, !b.isEmpty { learnPlan(src.providerID) { EODHDPlan.intradayServed(to: &$0) } }
            return b
        } catch ProviderError.notInPlan(let what) where what.contains("intraday") {
            learnPlan(src.providerID) { EODHDPlan.intradayRefused(symbol: src.symbol, to: &$0) }
            throw ProviderError.notInPlan(what)
        }
    }

    /// The bars of a market index for a chart of `inst`, and where they came from: Saxo's index
    /// prices, else Saxo's CFD that follows the index (both without a daily limit), else EODHD.
    func indexBars(_ key: String, interval: BarInterval, for inst: Instrument) async throws -> (bars: [Bar], source: String) {
        guard let m = MarketIndex.resolve(key) else { throw ProviderError.unknownSymbol(key) }
        let range = DateInterval(start: .now.addingTimeInterval(-interval.defaultLookback), end: .now)
        var saxoError: Error?
        // Saxo: the chart's own price source when it is Saxo, else the first Saxo price source.
        let src = priceSource(inst)
        let saxoID = config(src.providerID)?.kind == ProviderRegistry.saxoPrices ? src.providerID
            : data.providers.first { $0.kind == ProviderRegistry.saxoPrices }?.id
        if let saxoID, let p = try? provider(saxoID) as? SaxoPriceProvider {
            for (type, names, label) in [("StockIndex", (m.saxoSearch == m.name ? [m.name] : [m.saxoSearch, m.name]), "Saxo"), ("CfdOnIndex", m.saxoCFD, "Saxo, index CFD")] where !names.isEmpty {
                do {
                    let cacheKey = m.id + "|" + type
                    let symbol: String?
                    if let s = saxoIndexes[cacheKey] { symbol = s.isEmpty ? nil : s } else {
                        symbol = try await p.findIndex(names, assetType: type)
                        saxoIndexes[cacheKey] = symbol ?? ""
                    }
                    guard let symbol else { continue }
                    let b = try await cache.bars(provider: p, symbol: symbol, interval: interval, range: range)
                    if !b.isEmpty { return (b, label) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    saxoError = error   // e.g. no market data for the index: try the CFD, then EODHD
                }
            }
        }
        // EODHD: the instrument's own provider when it is EODHD, else the first one set up.
        guard let e = (isEODHD(inst.providerID) ? config(inst.providerID) : nil) ?? data.providers.first(where: { $0.kind == ProviderRegistry.eodhd }),
              let p = try? provider(e.id) else {
            throw saxoError ?? ProviderError.notConfigured("Saxo prices or an EODHD data provider")
        }
        if interval.isIntraday, planFeatures(e.id)?.intraday == .no {
            throw saxoError ?? ProviderError.notInPlan("intraday prices of \(m.name), and Saxo has neither the index nor a CFD that follows it")
        }
        let b = try await cache.bars(provider: p, symbol: m.eodhd, interval: interval, range: range)
        return (b, "EODHD")
    }

    /// Takes an instrument's prices from another source (nil: back to its own provider).
    func setPriceRoute(_ inst: Instrument, _ route: PriceRoute?) {
        guard data.priceRoutes[inst.id] != route else { return }
        data.priceRoutes[inst.id] = route
        dailyHistory[inst.id] = nil
        // Saxo has no daily allowance; going back waits for the next timed refresh (no calls spent).
        if let r = route { Task { await refreshQuotes(force: true, only: r.providerID) } }
    }

    /// Where an instrument's prices come from: its price route when that source is set up, else
    /// its own data provider.
    func priceSource(_ inst: Instrument) -> (providerID: String, symbol: String) {
        if let r = data.priceRoutes[inst.id], config(r.providerID) != nil { return (r.providerID, r.symbol) }
        return (inst.providerID, inst.symbol)
    }

    /// The Saxo connection a Saxo price source reads through: the chosen one, else the first
    /// SIM connection (it can't trade real money), else the first.
    func saxoPriceConnection(_ c: ProviderConfiguration) -> BrokerConfiguration? {
        let saxo = data.brokers.filter { $0.kind == BrokerRegistry.saxo }
        if let id = c.values["connection"], let b = saxo.first(where: { $0.id == id }) { return b }
        return saxo.first { $0.values["environment"] != "live" } ?? saxo.first
    }

    /// Daily bars over the longest history the provider gives (for context, comparison, backtests).
    func dailyBars(_ inst: Instrument) async throws -> [Bar] {
        try await bars(for: inst, interval: .d1)
    }

    /// Value of each holding in the base currency at the live price (cost when there is no quote).
    func holdingValues() -> [String: Double] {
        guard case .success(let ps) = positions else { return [:] }
        var out: [String: Double] = [:]
        for p in ps where p.quantity > 0 {
            if let v = p.marketValue(quotes[p.id]?.price) { out[p.id] = toBase(v, p.instrument.currency) ?? v }
            else { out[p.id] = baseLedgerPositions[p.id]?.costBasis ?? p.costBasis }
        }
        return out
    }

    // MARK: currencies

    var baseSign: String { Currencies.symbol(data.baseCurrency) }

    /// Base currency per unit of `currency` (quoted units, e.g. pence), at `date` or now; nil when unknown.
    func fxFactor(_ currency: String, on date: Date? = nil) -> Double? {
        if currency.isEmpty { return 1 }
        let a = Currencies.major(currency), b = Currencies.major(data.baseCurrency)
        if a.code == b.code { return a.factor / b.factor }
        guard data.convertCurrencies else { return nil }
        return fx?.factor(from: currency, to: data.baseCurrency, on: date)
    }

    /// Any currency to any other (e.g. to euro for tax); nil without a rate.
    func convert(_ amount: Double, from: String, to: String, on date: Date? = nil) -> Double? {
        if from.isEmpty { return amount }
        let a = Currencies.major(from), b = Currencies.major(to)
        if a.code == b.code { return amount * a.factor / b.factor }
        guard data.convertCurrencies else { return nil }
        return fx?.factor(from: from, to: to, on: date).map { amount * $0 }
    }

    func toBase(_ amount: Double, _ currency: String, on date: Date? = nil) -> Double? {
        fxFactor(currency, on: date).map { amount * $0 }
    }

    /// Listings whose currency differs from the base.
    var foreignCurrencies: Set<String> {
        let base = Currencies.major(data.baseCurrency).code
        return Set(knownInstruments.map(\.currency).filter { !$0.isEmpty && Currencies.major($0).code != base })
    }

    /// The ledger with every trade in the base currency at its date's rate (totals).
    var baseLedger: (ledger: Result<Ledger, Error>, missing: Set<String>) { ledger(in: data.baseCurrency) }

    /// The ledger with every trade converted to `currency` at its date's rate (tax: always euro).
    func ledger(in currency: String) -> (ledger: Result<Ledger, Error>, missing: Set<String>) {
        let target = Currencies.major(currency).code
        let foreign = data.transactions.filter { !$0.instrument.currency.isEmpty && Currencies.major($0.instrument.currency).code != target }
        guard !foreign.isEmpty else { return (ledger, []) }
        guard let fx, data.convertCurrencies else { return (ledger, Set(foreign.map(\.instrument.id))) }
        let c = PortfolioMath.converted(data.transactions, to: currency, fx: fx, feesIn: data.baseCurrency)
        let start = taxStart(in: currency)
        return (Result { try PortfolioMath.ledger(c.trades, method: data.costMethod, taxStart: start) }, c.missing)
    }

    var baseLedgerPositions: [String: Position] {
        guard case .success(let l) = baseLedger.ledger else { return [:] }
        return Dictionary(uniqueKeysWithValues: l.positions.map { ($0.id, $0) })
    }

    static var fxCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ShareWatching/fx.json")
    }

    static func loadFXCache() -> FXTable? {
        try? JSONDecoder.app.decode(FXTable.self, from: Data(contentsOf: fxCacheURL))
    }

    /// Fetches ECB rates when needed: the full history (back to 1999) once a week, the latest day
    /// every six hours, and only while some listing is in another currency than the base.
    func refreshFX(force: Bool = false) async {
        guard data.convertCurrencies, !fxFetching, force || !foreignCurrencies.isEmpty else { return }
        let now = Date.now
        let needHistory = fx == nil || (fx?.days.count ?? 0) < 1_000 || now.timeIntervalSince(fx!.fetched) > 7 * 86_400
        guard force || needHistory || now.timeIntervalSince(fx!.fetched) > 6 * 3_600 else { return }
        fxFetching = true
        defer { fxFetching = false }
        do {
            let fresh = try await ECBRates.fetch(needHistory ? ECBRates.history : ECBRates.daily)
            let table = needHistory ? fresh : (fx ?? FXTable()).merged(fresh)
            fx = table
            quoteErrors["fx"] = nil
            try? FileManager.default.createDirectory(at: Self.fxCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder.app.encode(table).write(to: Self.fxCacheURL, options: .atomic)
        } catch {
            quoteErrors["fx"] = "Exchange rates (ECB): \(error.localizedDescription)"
        }
    }

    func supportedIntervals(for inst: Instrument) -> [BarInterval] {
        guard let p = try? provider(priceSource(inst).providerID) else { return [] }
        let native = p.capabilities.intervals
        return BarInterval.allCases.filter { native.contains($0) || BarAggregator.bestSource(for: $0, available: native) != nil }
    }

    func startRefreshing() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.checkPlans()
            while !Task.isCancelled {
                await self?.checkPlans()
                self?.checkStreamSilence()
                await self?.refreshQuotes()
                self?.checkPlan()
                await self?.refreshFX()
                let secs = self?.data.refreshSeconds ?? 30
                try? await Task.sleep(for: .seconds(max(2, secs)))
            }
        }
    }

    /// Seconds between quote polls for a provider; nil = only when asked (⌘R).
    func pollSeconds(_ pid: String, _ p: any MarketDataProvider) -> Double? {
        let minimum = Double(p.capabilities.minPollSeconds)
        if let s = config(pid)?.values["pollSeconds"], let v = Double(s) { return v <= 0 ? nil : max(v, minimum) }
        return max(Double(data.refreshSeconds), minimum)
    }

    /// `only`: poll just this provider (after its key changed).
    func refreshQuotes(force: Bool = false, only: String? = nil) async {
        // Watchlists, holdings and the symbols of alerts that are on (an alert can outlive its
        // watchlist row); one per id, as the same symbol can come with more or fewer details.
        var byID: [String: Instrument] = [:]
        for i in allItems.map(\.instrument) + data.transactions.map(\.instrument) + data.alerts.filter { $0.enabled && config($0.instrument.providerID) != nil }.map(\.instrument)
                 + data.brokerOrders.filter { $0.status.isOpen && config($0.request.instrument.providerID) != nil }.map(\.request.instrument)
            where !i.isCash && byID[i.id] == nil { byID[i.id] = i }
        // Each instrument is asked at its price source (its route, else its own provider).
        let source = Dictionary(uniqueKeysWithValues: byID.values.map { ($0.id, priceSource($0)) })
        var symbols = Set(byID.values.filter { only == nil || source[$0.id]!.providerID == only })
        // Streamed symbols come in live; they are polled once for the previous close only.
        symbols = symbols.filter { !(isStreamed($0) && quotes[$0.id] != nil) }
        let byProvider = Dictionary(grouping: symbols, by: { source[$0.id]!.providerID })
        let now = Date.now
        let values = holdingValues()
        var anyAnswer = false
        var trimmed: Set<String> = []
        await withTaskGroup(of: (String, [Instrument], Result<[Quote], Error>).self) { group in
            for (pid, all) in byProvider {
                guard let p = try? provider(pid) else {
                    quoteErrors[pid] = "Provider not configured"
                    continue
                }
                // A pause (rate limit, allowance used up) holds the timed polls; ⌘R tries anyway.
                if !force, let until = pausedUntil[pid], until > now { continue }
                var all = all
                var pollsOpenMarkets = true
                if !force {
                    guard let every = pollSeconds(pid, p) else { continue }
                    if let b = apiBudgets[pid], b.known, b.symbolsAllowed(asked: false) > 0 {
                        // A counted allowance lasts the day: refreshes are spread over the trading
                        // hours left, and a listing whose market is closed waits (one closing price).
                        let pace = QuotePacing.plan(all, lastAsked: lastAsked, lastPoll: lastPoll[pid],
                                                    spendable: b.symbolsAllowed(asked: false), minimum: every,
                                                    now: now, reset: Calendar.utcGregorian.startOfDay(for: now).addingTimeInterval(86_400))
                        pacing[pid] = QuotePacing.note(pace)
                        let ask = Set(pace.ask)
                        pollsOpenMarkets = pace.interval.map { i in lastPoll[pid].map { now.timeIntervalSince($0) >= i - 1 } ?? true } ?? false
                        all = all.filter { ask.contains($0.id) }
                        if all.isEmpty { continue }
                    } else {
                        pacing[pid] = nil
                        if let last = lastPoll[pid], now.timeIntervalSince(last) < every - 1 { continue }
                    }
                }
                // With a counted allowance each symbol costs a call: what you hold comes first,
                // largest first, and a refresh takes only what is left (timed ones above the reserve).
                var insts = all.sorted { (values[$0.id] ?? -1, $1.symbol) > (values[$1.id] ?? -1, $0.symbol) }
                if let b = apiBudgets[pid], b.known {
                    let allowed = b.symbolsAllowed(asked: force)
                    let reset = Calendar.utcGregorian.startOfDay(for: now).addingTimeInterval(86_400).formatted(date: .omitted, time: .shortened)
                    if allowed <= 0 {
                        quoteErrors[pid] = force
                            ? "No API calls left today: prices stay at their last value until the allowance resets at \(reset)."
                            : "Price refreshes paused: \(b.remaining) call\(b.remaining == 1 ? "" : "s") left today, kept for what you open. ⌘R refreshes what you hold with them; the allowance resets at \(reset)."
                        continue
                    }
                    if insts.count > allowed {
                        let skipped = insts.dropFirst(allowed).map(\.symbol)
                        insts = Array(insts.prefix(allowed))
                        trimmed.insert(pid)
                        quoteErrors[pid] = "Only \(allowed) call\(allowed == 1 ? "" : "s") to spare: refreshed \(insts.map(\.symbol).joined(separator: ", ")); "
                            + "\(skipped.prefix(4).joined(separator: ", "))\(skipped.count > 4 ? " and \(skipped.count - 4) more" : "") wait until the allowance resets at \(reset)."
                    }
                }
                if force || pollsOpenMarkets { lastPoll[pid] = now }
                // ⌘R is something you asked for; the timed polls give way to it.
                let priority: RequestPriority = force ? .interactive : .refresh
                let asked = insts.map { source[$0.id]!.symbol }
                group.addTask {
                    (pid, insts, await Result(asyncCatching: {
                        try await RequestPriority.$current.withValue(priority) { try await p.quotes(for: asked) }
                    }))
                }
            }
            for await (pid, insts, result) in group {
                switch result {
                case .success(let qs):
                    anyAnswer = true
                    if !trimmed.contains(pid) { quoteErrors[pid] = nil }   // a trimmed refresh keeps its note
                    for i in insts { lastAsked[i.id] = .now }
                    for q in qs {
                        // Providers may echo the symbol differently (e.g. EODHD drops nothing, others upper-case).
                        if let inst = insts.first(where: { source[$0.id]!.symbol.caseInsensitiveCompare(q.symbol) == .orderedSame })
                            ?? (insts.count == 1 ? insts.first : nil) {
                            quotes[inst.id] = q
                        }
                    }
                case .failure(let e):
                    var msg = e.localizedDescription
                    switch e as? ProviderError {
                    case .quotaExceeded:
                        // Allowances reset at midnight UTC (EODHD); try again a few minutes after.
                        let midnight = Calendar.utcGregorian.startOfDay(for: now).addingTimeInterval(86_400 + 300)
                        pausedUntil[pid] = midnight
                        msg += " Quotes paused until \(midnight.formatted(date: .omitted, time: .shortened))."
                    case .rateLimited(let r):
                        let until = now.addingTimeInterval(Double(r ?? 300))
                        pausedUntil[pid] = until
                        msg += " Paused until \(until.formatted(date: .omitted, time: .shortened))."
                    default: break
                    }
                    quoteErrors[pid] = msg
                }
            }
        }
        if anyAnswer { lastRefresh = .now }
        await checkAlerts()
        await checkTriggers()
    }

    // MARK: alerts

    func saveAlert(_ rule: AlertRule) {
        if let i = data.alerts.firstIndex(where: { $0.id == rule.id }) { data.alerts[i] = rule } else { data.alerts.append(rule) }
        Notifier.shared.requestAuthorization()
        alertsChanged()
        Task { await checkAlerts() }
    }

    /// Plan reminders are on.
    var planReminders: Bool { data.plan.map { $0.enabled && $0.remind } ?? false }

    /// Keep running in the menu bar with no window: enabled alerts or plan reminders need checking.
    var needsBackground: Bool {
        data.keepRunningForAlerts && (data.alerts.contains(where: \.enabled) || planReminders)
    }

    func alertsChanged() {
        AppDelegate.keepRunning = needsBackground
        if planReminders { Notifier.shared.requestAuthorization() }
    }

    /// Daily closes for history-based alerts, refreshed at most every 15 minutes per instrument.
    func history(for inst: Instrument, priority: RequestPriority = .background) async -> (bars: [Bar], includesToday: Bool)? {
        if let c = dailyHistory[inst.id], Date.now.timeIntervalSince(c.at) < 900 { return (c.bars, c.includesToday) }
        let src = priceSource(inst)
        guard let p = try? provider(src.providerID) else { return nil }
        let range = DateInterval(start: .now.addingTimeInterval(-400 * 86_400), end: .now)
        // Alerts and triggers check in the background: they give way to what you open.
        guard let bars = try? await RequestPriority.$current.withValue(priority, operation: {
            try await cache.bars(provider: p, symbol: src.symbol, interval: .d1, range: range)
        }), !bars.isEmpty else { return nil }
        let today = Calendar.utcGregorian.isDate(bars.last!.time, inSameDayAs: .now)
        dailyHistory[inst.id] = (.now, bars, today)
        return (bars, today)
    }

    /// Latest reading per rule, for the Alerts page.
    var alertReadings: [UUID: AlertEvaluator.Reading] = [:]

    func checkAlerts() async {
        for rule in data.alerts where rule.enabled {
            guard let q = quotes[rule.instrument.id] else { continue }
            var hist: (bars: [Bar], includesToday: Bool) = ([], false)
            if rule.condition.needsHistory {
                guard let h = await history(for: rule.instrument) else { continue }
                hist = h
            }
            guard let reading = AlertEvaluator.read(rule.condition, price: q.price, previousClose: q.previousClose,
                                                    closes: hist.bars.map(\.close), closesIncludeToday: hist.includesToday,
                                                    bars: hist.bars)
            else { continue }
            alertReadings[rule.id] = reading
            // The rule may have been edited or removed while we were fetching.
            guard let i = data.alerts.firstIndex(where: { $0.id == rule.id }), data.alerts[i] == rule else { continue }
            let (next, fired) = AlertEvaluator.step(rule, reading: reading)
            if next != rule { data.alerts[i] = next }
            if fired {
                let title = "\(rule.instrument.symbol): \(rule.condition.text)"
                let body = reading.detail + (rule.note.isEmpty ? "" : " — \(rule.note)")
                data.alertEvents.insert(AlertEvent(ruleID: rule.id, date: .now, title: title, message: body), at: 0)
                if data.alertEvents.count > 200 { data.alertEvents.removeLast(data.alertEvents.count - 200) }
                Notifier.shared.post(title: title, body: body)
            }
        }
    }

    // MARK: costs and taxes

    var ledger: Result<Ledger, Error> {
        Result { try PortfolioMath.ledger(data.transactions, method: data.costMethod, fees: feeCurrency, taxStart: taxStart(in: nil)) }
    }

    /// Fees are in the base (account) currency: how to bring them to a listing's units.
    var feeCurrency: PortfolioMath.FeeCurrency? {
        let base = data.baseCurrency, table = data.convertCurrencies ? fx : nil
        return PortfolioMath.FeeCurrency(account: base) { to, date in
            let a = Currencies.major(base), b = Currencies.major(to)
            if a.code == b.code { return a.factor / b.factor }
            return table?.factor(from: base, to: to, on: date)
        }
    }

    /// Symbols with a buy or sell fee that has no rate from the account currency on its date:
    /// those fees are counted as if they were in the listing's currency.
    var feesWithoutRate: [String] {
        guard let fc = feeCurrency else { return [] }
        var out: [String] = []
        for t in data.transactions where (t.kind == .buy || t.kind == .sell) && t.fees != 0 && !t.instrument.isCash
            && !out.contains(t.instrument.symbol) && fc.factor(t.instrument.currency, t.date) == nil {
            out.append(t.instrument.symbol)
        }
        return out
    }

    func costInfo(_ inst: Instrument) -> Binding<InstrumentCostInfo> {
        Binding(get: { self.data.costInfo(for: inst) }, set: { self.data.costInfo[inst.id] = $0 })
    }

    /// Instruments worth offering in pickers: watchlists and portfolio, without duplicates.
    /// The instrument whose chart is open, if any.
    var currentInstrument: Instrument? {
        if case .instrument(let id) = selection { return instrument(id) }
        return nil
    }

    var knownInstruments: [Instrument] {
        var seen = Set<String>(), out: [Instrument] = []
        for i in allItems.map(\.instrument) + data.transactions.map(\.instrument) where !i.isCash && seen.insert(i.id).inserted { out.append(i) }
        return out
    }

    // MARK: portfolio

    var positions: Result<[Position], Error> {
        Result { try PortfolioMath.positions(data.transactions, method: data.costMethod, fees: feeCurrency) }
    }
}

extension Result where Failure == Error {
    init(asyncCatching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }

}

extension AppModel {
    // MARK: monthly plan

    var planTariff: BrokerTariff {
        data.tariffs.first { $0.id == data.plan?.tariffID } ?? data.activeTariff
    }

    // MARK: target mix

    /// The groups decide the target mix once a group with ETFs has a target; otherwise the per-ETF
    /// targets do (a target on cash alone, mid-setup, leaves them in charge).
    var groupTargetsActive: Bool { data.allocation.contains { $0.target > 0 && !$0.members.isEmpty } }

    /// New money over the groups, then over each group's ETFs. The new money is taken to be on the
    /// cash account already where it holds that much, so it isn't counted twice. `canBuy`: ETFs that
    /// can be bought (nil: all).
    func groupRebalance(cash newCash: Double, canBuy: Set<String>? = nil) -> GroupRebalance {
        let balance = cashBalances.base ?? 0
        let onAccount = max(0, min(balance, newCash))
        return Allocation.rebalance(groups: data.allocation, values: holdingValues(), cash: balance - onAccount,
                                    newCash: newCash, minOrder: data.rebalanceMinOrder, canBuy: canBuy)
    }

    /// Target per ETF in percent: implied by the groups when they have targets, else as set per ETF.
    var effectiveTargets: [String: Double] {
        groupTargetsActive ? groupRebalance(cash: 0).targets : data.targets
    }

    /// This month's orders for `cash`, from the target mix (the groups, or the per-ETF targets) and
    /// live prices, falling back to `fallbackPrices` (last closes) where there is no quote.
    func planOrders(cash: Double, fallbackPrices: [String: Double] = [:]) -> [PlanOrder] {
        guard let plan = data.plan else { return [] }
        var groups: GroupRebalance?
        if groupTargetsActive {
            // Only ETFs with a price can be bought; the others' share goes to the rest of the group or the other groups.
            let members = Set(data.allocation.flatMap(\.members))
            let priced = Set(members.filter { quotes[$0]?.price != nil || fallbackPrices[$0] != nil })
            groups = groupRebalance(cash: cash, canBuy: priced)
        }
        let ids = groups.map { $0.lines.filter { $0.buy > 0 }.map(\.id) } ?? data.targets.filter { $0.value > 0 }.map(\.key)
        var instruments: [String: Instrument] = [:], prices: [String: Double] = [:], fx: [String: Double] = [:]
        for id in ids {
            instruments[id] = instrument(id)
            // Orders are worked out in the base currency; the order keeps the rate to show the listing's price.
            let f = instruments[id].flatMap { fxFactor($0.currency) } ?? 1
            fx[id] = f
            prices[id] = (quotes[id]?.price ?? fallbackPrices[id]).map { $0 * f }
        }
        if let groups {
            return PlanEngine.orders(cash: cash, lines: groups.lines, instruments: instruments, prices: prices,
                                     tariff: planTariff, info: { self.data.costInfo(for: $0) }, wholeUnits: plan.wholeUnits, fx: fx)
        }
        let values = holdingValues()
        let holdings = Set(ids).union(values.keys).map { RebalanceHolding(id: $0, value: values[$0] ?? 0, target: data.targets[$0] ?? 0) }
        return PlanEngine.orders(cash: cash, holdings: holdings, instruments: instruments, prices: prices,
                                 tariff: planTariff, info: { self.data.costInfo(for: $0) },
                                 wholeUnits: plan.wholeUnits, minOrder: data.rebalanceMinOrder, fx: fx)
    }

    var planMonth: String { PlanEngine.monthKey(.now) }

    var planDue: Bool {
        guard let p = data.plan, p.enabled else { return false }
        return PlanEngine.state(p, log: data.planLog, month: planMonth, now: .now) == .due
    }

    /// Buy-day reminder: once a month, while the European market is open.
    func checkPlan(now: Date = .now) {
        guard let p = data.plan, p.enabled, p.remind else { return }
        let month = PlanEngine.monthKey(now)
        guard data.planRemindedMonth != month,
              PlanEngine.state(p, log: data.planLog, month: month, now: now) == .due else { return }
        let phase = TradingWindow.status(at: now).phase
        guard phase == .overlap || phase == .europe else { return }
        let cash = p.monthly + PlanEngine.carry(p, log: data.planLog, before: month)
        let orders = planOrders(cash: cash)
        let list = orders.map { "\($0.units.formatted()) × \($0.instrument.symbol)" }.joined(separator: ", ")
        data.planRemindedMonth = month
        Notifier.shared.post(title: "Monthly plan: buy day",
                             body: "€ \(Fmt.money(cash)) to invest" + (list.isEmpty ? "." : ": \(list).")
                                 + (phase == .overlap ? " Spreads are usually tightest now." : " Best after 15:30, when New York is open too."))
    }

    /// Marks a month (this one by default) done or skipped. This month's "done" comes with its
    /// orders; an earlier month marked done afterwards counts as the monthly amount spent.
    func markPlan(_ status: PlanMonth.Status, orders: [PlanOrder] = [], addToPortfolio: Bool = false, month: String? = nil) {
        let month = month ?? planMonth
        undoPlanMonth(month)
        var invested = orders.map { $0.amount + $0.cost.total }.reduce(0, +)
        if status == .done && orders.isEmpty && month != planMonth { invested = data.plan?.monthly ?? 0 }
        var ids: [UUID] = []
        if status == .done && addToPortfolio {
            for o in orders {
                let t = Trade(date: .now, kind: .buy, instrument: o.instrument, quantity: o.units, price: o.nativePrice,
                              fees: o.cost.total - o.cost.spread, note: "Monthly plan \(month): estimated price and fees, correct them from your broker's note")
                data.transactions.append(t)
                ids.append(t.id)
            }
        }
        data.planLog.append(PlanMonth(month: month, status: status, date: .now, invested: status == .done ? invested : 0,
                                      trades: ids.isEmpty ? nil : ids))
        data.planLog.sort { $0.month > $1.month }
    }

    /// Clears a month's entry (this one by default) and removes the Portfolio buys it added:
    /// by id, so a buy corrected from the broker's note goes too and other trades stay.
    func undoPlanMonth(_ month: String? = nil) {
        let month = month ?? planMonth
        guard let e = data.planLog.first(where: { $0.month == month }) else { return }
        data.planLog.removeAll { $0.month == month }
        if let ids = e.trades {
            data.transactions.removeAll { ids.contains($0.id) }
        } else {
            // Entries from before the ids were kept: by the note the buys were added with.
            data.transactions.removeAll { $0.note.hasPrefix("Monthly plan \(month):") }
        }
    }

    /// Starts the plan, or restarts a stopped one: the months it was stopped count as skipped.
    func startPlan() {
        var p = data.plan ?? InvestmentPlan(startMonth: planMonth)
        if !p.enabled, let stopped = p.stoppedMonth {
            for m in PlanEngine.monthsBetween(stopped, planMonth) where !data.planLog.contains(where: { $0.month == m }) {
                data.planLog.append(PlanMonth(month: m, status: .skipped, date: .now, note: "Plan stopped"))
            }
            data.planLog.sort { $0.month > $1.month }
        }
        p.enabled = true
        p.stoppedMonth = nil
        data.plan = p
        alertsChanged()
    }

    func stopPlan() {
        data.plan?.enabled = false
        data.plan?.stoppedMonth = planMonth
        alertsChanged()
    }
}

extension AppModel {
    // MARK: advisor

    /// The facts for the advisor. `contexts` holds the 52-week / 200-day context per instrument id.
    func advisorSnapshot(contexts: [String: MarketContext] = [:], now: Date = .now) -> AdvisorSnapshot {
        let values = holdingValues()
        let base = baseLedgerPositions
        // The groups as they are now (nothing invested yet), and what the cash to invest would buy.
        let groupNow = groupTargetsActive ? groupRebalance(cash: 0) : nil
        let priced = Set(data.allocation.flatMap(\.members).filter { quotes[$0]?.price != nil || contexts[$0]?.price != nil })
        let groupPlan = groupTargetsActive ? groupRebalance(cash: data.profile.cashToInvest, canBuy: priced) : nil
        let targets = groupPlan?.targets ?? data.targets
        let ids = Set(values.keys).union(targets.filter { $0.value > 0 }.keys)
        let cal = Calendar.utcGregorian
        let year = cal.component(.year, from: now)
        // Tax is in euro, whatever the base currency.
        var headroom: Double?
        var euroLedger: Ledger?
        let euro = ledger(in: "EUR")
        if case .success(let l) = euro.ledger {
            euroLedger = l
            // With trades not converted to euro the allowance left is unknown: say nothing rather than wrong.
            if year >= data.taxRules.firstYear && euro.missing.isEmpty {
                headroom = CapitalGainsTax.years(l.sales, rules: data.taxRules, through: year).last?.headroom
            }
        }
        var holdings: [AdvisorHolding] = []
        for id in ids.sorted() {
            guard let inst = instrument(id) ?? base[id]?.instrument else { continue }
            let pos = base[id]
            let native = quotes[id]?.price ?? contexts[id]?.price
            var h = AdvisorHolding(id: id, symbol: inst.symbol, name: inst.name, currency: inst.currency,
                                   units: pos?.quantity ?? 0, value: values[id] ?? 0, costBasis: pos?.costBasis ?? 0,
                                   target: targets[id] ?? 0, price: native,
                                   basePrice: native.flatMap { toBase($0, inst.currency) },
                                   fromHigh52: contexts[id]?.fromHigh52, fromSMA200: contexts[id]?.fromSMA200)
            if !euro.missing.contains(id), let lots = euroLedger?.openLots[id], !lots.isEmpty, let n = native,
               let eur = convert(n, from: inst.currency, to: "EUR") {
                let qty = lots.map(\.quantity).reduce(0, +)
                h.unrealisedTaxGain = CapitalGainsTax.gain(selling: qty, at: eur, lots: lots)
                if let headroom { h.taxFreeUnits = CapitalGainsTax.taxFreeUnits(lots: lots, price: eur, headroom: headroom) }
            }
            holdings.append(h)
        }
        var missed = 0
        if let p = data.plan, p.enabled {
            let done = Set(data.planLog.map(\.month))
            missed = PlanEngine.months(p, through: now).dropFirst().filter { !done.contains($0) }.count
        }
        let watch = knownInstruments.filter { !ids.contains($0.id) }.map { $0.name.isEmpty ? $0.symbol : "\($0.symbol) — \($0.name)" }
        var snapshot = AdvisorSnapshot(date: now, baseCurrency: data.baseCurrency, holdings: holdings, watchlist: watch,
                               minOrder: data.rebalanceMinOrder, broker: planTariff.name,
                               planMonthly: data.plan.flatMap { $0.enabled ? $0.monthly : nil }, planDue: planDue,
                               planMissedMonths: missed, taxYear: year, taxRate: data.taxRules.rate, taxHeadroom: headroom,
                               cashBalance: cashBalances.hasAccount ? cashBalances.base : nil)
        let assets = assetBreakdown
        if assets.total > 0 {
            snapshot.assetSplit = Dictionary(uniqueKeysWithValues: AssetClass.allCases.map { ($0.rawValue, (assets.percent($0) * 10).rounded() / 10) })
            snapshot.portfolioRisk = assets.level
        }
        if let groupPlan, let groupNow {
            snapshot.groups = groupNow.groups.map {
                AdvisorGroup(name: $0.name, value: $0.value, weight: $0.weight, target: $0.target,
                             members: $0.members.map(\.id), buyable: $0.buyable,
                             ungrouped: $0.id == Allocation.unassignedID)
            }
            snapshot.groupBuys = Dictionary(groupPlan.lines.map { ($0.id, $0.buy) }, uniquingKeysWith: { a, _ in a })
        }
        return snapshot
    }

    func hasLLMKey(_ k: LLMKind) -> Bool {
        _ = secretsRevision
        return secrets.exists(account: k.keyAccount)
    }

    /// Keys that came in with full sync: providers are made again with them.
    func secretsArrived() {
        providers = [:]
        secretsRevision += 1
        Task {
            await checkPlans()
            await refreshQuotes(force: true)
        }
    }

    func setLLMKey(_ value: String, for k: LLMKind) -> Bool {
        let ok = secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: k.keyAccount)
        secretsRevision += 1
        return ok
    }

    /// Asks the chosen language model about the snapshot.
    func askAdvisor(_ s: AdvisorSnapshot, rules: [AdvisorSuggestion]) async throws -> (reply: AdvisorReply, model: String) {
        let settings = data.llm
        let key = settings.kind.needsKey ? secrets.get(account: settings.kind.keyAccount) : nil
        let answer = try await LLMClient.complete(system: AdvisorPrompt.system,
                                                  user: AdvisorPrompt.user(s, profile: data.profile, rules: rules),
                                                  settings: settings, key: key)
        guard let reply = AdvisorPrompt.parse(answer.text) else {
            throw LLMError.badResponse("the answer was not in the expected format")
        }
        return (reply, answer.model)
    }
}

extension AppModel {
    // MARK: EODHD plan features

    func isEODHD(_ pid: String) -> Bool { config(pid)?.kind == ProviderRegistry.eodhd }

    func planFeatures(_ pid: String) -> PlanFeatures? { isEODHD(pid) ? data.planFeatures[pid] : nil }

    func forgetPlan(_ pid: String) {
        data.planFeatures[pid] = nil
        planAccountRead.remove(pid)
        planProbed.remove(pid)
        planProbeRetry[pid] = nil
        streams[pid]?.stop()
        streams[pid] = nil
        streamFallback = streamFallback.filter { !$0.hasPrefix(pid + ":") }
        apiBudgets[pid] = nil
        budgetSynced[pid] = nil
    }

    /// Changes what is known of a provider's plan and applies it.
    func learnPlan(_ pid: String, _ change: (inout PlanFeatures) -> Void) {
        guard isEODHD(pid), var f = data.planFeatures[pid] else { return }
        let before = f
        change(&f)
        guard f != before else { return }
        data.planFeatures[pid] = f
        providers[pid] = nil
    }

    /// EODHD providers in use (watchlists, portfolio or active) and their keys.
    var eodhdInUse: [(id: String, key: String)] {
        let used = Set(knownInstruments.map(\.providerID)).union([data.activeProviderID])
        return data.providers.filter { $0.kind == ProviderRegistry.eodhd && used.contains($0.id) }.compactMap { c in
            guard let k = secrets.get(account: c.id + ".apiKey"), !k.isEmpty else { return nil }
            return (c.id, k)
        }
    }

    /// Learns what each EODHD plan allows, without spending API calls: the account once a run
    /// (/user is free), and the stream test at start (retried after 5 minutes when inconclusive).
    func checkPlans() async {
        for (pid, key) in eodhdInUse {
            let h = EODHDPlan.keyHash(key)
            var f = data.planFeatures[pid].flatMap { $0.keyHash == h ? $0 : nil } ?? PlanFeatures(keyHash: h)
            let before = data.planFeatures[pid]
            if !planAccountRead.contains(pid), let p = try? provider(pid) as? EODHDProvider {
                planAccountRead.insert(pid)
                budgetSynced[pid] = .now
                if let o = try? await p.account() { EODHDPlan.applyAccount(o, to: &f) }
            }
            // The allowance: /user again every 30 minutes (free), plus the calls counted since.
            let planner = EODHDPlanner.shared(key: key)
            await planner.setReserve(percent: config(pid)?.values["reservePercent"].flatMap(Double.init) ?? 10)
            if Date.now.timeIntervalSince(budgetSynced[pid] ?? .distantPast) > 1_800, let p = try? provider(pid) as? EODHDProvider {
                budgetSynced[pid] = .now
                _ = try? await p.account()
            }
            let b = await planner.currentBudget()
            if apiBudgets[pid] != b { apiBudgets[pid] = b }
            if !planProbed.contains(pid), (planProbeRetry[pid] ?? .distantPast) <= .now {
                let (a, why) = await EODHDStream.probe(key: key)
                if a == .unknown { planProbeRetry[pid] = .now.addingTimeInterval(300) } else { planProbed.insert(pid) }
                f.realtime = a
                f.realtimeNote = why
                f.checked = .now
            }
            if f != before {
                data.planFeatures[pid] = f
                providers[pid] = nil
            }
            updateStream(pid, key: key)
        }
    }

    /// Instruments whose quotes come from a live stream.
    func isStreamed(_ inst: Instrument) -> Bool {
        data.priceRoutes[inst.id] == nil && planFeatures(inst.providerID)?.realtime == .yes && streams[inst.providerID] != nil
            && !streamFallback.contains(inst.id) && EODHDPlan.stream(for: inst.symbol) != nil
    }

    func updateStream(_ pid: String, key: String) {
        guard data.planFeatures[pid]?.realtime == .yes else {
            streams[pid]?.stop()
            streams[pid] = nil
            return
        }
        var codes: [EODHDPlan.Stream: Set<String>] = [:]
        for i in knownInstruments where i.providerID == pid && !streamFallback.contains(i.id) && data.priceRoutes[i.id] == nil {
            if let m = EODHDPlan.stream(for: i.symbol) { codes[m.stream, default: []].insert(m.code) }
        }
        if streams[pid] == nil {
            streams[pid] = EODHDStream(key: key, onTick: { [weak self] s, code, price, t in
                Task { @MainActor in self?.streamTick(pid, s, code, price, t) }
            }, onRefused: { [weak self] why in
                Task { @MainActor in self?.streamRefused(pid, why) }
            })
        }
        streams[pid]?.update(codes)
    }

    func streamTick(_ pid: String, _ s: EODHDPlan.Stream, _ code: String, _ price: Double, _ t: Date) {
        for i in knownInstruments where i.providerID == pid && data.priceRoutes[i.id] == nil {
            guard let m = EODHDPlan.stream(for: i.symbol), m.stream == s, m.code.caseInsensitiveCompare(code) == .orderedSame else { continue }
            quotes[i.id] = Quote(symbol: i.symbol, price: price, previousClose: quotes[i.id]?.previousClose, time: t, delayed: false)
            streamLastTick[i.id] = .now
            streamSilentOpen[i.id] = nil
        }
    }

    func streamRefused(_ pid: String, _ why: String) {
        learnPlan(pid) { $0.realtime = .no; $0.realtimeNote = why }
        streams[pid]?.stop()
        streams[pid] = nil
    }

    /// An authorised stream does not prove every symbol streams (a test plan streams only a few).
    /// A streamed symbol that stays silent for 3 minutes of open market is polled again for this
    /// session; one that delivered once stays streamed.
    func checkStreamSilence(now: Date = .now) {
        let elapsed = lastSilenceCheck.map { now.timeIntervalSince($0) } ?? 0
        lastSilenceCheck = now
        let phase = TradingWindow.status(at: now).phase
        let usOpen = phase == .us || phase == .overlap
        var changed = Set<String>()
        for i in knownInstruments where isStreamed(i) && streamLastTick[i.id] == nil {
            guard let m = EODHDPlan.stream(for: i.symbol), m.stream != .us || usOpen else { continue }
            let s = (streamSilentOpen[i.id] ?? 0) + elapsed
            streamSilentOpen[i.id] = s
            if s >= 180 {
                streamFallback.insert(i.id)
                changed.insert(i.providerID)
            }
        }
        for pid in changed {
            if let key = secrets.get(account: pid + ".apiKey") { updateStream(pid, key: key) }
            lastPoll[pid] = nil
        }
    }

    /// Intervals the plan of this instrument's price source lacks (shown greyed out).
    func lockedIntervals(for inst: Instrument) -> Set<BarInterval> {
        planFeatures(priceSource(inst).providerID)?.intraday == .no ? Set(BarInterval.allCases.filter(\.isIntraday)) : []
    }

    /// The interval a chart can load: daily when the plan has no intraday prices.
    func usableInterval(_ iv: BarInterval, for inst: Instrument) -> BarInterval {
        lockedIntervals(for: inst).contains(iv) ? .d1 : iv
    }

    /// Why intraday is locked for this instrument's provider, nil when it isn't.
    func intradayLockNote(_ inst: Instrument) -> String? {
        guard let f = planFeatures(priceSource(inst).providerID), f.intraday == .no else { return nil }
        return f.intradayNote.isEmpty ? "Your EODHD plan has no intraday prices." : f.intradayNote
    }
}

extension AppModel {
    // MARK: cash and splits

    /// Cash by currency, and in total in the base currency at today's rates (nil: a rate is missing).
    var cashBalances: (byCurrency: [String: Double], base: Double?, hasAccount: Bool) {
        guard case .success(let l) = ledger else { return ([:], nil, false) }
        var total = 0.0
        var missing = false
        for (c, v) in l.cash where abs(v) > 0.005 {
            if let b = convert(v, from: c, to: data.baseCurrency) { total += b } else { missing = true }
        }
        return (l.cash.filter { abs($0.value) > 0.005 }, missing ? nil : total, l.hasCashAccount)
    }

    /// Asks each holding's provider for splits after its first buy (one request per holding).
    func findSplits() async -> (suggestions: [Trade], errors: [String]) {
        var out: [Trade] = [], errors: [String] = []
        // One per instrument id: a buy read back from CSV can differ from one entered here in
        // fields that are not part of the id (exchange, type) and would otherwise ask twice.
        var held: [String: Instrument] = [:]
        for t in data.transactions where t.kind == .buy && !t.instrument.isCash { held[t.instrument.id] = held[t.instrument.id] ?? t.instrument }
        for inst in held.values.sorted(by: { $0.symbol < $1.symbol }) {
            guard let p = try? provider(inst.providerID) else { continue }
            let first = data.transactions.filter { $0.instrument.id == inst.id && $0.kind == .buy }.map(\.date).min() ?? .distantPast
            do {
                let splits = try await p.splits(for: inst.symbol, from: first)
                await cache.storeSplits(splits, provider: inst.providerID, symbol: inst.symbol)
                out += PortfolioMath.splitSuggestions(splits, instrument: inst, trades: data.transactions)
            } catch ProviderError.unsupported {
            } catch {
                errors.append("\(inst.symbol): \(error.localizedDescription)")
            }
        }
        return (out, errors)
    }
}

extension AppModel {
    // MARK: trigger events

    /// Removes events from the log for good: the same bar does not come back on the next check.
    func removeTriggerEvents(_ ids: Set<UUID>) {
        TriggerLog.dismiss(data.triggerEvents.filter { ids.contains($0.id) }, in: &data.dismissedTriggers)
        data.triggerEvents.removeAll { ids.contains($0.id) }
    }

    /// Logs (and notifies) the triggers that fire on the newest bar of a chart.
    func recordTriggers(_ results: [TriggerResult], bars: [Bar], settings s: ChartSettings, instrument: Instrument) {
        guard !s.style.timeless, !results.isEmpty else { return }
        let chart = data.symbolCharts[instrument.id] != nil ? "Own chart" : "General chart"
        let events = TriggerLog.newestBar(results, bars: bars, specs: s.specs, instrumentID: instrument.id,
                                          symbol: instrument.symbol, interval: s.interval, chart: chart)
        guard !events.isEmpty else { return }
        var log = data.triggerEvents
        let added = TriggerLog.add(events, to: &log, dismissed: data.dismissedTriggers)
        guard !added.isEmpty else { return }
        data.triggerEvents = log
        for e in added {
            Notifier.shared.post(title: "\(e.symbol): \(e.rule)", body: "Trigger on the \(e.interval) chart at \(Fmt.price(e.price))")
        }
    }

    /// Watches the daily charts' triggers of the watchlist symbols with today's live price.
    /// Intraday and weekly charts are logged when they are open.
    func checkTriggers() async {
        for inst in allItems.map(\.instrument) {
            let s = data.chart(for: inst.id)
            guard s.interval == .d1, !s.style.timeless, s.triggerRules.contains(where: \.enabled),
                  let h = await history(for: inst) else { continue }
            let bars = TriggerLog.withLive(h.bars, includesToday: h.includesToday, price: quotes[inst.id]?.price)
            let outputs = Dictionary(uniqueKeysWithValues: s.specs.map { ($0.id, IndicatorEngine.compute($0, bars: bars)) })
            let results = s.triggerRules.filter(\.enabled).map { TriggerEngine.evaluate($0, bars: bars, outputs: outputs) }
            recordTriggers(results, bars: bars, settings: s, instrument: inst)
        }
    }
}
