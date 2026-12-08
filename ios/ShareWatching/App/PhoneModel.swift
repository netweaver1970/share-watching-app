// SPDX-License-Identifier: Apache-2.0
// The iPhone and iPad app's state: the same AppData as the Mac (kept in step through the encrypted
// data file, see PhoneSync), live quotes from the configured data providers, and exchange rates
// for totals in the base currency, and orders through the shared order desk (the same code as the
// Mac's trade screen).
import Foundation
import Observation
import ShareWatchingCore

@MainActor @Observable
final class PhoneModel {
    /// Everything synced. Each change is saved and synced a moment later.
    var data: AppData {
        didSet { scheduleSave() }
    }
    private(set) var quotes: [String: Quote] = [:]
    /// Why prices can't be shown, by provider configuration id ("fx" for exchange rates).
    private(set) var quoteErrors: [String: String] = [:]
    private(set) var fx: FXTable?
    private(set) var refreshing = false
    /// Bumped when an API key changes, so views asking `hasKey` update.
    private(set) var secretsRevision = 0

    let store: AppDataStore
    let secrets: any SecretStore
    let cache: BarCache
    /// The app's own folder (Application Support/ShareWatching): data.json, the sync state and base.
    let folder: URL
    @ObservationIgnored private(set) var sync: PhoneSync!
    @ObservationIgnored private var providers: [String: any MarketDataProvider] = [:]
    /// The configuration each built broker was made from: one that changed (synced from the Mac) is built again.
    @ObservationIgnored private var builtBrokers: [String: BrokerConfiguration] = [:]
    /// Orders: checking, placing, following, booking. Shared with the Mac (Core).
    @ObservationIgnored private(set) lazy var desk = OrderDesk(host: self, device: Self.deviceID)
    /// How instruments trade: recorded spreads, listings compared, NAV premium (shared with the Mac).
    @ObservationIgnored private(set) lazy var quality = TradingQualityDesk(host: self, folder: folder)

    /// This iPhone or iPad, for the orders it places (only the placing device follows an order).
    static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = "ios-" + UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Set while data from the sync is applied: saved, but not synced straight back.
    @ObservationIgnored private var applyingSync = false

    init(folder: URL? = nil, secrets: (any SecretStore)? = nil) {
        let dir = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShareWatching", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.folder = dir
        store = AppDataStore(directory: dir)
        data = store.load()
        // Keys in this device's Keychain, with their change times beside the data (times only), so
        // full sync can tell which device changed a key last.
        self.secrets = secrets ?? TrackingSecretStore(KeychainStore(service: "com.sharewatching.ios"),
                                                      timesFile: dir.appendingPathComponent("secret-times.json"))
        cache = BarCache()
        fx = Self.loadFXCache()
        sync = PhoneSync(folder: dir, model: self)
    }

    /// Whether this device has data of its own yet (saved, or from a sync), rather than the demo start.
    var hasLocalFile: Bool { FileManager.default.fileExists(atPath: store.url.path) }

    private func scheduleSave() {
        if applyingSync { try? store.save(data); return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
            self.sync.syncSoon()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        try? store.save(data)
    }

    /// Takes data from the sync without syncing it straight back.
    func replaceFromSync(_ new: AppData) {
        applyingSync = true
        data = new
        applyingSync = false
        providers = [:]
    }

    // MARK: providers and keys

    func config(_ id: String) -> ProviderConfiguration? { data.providers.first { $0.id == id } }

    /// Where an instrument's prices come from: its price route when set, else its own provider.
    func priceSource(_ inst: Instrument) -> (providerID: String, symbol: String) {
        if let r = data.priceRoutes[inst.id], config(r.providerID) != nil { return (r.providerID, r.symbol) }
        return (inst.providerID, inst.symbol)
    }

    func provider(_ configID: String) throws -> any MarketDataProvider {
        if let p = providers[configID] { return p }
        guard let c = config(configID) else { throw ProviderError.notConfigured("provider \(configID) was removed") }
        if c.kind == ProviderRegistry.saxoPrices {
            guard let b = saxoBroker(for: c) else {
                throw ProviderError.unsupported("there is no Saxo connection; add one on the Mac under Settings → Brokers")
            }
            let p = SaxoPriceProvider(id: c.id, name: c.name, broker: b)
            providers[configID] = p
            return p
        }
        if c.kind == ProviderRegistry.command {
            throw ProviderError.unsupported("“\(c.name)” runs a program on the Mac; it can't run on iPhone or iPad")
        }
        var cfg = c
        if let f = data.planFeatures[configID] { cfg.values.merge(f.providerValues) { _, new in new } }
        let p = try ProviderRegistry.shared.make(cfg, secrets: secrets)
        providers[configID] = p
        return p
    }

    // MARK: brokers and signing in

    /// A broker built from its configuration, through the order desk: one instance serves both
    /// prices and orders (Saxo replaces the refresh token on each use, so two would sign each
    /// other out). Built again when its configuration changed.
    func broker(_ id: String) -> (any Broker)? {
        guard let c = data.brokers.first(where: { $0.id == id }) else { return nil }
        if builtBrokers[id] != c { desk.rebuild(id); builtBrokers[id] = c }
        return try? desk.broker(id)
    }

    /// The Saxo connection behind a "Saxo Bank (prices)" provider, with this device's own session.
    /// The iPhone signs in by itself: Saxo replaces the refresh token on each use, so the Mac's
    /// session can't be shared (it isn't synced, even with full sync).
    func saxoBroker(for c: ProviderConfiguration) -> SaxoBroker? {
        data.saxoPriceConnection(c).flatMap { broker($0.id) as? SaxoBroker }
    }

    /// Signed in or out on this device: the providers are made again and prices asked.
    func saxoSessionChanged() {
        secretsRevision += 1
        providers = providers.filter { config($0.key)?.kind != ProviderRegistry.saxoPrices }
        quoteErrors = [:]
        Task { await refreshQuotes() }
    }

    func signOut(broker id: String) async {
        await (broker(id) as? any BrowserSignIn)?.signOut()
        saxoSessionChanged()
    }

    /// The secret fields (API keys) of a provider: kept in this device's Keychain, and synced only
    /// when full sync (`AppData.syncSecrets`) is on.
    func secretFields(_ c: ProviderConfiguration) -> [ProviderField] {
        ProviderRegistry.shared.fields(for: c).filter(\.secret)
    }

    func hasKey(_ providerID: String, _ field: String) -> Bool {
        _ = secretsRevision
        return secrets.exists(account: providerID + "." + field)
    }

    func setKey(_ value: String, providerID: String, field: String) {
        secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: providerID + "." + field)
        secretsRevision += 1
        providers[providerID] = nil
        quoteErrors[providerID] = nil
        if data.syncSecrets { sync.syncSoon() }
    }

    /// Keys arrived through full sync: providers are made again with them.
    func secretsArrived() {
        secretsRevision += 1
        providers = [:]
        quoteErrors = [:]
        Task { await refreshQuotes() }
    }

    /// Providers the watchlists and holdings get their prices from.
    var providersInUse: [ProviderConfiguration] {
        let ids = Set(knownInstruments.map { priceSource($0).providerID })
        return data.providers.filter { ids.contains($0.id) }
    }

    /// A provider whose required key is missing on this device.
    func missingKey(_ c: ProviderConfiguration) -> ProviderField? {
        secretFields(c).first { !$0.optional && !hasKey(c.id, $0.key) }
    }

    // MARK: instruments and quotes

    var allItems: [WatchItem] { data.watchlists.flatMap(\.items) }

    var knownInstruments: [Instrument] {
        var seen = Set<String>(), out: [Instrument] = []
        for i in allItems.map(\.instrument) + data.transactions.map(\.instrument) where !i.isCash && seen.insert(i.id).inserted {
            out.append(i)
        }
        return out
    }

    func instrument(_ id: String) -> Instrument? { knownInstruments.first { $0.id == id } }

    /// Why an instrument has no price here, if it has none.
    func priceProblem(_ inst: Instrument) -> String? {
        let pid = priceSource(inst).providerID
        if quotes[inst.id] != nil { return nil }
        return quoteErrors[pid]
    }

    /// Latest quotes for everything in the watchlists and the portfolio, one request per provider.
    func refreshQuotes() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        async let rates: Void = refreshFX()
        var byProvider: [String: [Instrument]] = [:]
        for i in knownInstruments { byProvider[priceSource(i).providerID, default: []].append(i) }
        await withTaskGroup(of: (String, [Instrument], Result<[Quote], Error>).self) { group in
            for (pid, insts) in byProvider {
                let p: any MarketDataProvider
                do { p = try provider(pid) } catch {
                    quoteErrors[pid] = Self.explain(error, config(pid))
                    continue
                }
                let asked = insts.map { priceSource($0).symbol }
                group.addTask {
                    let r: Result<[Quote], Error>
                    do { r = .success(try await p.quotes(for: asked)) }
                    catch { r = .failure(error) }
                    return (pid, insts, r)
                }
            }
            for await (pid, insts, result) in group {
                switch result {
                case .success(let qs):
                    quoteErrors[pid] = nil
                    for q in qs {
                        if let inst = insts.first(where: { priceSource($0).symbol.caseInsensitiveCompare(q.symbol) == .orderedSame })
                            ?? (insts.count == 1 ? insts.first : nil) {
                            quotes[inst.id] = q
                            quality.record(inst.id, q)
                        }
                    }
                case .failure(let e):
                    quoteErrors[pid] = Self.explain(e, config(pid))
                }
            }
        }
        await rates
    }

    static func explain(_ e: Error, _ c: ProviderConfiguration?) -> String {
        let name = c?.name ?? "The data provider"
        if c?.kind == ProviderRegistry.saxoPrices {
            let signIn: Bool = switch (e as? ProviderError, e as? BrokerError) {
            case (.notConfigured?, _), (_, .notSignedIn?): true
            default: false
            }
            if signIn { return "\(name): sign in to Saxo on this device under Sync & Keys (the Mac's sign-in can't be shared)." }
        }
        if case .notConfigured? = e as? ProviderError {
            return "\(name): no API key on this device. Add it under Sync & Keys, or turn on full sync there to bring the Mac's keys."
        }
        return "\(name): \(e.localizedDescription)"
    }

    /// Daily bars (cached) for the chart and its context numbers.
    func bars(for inst: Instrument, interval: BarInterval = .d1) async throws -> [Bar] {
        let src = priceSource(inst)
        let p = try provider(src.providerID)
        let range = DateInterval(start: .now.addingTimeInterval(-interval.defaultLookback), end: .now)
        return try await cache.bars(provider: p, symbol: src.symbol, interval: interval, range: range)
    }

    /// The intervals a chart of this instrument can show: the provider's own (intraday ones
    /// included), and day, week and month (coarser bars are built from finer ones).
    func chartIntervals(_ inst: Instrument) -> [BarInterval] {
        let native = (try? provider(priceSource(inst).providerID))?.capabilities.intervals ?? [.d1]
        return BarInterval.allCases.filter { native.contains($0) || [.d1, .w1, .mn1].contains($0) }
    }

    // MARK: currencies

    var baseSign: String { Currencies.symbol(data.baseCurrency) }

    func fxFactor(_ currency: String, on date: Date? = nil) -> Double? {
        if currency.isEmpty { return 1 }
        let a = Currencies.major(currency), b = Currencies.major(data.baseCurrency)
        if a.code == b.code { return a.factor / b.factor }
        guard data.convertCurrencies else { return nil }
        return fx?.factor(from: currency, to: data.baseCurrency, on: date)
    }

    func toBase(_ amount: Double, _ currency: String, on date: Date? = nil) -> Double? {
        fxFactor(currency, on: date).map { amount * $0 }
    }

    static var fxCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ShareWatching/fx.json")
    }

    static func loadFXCache() -> FXTable? {
        try? JSONDecoder.app.decode(FXTable.self, from: Data(contentsOf: fxCacheURL))
    }

    /// ECB rates: the history once (trades are converted at their date), then the daily file.
    func refreshFX() async {
        let foreign = knownInstruments.contains { !$0.currency.isEmpty && Currencies.major($0.currency).code != Currencies.major(data.baseCurrency).code }
        guard foreign, data.convertCurrencies else { return }
        let now = Date.now
        let needHistory = fx == nil || (fx?.days.count ?? 0) < 1_000 || now.timeIntervalSince(fx!.fetched) > 7 * 86_400
        guard needHistory || now.timeIntervalSince(fx!.fetched) > 6 * 3_600 else { return }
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

    // MARK: portfolio

    /// Fees are in the base (account) currency: how to bring them to a listing's units.
    var feeCurrency: PortfolioMath.FeeCurrency {
        let base = data.baseCurrency, table = data.convertCurrencies ? fx : nil
        return PortfolioMath.FeeCurrency(account: base) { to, date in
            let a = Currencies.major(base), b = Currencies.major(to)
            if a.code == b.code { return a.factor / b.factor }
            return table?.factor(from: base, to: to, on: date)
        }
    }

    /// Positions in each listing's own currency.
    var ledger: Result<Ledger, Error> {
        Result { try PortfolioMath.ledger(data.transactions, method: data.costMethod, fees: feeCurrency) }
    }

    /// The same with every trade converted to the base currency at its date (costs in the base).
    var baseLedger: Result<Ledger, Error> {
        let target = Currencies.major(data.baseCurrency).code
        let foreign = data.transactions.contains { !$0.instrument.currency.isEmpty && Currencies.major($0.instrument.currency).code != target }
        guard foreign, let fx, data.convertCurrencies else { return ledger }
        let c = PortfolioMath.converted(data.transactions, to: data.baseCurrency, fx: fx, feesIn: data.baseCurrency)
        return Result { try PortfolioMath.ledger(c.trades, method: data.costMethod) }
    }

    struct Holding: Identifiable {
        var position: Position
        var price: Double?
        var quote: Quote?
        /// In the base currency: today's value (nil without a price or rate) and what it cost.
        var value: Double?
        var cost: Double
        var id: String { position.id }
        var gain: Double? { value.map { $0 - cost } }
        var gainPercent: Double? { cost > 0 ? gain.map { $0 / cost * 100 } : nil }
    }

    struct Summary {
        var holdings: [Holding]
        /// Cash per currency, and all of it in the base currency (nil when a rate is missing).
        var cash: [(currency: String, amount: Double)]
        var total: Double
        var cost: Double
        var unpriced: Int
        var error: String?
    }

    var summary: Summary {
        let l: Ledger
        switch ledger {
        case .success(let x): l = x
        case .failure(let e): return Summary(holdings: [], cash: [], total: 0, cost: 0, unpriced: 0, error: e.localizedDescription)
        }
        let baseCosts: [String: Double] = (try? baseLedger.get()).map { Dictionary(uniqueKeysWithValues: $0.positions.map { ($0.id, $0.costBasis) }) } ?? [:]
        var holdings: [Holding] = []
        var total = 0.0, cost = 0.0, unpriced = 0
        for p in l.positions where p.quantity > 0.000_000_1 && !p.instrument.isCash {
            let q = quotes[p.id]
            let value = p.marketValue(q?.price).flatMap { toBase($0, p.instrument.currency) }
            let c = baseCosts[p.id] ?? toBase(p.costBasis, p.instrument.currency) ?? p.costBasis
            holdings.append(Holding(position: p, price: q?.price, quote: q, value: value, cost: c))
            cost += c
            if let value { total += value } else { total += c; unpriced += 1 }
        }
        let cash = l.cash.filter { abs($0.value) > 0.005 }.sorted { $0.key < $1.key }.map { (currency: $0.key, amount: $0.value) }
        for c in cash { total += toBase(c.amount, c.currency) ?? 0 }
        holdings.sort { ($0.value ?? $0.cost) > ($1.value ?? $1.cost) }
        return Summary(holdings: holdings, cash: cash, total: total, cost: cost, unpriced: unpriced, error: nil)
    }

    func position(_ id: String) -> Position? {
        (try? ledger.get())?.positions.first { $0.id == id && $0.quantity > 0 }
    }

    // MARK: watchlists

    /// Providers a symbol can be added from here ("command" ones can't run on iPhone or iPad).
    var addableProviders: [ProviderConfiguration] {
        data.providers.filter { $0.kind != ProviderRegistry.command }
    }

    /// Search one provider; nil when it has no search (add the symbol as typed instead).
    func search(_ query: String, providerID: String) async throws -> [Instrument]? {
        let p = try provider(providerID)
        guard p.capabilities.search else { return nil }
        return try await p.search(query)
    }

    func add(_ inst: Instrument, to listID: UUID?) {
        data.addToWatchlist(inst, list: listID)
        Task { await refreshQuotes() }
    }

    // MARK: journal

    func addJournal(_ e: JournalEntry) {
        data.journal.insert(e, at: 0)
    }
}

// MARK: trading

extension PhoneModel: TradingQualityHost {
    func isinForListings(_ inst: Instrument) async -> String? { await findISIN(inst)?.isin }
}

extension PhoneModel: OrderDeskHost {
    func latestPrice(_ inst: Instrument) -> Double? { quotes[inst.id]?.price }
    func latestQuote(_ id: String) -> Quote? { quotes[id] }

    /// Any currency to any other (e.g. to euro for fees); nil without a rate.
    func convert(_ amount: Double, from: String, to: String, on date: Date?) -> Double? {
        if from.isEmpty { return amount }
        let a = Currencies.major(from), b = Currencies.major(to)
        if a.code == b.code { return amount * a.factor / b.factor }
        guard data.convertCurrencies else { return nil }
        return fx?.factor(from: from, to: to, on: date).map { amount * $0 }
    }

    var portfolioPositions: [Position] { (try? ledger.get())?.positions ?? [] }

    func holdingValues() -> [String: Double] {
        Dictionary(summary.holdings.map { ($0.id, $0.value ?? $0.cost) }, uniquingKeysWith: +)
    }

    /// The per-ETF targets (the Mac also derives them from target groups).
    var effectiveTargets: [String: Double] { data.targets }

    /// The instrument's ISIN: the saved one, one in its name, or the data provider's (asked once).
    func findISIN(_ inst: Instrument) async -> (isin: String, note: String?)? {
        if let s = data.costInfo(for: inst).isin, !s.isEmpty { return (s, nil) }
        if let n = ISIN.find(in: inst.name) { return (n, "From the instrument's name.") }
        guard let p = try? provider(priceSource(inst).providerID),
              let found = try? await p.isin(for: inst), ISIN.isValid(found) else { return nil }
        return (found.uppercased(), "Found by \(config(priceSource(inst).providerID)?.name ?? p.displayName): check it on the broker's order screen.")
    }
}
