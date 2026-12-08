// SPDX-License-Identifier: Apache-2.0
// How an ETF or share trades on the exchange, rather than what it holds: the bid–ask spread now
// and what it usually is through the day (from the spreads this device recorded with each price
// refresh), every exchange listing of it side by side (spread, volume, currency) to find the
// cheapest place to trade, and the premium or discount to the fund's published NAV when a source
// for it is set up. Shared by the Mac and the iPhone; the order screens use it for their warnings.
import Foundation

// MARK: recorded spreads

/// One recorded spread: when the quote was, and its full bid–ask spread in percent of the middle.
public struct SpreadSample: Codable, Hashable, Sendable {
    public var time: Date
    public var spread: Double
    public init(time: Date, spread: Double) {
        self.time = time
        self.spread = spread
    }
}

/// The spreads this device saw, by Instrument.id. Kept beside the data file, not synced: each
/// device records what it sees.
public struct SpreadLog: Codable, Sendable, Equatable {
    public var samples: [String: [SpreadSample]] = [:]
    public init(samples: [String: [SpreadSample]] = [:]) { self.samples = samples }

    /// At most one sample per quarter hour of quote time, for 90 days (enough for a profile by
    /// hour; the file stays small).
    public static let minimumGap: TimeInterval = 900
    public static let keepDays: Double = 90
    public static let maxPerInstrument = 3_000
    /// A wider spread than this is a quote outside trading hours, not a price to trade at.
    public static let implausible = 15.0

    /// Records the quote's spread; false when it has none, is implausible, or comes too soon
    /// after the last one (a quote that did not change while the market is shut comes again).
    @discardableResult
    public mutating func record(_ id: String, _ q: Quote) -> Bool {
        guard let s = q.spreadPercent, s.isFinite, s >= 0, s < Self.implausible else { return false }
        var list = samples[id] ?? []
        if let last = list.last, q.time.timeIntervalSince(last.time) < Self.minimumGap { return false }
        list.append(SpreadSample(time: q.time, spread: s))
        let cutoff = q.time.addingTimeInterval(-Self.keepDays * 86_400)
        list.removeAll { $0.time < cutoff }
        if list.count > Self.maxPerInstrument { list.removeFirst(list.count - Self.maxPerInstrument) }
        samples[id] = list
        return true
    }

    static func file(_ folder: URL) -> URL { folder.appendingPathComponent("spreads.json") }

    public static func load(from folder: URL) -> SpreadLog {
        (try? JSONDecoder.app.decode(SpreadLog.self, from: Data(contentsOf: file(folder)))) ?? SpreadLog()
    }

    public func save(to folder: URL) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? e.encode(self).write(to: Self.file(folder), options: .atomic)
    }
}

/// What the recorded spreads say: the usual spread, and by hour of the day.
public struct SpreadProfile: Sendable, Equatable {
    public struct Hour: Sendable, Equatable, Identifiable {
        public var hour: Int
        public var median: Double
        public var count: Int
        public var id: Int { hour }
    }

    public var median: Double
    public var count: Int
    /// Trading days with a sample.
    public var days: Int
    public var from: Date
    public var hours: [Hour]

    /// Enough to say what is usual: 20 samples over at least two days.
    public var enough: Bool { count >= 20 && days >= 2 }

    /// Noticeably wider than usual: half as wide again, and at least 0.02 points more.
    public func isWide(_ spread: Double) -> Bool {
        enough && spread > max(median * 1.5, median + 0.02)
    }

    /// The hours whose usual spread is widest and narrowest (hours with at least 3 samples).
    public var widest: Hour? { hours.filter { $0.count >= 3 }.max { $0.median < $1.median } }
    public var narrowest: Hour? { hours.filter { $0.count >= 3 }.min { $0.median < $1.median } }

    public static func make(_ samples: [SpreadSample], calendar: Calendar = .current) -> SpreadProfile? {
        guard !samples.isEmpty else { return nil }
        let byHour = Dictionary(grouping: samples) { calendar.component(.hour, from: $0.time) }
        let hours = byHour.map { Hour(hour: $0.key, median: median($0.value.map(\.spread)), count: $0.value.count) }
            .sorted { $0.hour < $1.hour }
        let days = Set(samples.map { calendar.startOfDay(for: $0.time) }).count
        return SpreadProfile(median: median(samples.map(\.spread)), count: samples.count, days: days,
                             from: samples.map(\.time).min()!, hours: hours)
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

// MARK: listings

/// One exchange listing of the instrument, as Saxo has it.
public struct ListingQuality: Identifiable, Sendable, Equatable {
    /// Saxo's instrument: its symbol ("VWCE:xetr"), exchange and trading currency.
    public var instrument: Instrument
    /// Saxo's key ("12345:Etf").
    public var key: String
    public var quote: Quote?
    /// Units traded per day and their value (in the listing's currency), over the last 20 trading
    /// days that have a volume. nil: Saxo gave no volume.
    public var averageVolume: Double?
    public var averageTurnover: Double?
    /// Saxo's primary listing of it.
    public var primary: Bool
    /// The listing the instrument's own prices come from.
    public var current: Bool

    public var id: String { key }
    public var spread: Double? { quote?.spreadPercent }

    public init(instrument: Instrument, key: String, quote: Quote? = nil, averageVolume: Double? = nil,
                averageTurnover: Double? = nil, primary: Bool = false, current: Bool = false) {
        self.instrument = instrument
        self.key = key
        self.quote = quote
        self.averageVolume = averageVolume
        self.averageTurnover = averageTurnover
        self.primary = primary
        self.current = current
    }
}

/// The listings found, and when.
public struct ListingCheck: Sendable, Equatable {
    public var listings: [ListingQuality]
    public var checked: Date
    /// The ISIN searched by (nil: by the instrument's code).
    public var isin: String?
    public init(listings: [ListingQuality], checked: Date, isin: String?) {
        self.listings = listings
        self.checked = checked
        self.isin = isin
    }
    public var best: ListingQuality? { TradingQuality.best(listings) }
    public var current: ListingQuality? { listings.first(where: \.current) }
}

// MARK: NAV

/// Where a fund's published NAV comes from: a data provider and its symbol there (a custom HTTP
/// provider reading the issuer's page, for example), and the NAV's currency when it is not the
/// listing's.
public struct NAVSource: Codable, Hashable, Sendable {
    public var providerID: String
    public var symbol: String
    public var currency: String?
    public init(providerID: String, symbol: String, currency: String? = nil) {
        self.providerID = providerID
        self.symbol = symbol
        self.currency = currency
    }
}

/// A NAV against the exchange price of the same day.
public struct NAVReading: Sendable, Equatable {
    /// The NAV in the listing's currency, and the day it is for.
    public var nav: Double
    public var navDate: Date
    /// The exchange price it is compared with: that day's close when known, else the latest.
    public var price: Double
    public var sameDay: Bool
    /// Positive: the exchange price is above the NAV (a premium).
    public var premium: Double { (price / nav - 1) * 100 }
}

// MARK: analysis

public enum TradingQuality {
    /// What crossing half the spread costs on an order of this size (half on each order).
    public static func spreadCost(_ amount: Double, spread: Double) -> Double { amount * spread / 100 / 2 }

    /// The cheapest listing to trade: the narrowest spread; within 0.01 points, the one prices
    /// already come from, then the primary listing, then the larger daily volume.
    public static func best(_ listings: [ListingQuality]) -> ListingQuality? {
        let quoted = listings.filter { $0.spread != nil }
        guard let narrowest = quoted.compactMap(\.spread).min() else { return nil }
        return quoted.filter { $0.spread! <= narrowest + 0.01 }.max { a, b in
            (a.current ? 1 : 0, a.primary ? 1 : 0, a.averageVolume ?? 0) < (b.current ? 1 : 0, b.primary ? 1 : 0, b.averageVolume ?? 0)
        }
    }

    /// Average daily volume and turnover over the last 20 bars that have a volume.
    public static func averageVolume(_ bars: [Bar]) -> (volume: Double, turnover: Double)? {
        let withVolume = bars.filter { ($0.volume ?? 0) > 0 }.suffix(20)
        guard !withVolume.isEmpty else { return nil }
        let n = Double(withVolume.count)
        return (withVolume.reduce(0) { $0 + $1.volume! } / n, withVolume.reduce(0) { $0 + $1.volume! * $1.close } / n)
    }

    /// The order size you usually trade in this instrument (median of its buys and sells), else
    /// across all your buys and sells (converted), in the instrument's currency; nil without any.
    public static func usualOrder(_ inst: Instrument, transactions: [Trade],
                                  convert: (Double, String, String) -> Double?) -> Double? {
        let trades = transactions.filter { $0.kind == .buy || $0.kind == .sell }
        let own = trades.filter { $0.instrument.id == inst.id }.map { $0.quantity * $0.price }.filter { $0 > 0 }
        if !own.isEmpty { return SpreadProfile.median(own) }
        let all = trades.compactMap { t -> Double? in
            let a = t.quantity * t.price
            guard a > 0 else { return nil }
            return t.instrument.currency == inst.currency || t.instrument.currency.isEmpty || inst.currency.isEmpty
                ? a : convert(a, t.instrument.currency, inst.currency)
        }
        return all.isEmpty ? nil : SpreadProfile.median(all)
    }

    /// The listing an instrument's prices come from among Saxo's: by Saxo key when it is priced
    /// through Saxo, else the one on its exchange in its currency.
    static func currentIndex(_ found: [SaxoPriceProvider.SaxoListing], of inst: Instrument, saxoKey: SaxoPriceProvider.SaxoKey?) -> Int? {
        if let k = saxoKey { return found.firstIndex { $0.key == k } }
        let ranked = SaxoPriceProvider.rank(found.map { ($0.instrument, $0.key) }, for: inst)
        guard let top = ranked.first else { return nil }
        let exchange = inst.symbol.split(separator: ".").dropFirst().first.map(String.init) ?? inst.exchange
        guard !exchange.isEmpty, SaxoPriceProvider.sameExchange(top.0.exchange, exchange),
              inst.currency.isEmpty || top.0.currency.caseInsensitiveCompare(inst.currency) == .orderedSame else { return nil }
        return found.firstIndex { $0.key == top.1 }
    }

    /// Warnings for an order in `inst` of about `amount` (its currency): a spread wider than
    /// usual, a listing elsewhere that is noticeably cheaper.
    public static func warnings(spread: Double?, profile: SpreadProfile?, check: ListingCheck?,
                                amount: Double?, currency: String) -> [String] {
        var out: [String] = []
        if let s = spread, let p = profile, p.isWide(s) {
            out.append("The spread is \(pct(s)) now, against \(pct(p.median)) usually (\(p.count) readings over \(p.days) days). A limit order, or trading at another time, costs less.")
        }
        if let c = check, let best = c.best, let cur = c.current, best.key != cur.key,
           let bs = best.spread, let cs = spread ?? cur.spread, cs - bs >= 0.05 {
            var line = "\(best.instrument.symbol) (\(best.instrument.exchange), \(best.instrument.currency)) quotes a spread of \(pct(bs)) against \(pct(cs)) here"
            if let a = amount, a > 0 {
                line += ": about \(money(spreadCost(a, spread: cs) - spreadCost(a, spread: bs), currency)) less on \(money(a, currency))"
            }
            line += "."
            if best.instrument.currency.caseInsensitiveCompare(currency) != .orderedSame, !currency.isEmpty {
                line += " It trades in \(best.instrument.currency): your bank's exchange cost comes on top."
            }
            out.append(line)
        }
        return out
    }

    /// 12.3K, 4.5M.
    public static func compact(_ v: Double) -> String { v.formatted(.number.notation(.compactName).precision(.significantDigits(2))) }
    public static func pct(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) + "%" }
    public static func money(_ v: Double, _ ccy: String) -> String {
        v.formatted(.number.precision(.fractionLength(v < 10 ? 2 : 0))) + (ccy.isEmpty ? "" : " " + ccy)
    }
}

// MARK: the desk both apps use

/// What the trading-quality desk needs from the app (the Mac's AppModel, the iPhone's PhoneModel).
@MainActor public protocol TradingQualityHost: AnyObject {
    var data: AppData { get set }
    func latestQuote(_ id: String) -> Quote?
    func convert(_ amount: Double, from: String, to: String, on date: Date?) -> Double?
    func priceSource(_ inst: Instrument) -> (providerID: String, symbol: String)
    func provider(_ configID: String) throws -> any MarketDataProvider
    /// The instrument's ISIN when known or found (nil: search by code).
    func isinForListings(_ inst: Instrument) async -> String?
}

@MainActor @Observable
public final class TradingQualityDesk {
    @ObservationIgnored public weak var host: (any TradingQualityHost)?
    /// The data folder: the spread log is kept there (nil: not kept, for tests).
    @ObservationIgnored let folder: URL?
    public private(set) var log: SpreadLog
    /// The last listing check per Instrument.id (this session only: prices move).
    public private(set) var checks: [String: ListingCheck] = [:]
    public private(set) var checking: Set<String> = []
    public private(set) var checkErrors: [String: String] = [:]
    public private(set) var navReadings: [String: NAVReading] = [:]
    public private(set) var navErrors: [String: String] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public init(host: (any TradingQualityHost)? = nil, folder: URL?) {
        self.host = host
        self.folder = folder
        log = folder.map(SpreadLog.load(from:)) ?? SpreadLog()
    }

    // MARK: spreads

    /// Called with each new quote: its spread goes into the log (saved a moment later).
    public func record(_ instrumentID: String, _ q: Quote) {
        guard q.spreadPercent != nil else { return }
        var l = log
        guard l.record(instrumentID, q) else { return }
        log = l
        guard let folder else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            self.log.save(to: folder)
        }
    }

    public func saveNow() {
        saveTask?.cancel()
        if let folder { log.save(to: folder) }
    }

    public func profile(_ instrumentID: String) -> SpreadProfile? {
        SpreadProfile.make(log.samples[instrumentID] ?? [])
    }

    // MARK: listings

    /// The Saxo price source to find listings with: the one the instrument is priced through,
    /// else the first set up. nil: none, or it can't be built (no Saxo connection).
    func saxo(for inst: Instrument) -> SaxoPriceProvider? {
        guard let host else { return nil }
        let routed = host.priceSource(inst).providerID
        let ids = [routed] + host.data.providers.filter { $0.kind == ProviderRegistry.saxoPrices }.map(\.id)
        for id in ids where host.data.providers.first(where: { $0.id == id })?.kind == ProviderRegistry.saxoPrices {
            if let p = try? host.provider(id) as? SaxoPriceProvider { return p }
        }
        return nil
    }

    /// Whether listings can be compared here (a Saxo price source is set up).
    public func canCheckListings() -> Bool {
        host?.data.providers.contains { $0.kind == ProviderRegistry.saxoPrices } ?? false
    }

    /// Finds every listing at Saxo with its bid, ask and volume (a search, a price request per
    /// asset type, and one daily chart per listing; at most 12 listings).
    public func checkListings(_ inst: Instrument) async {
        guard let host, !checking.contains(inst.id) else { return }
        checking.insert(inst.id)
        defer { checking.remove(inst.id) }
        guard let saxo = saxo(for: inst) else {
            checkErrors[inst.id] = canCheckListings()
                ? "Sign in to Saxo first: listings are compared with Saxo's prices."
                : "Comparing listings needs Saxo prices: add “Saxo Bank (prices)” as a data provider, with a Saxo connection."
            return
        }
        let isin = await host.isinForListings(inst)
        do {
            var found = try await saxo.listings(of: inst, isin: isin)
            // The instrument's own Saxo key, when its prices come from Saxo.
            let src = host.priceSource(inst)
            var ownKey: SaxoPriceProvider.SaxoKey?
            if host.data.providers.first(where: { $0.id == src.providerID })?.kind == ProviderRegistry.saxoPrices {
                ownKey = try? await saxo.key(src.symbol)
            }
            let currentAt = TradingQuality.currentIndex(found, of: inst, saxoKey: ownKey)
            let currentKey = currentAt.map { found[$0].key }
            // The current and primary listings first, then by currency like the instrument's; 12 at most.
            found = found.enumerated().sorted { a, b in
                func rank(_ l: SaxoPriceProvider.SaxoListing) -> Int {
                    (l.key == currentKey ? 4 : 0) + (l.primary ? 2 : 0) + (l.instrument.currency == inst.currency ? 1 : 0)
                }
                return rank(a.element) != rank(b.element) ? rank(a.element) > rank(b.element) : a.offset < b.offset
            }.map(\.element)
            found = Array(found.prefix(12))
            let quotes = (try? await saxo.quotes(for: found.map(\.key.symbol))) ?? []
            var out: [ListingQuality] = []
            for l in found {
                let bars = (try? await saxo.recentDailyBars(l.key.symbol)) ?? []
                let v = TradingQuality.averageVolume(bars)
                out.append(ListingQuality(instrument: l.instrument, key: l.key.symbol, quote: quotes.first { $0.symbol == l.key.symbol },
                                          averageVolume: v?.volume, averageTurnover: v?.turnover, primary: l.primary, current: l.key == currentKey))
            }
            if out.isEmpty {
                checkErrors[inst.id] = isin == nil
                    ? "Saxo has no listing of \(inst.symbol). With its ISIN (on the order screen) the search finds every listing."
                    : "Saxo has no exchange listing of \(isin!)."
            } else {
                checkErrors[inst.id] = nil
            }
            checks[inst.id] = ListingCheck(listings: out, checked: .now, isin: isin)
        } catch {
            checkErrors[inst.id] = error.localizedDescription
        }
    }

    // MARK: NAV

    /// The NAV from the instrument's NAV source, against the exchange close of that day (from
    /// `bars`, daily) or else the latest price.
    public func readNAV(_ inst: Instrument, bars: [Bar]) async {
        guard let host, let src = host.data.navSources[inst.id] else {
            navReadings[inst.id] = nil
            navErrors[inst.id] = nil
            return
        }
        do {
            let p = try host.provider(src.providerID)
            guard let q = try await p.quotes(for: [src.symbol]).first else {
                throw ProviderError.badResponse("no NAV for \(src.symbol)")
            }
            let navCurrency = src.currency?.isEmpty == false ? src.currency! : inst.currency
            guard let nav = navCurrency.caseInsensitiveCompare(inst.currency) == .orderedSame
                    ? q.price : host.convert(q.price, from: navCurrency, to: inst.currency, on: q.time) else {
                throw ProviderError.badResponse("no exchange rate from \(navCurrency) to \(inst.currency)")
            }
            let day = Calendar.current.startOfDay(for: q.time)
            let close = bars.last { Calendar.current.startOfDay(for: $0.time) == day }?.close
            guard let price = close ?? host.latestQuote(inst.id)?.price ?? bars.last?.close else {
                throw ProviderError.badResponse("no exchange price of \(inst.symbol) to compare with")
            }
            navReadings[inst.id] = NAVReading(nav: nav, navDate: q.time, price: price, sameDay: close != nil)
            navErrors[inst.id] = nil
        } catch {
            navReadings[inst.id] = nil
            navErrors[inst.id] = error.localizedDescription
        }
    }

    public func setNAVSource(_ inst: Instrument, _ src: NAVSource?) {
        host?.data.navSources[inst.id] = src
        navReadings[inst.id] = nil
        navErrors[inst.id] = nil
    }

    // MARK: for the order screens

    /// The usual order size for the instrument, in its currency.
    public func usualOrder(_ inst: Instrument) -> Double? {
        guard let host else { return nil }
        return TradingQuality.usualOrder(inst, transactions: host.data.transactions) { [weak host] a, f, t in
            host?.convert(a, from: f, to: t, on: nil)
        }
    }

    /// Warnings for an order of `amount` (the instrument's currency; nil: the usual size).
    public func warnings(_ inst: Instrument, amount: Double?) -> [String] {
        TradingQuality.warnings(spread: host?.latestQuote(inst.id)?.spreadPercent, profile: profile(inst.id),
                                check: checks[inst.id], amount: amount ?? usualOrder(inst), currency: inst.currency)
    }
}
