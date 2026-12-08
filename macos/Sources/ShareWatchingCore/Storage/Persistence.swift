// SPDX-License-Identifier: Apache-2.0
// Everything the user sets up, saved as JSON in ~/Library/Application Support/ShareWatching.
import Foundation

public struct WatchItem: Codable, Hashable, Identifiable, Sendable {
    public var instrument: Instrument
    public var id: String { instrument.id }
    public init(instrument: Instrument) { self.instrument = instrument }
}

public struct Watchlist: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var items: [WatchItem]
    public init(id: UUID = UUID(), name: String, items: [WatchItem] = []) {
        self.id = id
        self.name = name
        self.items = items
    }
}

public struct ChartSettings: Codable, Hashable, Sendable {
    public var interval: BarInterval = .d1
    public var style: ChartStyle = .candles
    public var showVolume = true
    public var sma: Int? = 50
    public var ema: Int? = 20
    public var bollinger = false
    public var vwap = false
    public var rsi = true
    public var macd = false
    /// The user's indicators. nil in files from before the builder: then the fixed settings
    /// above are converted (see `specs`).
    public var indicators: [IndicatorSpec]?
    /// Trigger rules on the chart's price and indicator lines (nil in older files).
    public var triggers: [TriggerRule]?
    /// Renko brick size in price; nil or 0 = the 14-bar ATR at load.
    public var renkoBox: Double?
    /// Kagi reversal in percent (default 4).
    public var kagiPercent: Double?
    public init() {}

    public var specs: [IndicatorSpec] {
        get { indicators ?? IndicatorEngine.legacy(sma: sma, ema: ema, bollinger: bollinger, vwap: vwap, rsi: rsi, macd: macd) }
        set { indicators = newValue }
    }

    public var triggerRules: [TriggerRule] {
        get { triggers ?? [] }
        set { triggers = newValue }
    }
}

/// A saved chart setup (indicators, triggers, style, interval) to apply to any symbol.
public struct NamedChartSetup: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var chart: ChartSettings
    public init(id: UUID = UUID(), name: String, chart: ChartSettings) {
        self.id = id
        self.name = name
        self.chart = chart
    }
}

public struct AppData: Codable, Sendable {
    public var providers: [ProviderConfiguration]
    public var activeProviderID: String
    public var watchlists: [Watchlist]
    public var transactions: [Trade]
    public var costMethod: CostMethod
    public var chart: ChartSettings
    public var refreshSeconds: Int
    // Added later: every field below has a default and is optional in the file (see init(from:)).
    /// The banks and brokers, with their price sheets: the one list every part of the app offers.
    public var tariffs: [BrokerTariff] = BrokerTariff.builtIns
    /// Your main bank or broker: costs are estimated with it unless something else is chosen.
    public var activeTariffID: String = BrokerTariff.rebel.id
    /// Built-in banks you removed, so a newer version doesn't add them back.
    public var removedBuiltInBrokers: [String] = []
    /// By Instrument.id.
    public var costInfo: [String: InstrumentCostInfo] = [:]
    public var taxRules = CapitalGainsRules()
    public var alerts: [AlertRule] = []
    public var alertEvents: [AlertEvent] = []
    /// Keep running in the menu bar after the window closes, so alerts keep being checked.
    public var keepRunningForAlerts = true
    /// Rebalancing targets in percent, by Instrument.id.
    public var targets: [String: Double] = [:]
    /// Skip rebalancing buys smaller than this (each order costs commission).
    public var rebalanceMinOrder: Double = 250
    /// Instrument ids last shown on the comparison chart.
    /// The symbols on the Compare page; nil = the first three (an empty list is a choice too).
    public var compareIDs: [String]?
    public var plan: InvestmentPlan?
    public var planLog: [PlanMonth] = []
    /// Month ("2026-12") whose buy-day reminder was sent.
    public var planRemindedMonth: String?
    /// Chart drawings by Instrument.id.
    public var drawings: [String: [Drawing]] = [:]
    /// Drawings layers by Instrument.id (missing = one standard layer).
    public var drawingLayers: [String: [DrawingLayer]] = [:]
    /// Symbols with a chart setup of their own, by Instrument.id (the rest use `chart`).
    public var symbolCharts: [String: ChartSettings] = [:]
    public var chartSetups: [NamedChartSetup] = []
    /// Chart windows open at the last quit (an instrument id, or "@follow"), reopened at launch.
    public var chartWindows: [String] = []
    /// Totals, rebalancing and the plan in this currency; other listings converted at ECB rates.
    public var baseCurrency = "EUR"
    public var convertCurrencies = true
    /// The investor's preferences for the advisor, and the language model it may ask.
    public var profile = InvestorProfile()
    public var llm = LLMSettings()
    /// What each EODHD key's plan allows, by provider configuration id.
    public var planFeatures: [String: PlanFeatures] = [:]
    /// Triggers that fired on a chart's newest bar, newest first (at most 500).
    public var triggerEvents: [TriggerEvent] = []
    /// Events the user removed (by TriggerEvent.key), so the same bar does not log and notify again.
    public var dismissedTriggers: [String] = []
    /// Broker connections, the one the order ticket starts with, and every order placed (newest first).
    public var brokers: [BrokerConfiguration] = []
    public var activeBrokerID: String?
    public var brokerOrders: [BrokerOrder] = []
    /// Value per unit on the day before the capital gains tax began (31 December 2025), by
    /// Instrument.id, in the listing's currency: from the data provider, or as you entered it.
    public var taxStartValues: [String: TaxStartValue] = [:]
    /// Target allocation: the parts of the portfolio and the share each should have.
    public var allocation: [AllocationGroup] = []
    /// Your own split of an instrument over shares, bonds, gold and cash, by Instrument.id
    /// (instruments without one use the split guessed from their name and type).
    public var assetMix: [String: AssetMix] = [:]
    /// What the data provider said each fund holds, by Instrument.id.
    public var fundAllocations: [String: FundAllocation] = [:]
    /// The holdings files read in for each fund (from the issuer's page), by Instrument.id.
    public var fundHoldings: [String: FundHoldings] = [:]
    /// The decision journal, newest first.
    public var journal: [JournalEntry] = []
    /// Instruments whose prices come from another source than the one they were added with
    /// (e.g. Saxo for a fund added from EODHD), by Instrument.id.
    public var priceRoutes: [String: PriceRoute] = [:]
    /// Where each fund's published NAV comes from (a data provider and its symbol there), by
    /// Instrument.id: for its premium or discount on the exchange.
    public var navSources: [String: NAVSource] = [:]
    /// Full sync: the API keys go into the encrypted data file too (a setting for every device).
    public var syncSecrets = false

    public static var initial: AppData {
        let demo = ProviderConfiguration(id: "demo", kind: ProviderRegistry.demo, name: "Demo (synthetic)")
        let items = DemoProvider.universe.prefix(4).map {
            WatchItem(instrument: Instrument(symbol: $0.0, name: $0.1, exchange: "DEMO", currency: "USD",
                                             type: "Synthetic", providerID: "demo"))
        }
        return AppData(providers: [demo] + ProviderTemplates.all.map(\.config), activeProviderID: "demo",
                       watchlists: [Watchlist(name: "Watchlist", items: Array(items))],
                       transactions: [], costMethod: .fifo, chart: ChartSettings(), refreshSeconds: 30)
    }
}

/// An instrument's value when the capital gains tax began.
public struct TaxStartValue: Codable, Hashable, Sendable {
    public var price: Double
    /// Entered by you (from the bank's statement); otherwise the data provider's close.
    public var manual: Bool
    /// The day of the close used (the last trading day of 2025).
    public var date: Date?
    public init(price: Double, manual: Bool, date: Date? = nil) {
        self.price = price
        self.manual = manual
        self.date = date
    }
}

extension AppData {
    /// Tolerant decoding: a file written by an older version (without the newer fields) still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = try c.decode([ProviderConfiguration].self, forKey: .providers)
        activeProviderID = try c.decode(String.self, forKey: .activeProviderID)
        watchlists = try c.decode([Watchlist].self, forKey: .watchlists)
        transactions = try c.decodeIfPresent([Trade].self, forKey: .transactions) ?? []
        costMethod = try c.decodeIfPresent(CostMethod.self, forKey: .costMethod) ?? .fifo
        chart = (try? c.decodeIfPresent(ChartSettings.self, forKey: .chart)) ?? ChartSettings()
        refreshSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? 30
        tariffs = (try? c.decodeIfPresent([BrokerTariff].self, forKey: .tariffs)) ?? BrokerTariff.builtIns
        let removed = try? c.decodeIfPresent([String].self, forKey: .removedBuiltInBrokers)
        if c.contains(.tariffs) && removed == nil {
            // Written before removals were remembered: a missing built-in from back then was removed
            // by you; only the ones built in since are added.
            removedBuiltInBrokers = BrokerTariff.builtIns.map(\.id).filter { id in
                !BrokerTariff.addedLater.contains(id) && !tariffs.contains { $0.id == id }
            }
        } else {
            removedBuiltInBrokers = removed ?? []
        }
        removedBuiltInBrokers.removeAll { BrokerTariff.alwaysPresent.contains($0) }
        for b in BrokerTariff.builtIns where !tariffs.contains(where: { $0.id == b.id }) && !removedBuiltInBrokers.contains(b.id) {
            tariffs.append(b)
        }
        // Built-ins saved before they had a website get it (an emptied website stays empty).
        for (i, t) in tariffs.enumerated() where t.website == nil {
            tariffs[i].website = BrokerTariff.builtIns.first { $0.id == t.id }?.website
        }
        activeTariffID = try c.decodeIfPresent(String.self, forKey: .activeTariffID) ?? BrokerTariff.rebel.id
        costInfo = (try? c.decodeIfPresent([String: InstrumentCostInfo].self, forKey: .costInfo)) ?? [:]
        taxRules = (try? c.decodeIfPresent(CapitalGainsRules.self, forKey: .taxRules)) ?? CapitalGainsRules()
        alerts = (try? c.decodeIfPresent([AlertRule].self, forKey: .alerts)) ?? []
        alertEvents = (try? c.decodeIfPresent([AlertEvent].self, forKey: .alertEvents)) ?? []
        keepRunningForAlerts = try c.decodeIfPresent(Bool.self, forKey: .keepRunningForAlerts) ?? true
        targets = (try? c.decodeIfPresent([String: Double].self, forKey: .targets)) ?? [:]
        rebalanceMinOrder = try c.decodeIfPresent(Double.self, forKey: .rebalanceMinOrder) ?? 250
        compareIDs = try? c.decodeIfPresent([String].self, forKey: .compareIDs)
        plan = try? c.decodeIfPresent(InvestmentPlan.self, forKey: .plan)
        planLog = (try? c.decodeIfPresent([PlanMonth].self, forKey: .planLog)) ?? []
        planRemindedMonth = try c.decodeIfPresent(String.self, forKey: .planRemindedMonth)
        drawings = (try? c.decodeIfPresent([String: [Drawing]].self, forKey: .drawings)) ?? [:]
        drawingLayers = (try? c.decodeIfPresent([String: [DrawingLayer]].self, forKey: .drawingLayers)) ?? [:]
        symbolCharts = (try? c.decodeIfPresent([String: ChartSettings].self, forKey: .symbolCharts)) ?? [:]
        chartSetups = (try? c.decodeIfPresent([NamedChartSetup].self, forKey: .chartSetups)) ?? []
        chartWindows = (try? c.decodeIfPresent([String].self, forKey: .chartWindows)) ?? []
        baseCurrency = try c.decodeIfPresent(String.self, forKey: .baseCurrency) ?? "EUR"
        profile = (try? c.decodeIfPresent(InvestorProfile.self, forKey: .profile)) ?? InvestorProfile()
        llm = (try? c.decodeIfPresent(LLMSettings.self, forKey: .llm)) ?? LLMSettings()
        planFeatures = (try? c.decodeIfPresent([String: PlanFeatures].self, forKey: .planFeatures)) ?? [:]
        triggerEvents = (try? c.decodeIfPresent([TriggerEvent].self, forKey: .triggerEvents)) ?? []
        dismissedTriggers = (try? c.decodeIfPresent([String].self, forKey: .dismissedTriggers)) ?? []
        convertCurrencies = try c.decodeIfPresent(Bool.self, forKey: .convertCurrencies) ?? true
        // One by one: an entry this version can't read is skipped, not the whole list.
        brokers = (try? c.decodeIfPresent([Lossy<BrokerConfiguration>].self, forKey: .brokers))?.compactMap(\.value) ?? []
        activeBrokerID = try? c.decodeIfPresent(String.self, forKey: .activeBrokerID)
        brokerOrders = (try? c.decodeIfPresent([Lossy<BrokerOrder>].self, forKey: .brokerOrders))?.compactMap(\.value) ?? []
        taxStartValues = (try? c.decodeIfPresent([String: Lossy<TaxStartValue>].self, forKey: .taxStartValues))?.compactMapValues(\.value) ?? [:]
        allocation = (try? c.decodeIfPresent([Lossy<AllocationGroup>].self, forKey: .allocation))?.compactMap(\.value) ?? []
        assetMix = (try? c.decodeIfPresent([String: Lossy<AssetMix>].self, forKey: .assetMix))?.compactMapValues(\.value) ?? [:]
        priceRoutes = (try? c.decodeIfPresent([String: Lossy<PriceRoute>].self, forKey: .priceRoutes))?.compactMapValues(\.value) ?? [:]
        fundAllocations = (try? c.decodeIfPresent([String: Lossy<FundAllocation>].self, forKey: .fundAllocations))?.compactMapValues(\.value) ?? [:]
        fundHoldings = (try? c.decodeIfPresent([String: Lossy<FundHoldings>].self, forKey: .fundHoldings))?.compactMapValues(\.value) ?? [:]
        journal = (try? c.decodeIfPresent([Lossy<JournalEntry>].self, forKey: .journal))?.compactMap(\.value) ?? []
        syncSecrets = (try? c.decodeIfPresent(Bool.self, forKey: .syncSecrets)) ?? false
        navSources = (try? c.decodeIfPresent([String: Lossy<NAVSource>].self, forKey: .navSources))?.compactMapValues(\.value) ?? [:]
    }

    /// The chart setup a symbol is shown with: its own, or the general one.
    public func chart(for id: String?) -> ChartSettings { id.flatMap { symbolCharts[$0] } ?? chart }

    /// Writes to the symbol's own setup when it has one, else to the general setup.
    public mutating func setChart(_ c: ChartSettings, for id: String?) {
        if let id, symbolCharts[id] != nil { symbolCharts[id] = c } else { chart = c }
    }

    /// On: the symbol keeps its own setup, starting from the general one. Off: back to the general.
    public mutating func setOwnSetup(_ on: Bool, for id: String) {
        symbolCharts[id] = on ? (symbolCharts[id] ?? chart) : nil
    }

    public func costInfo(for inst: Instrument) -> InstrumentCostInfo { costInfo[inst.id] ?? InstrumentCostInfo() }
    public var activeTariff: BrokerTariff { tariffs.first { $0.id == activeTariffID } ?? tariffs.first ?? .rebel }
    /// A bank or broker by id.
    public func bank(_ id: String?) -> BrokerTariff? { id.flatMap { id in tariffs.first { $0.id == id } } }
}

/// Decodes one element of a list, or nothing when it can't be read.
struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

public struct AppDataStore: Sendable {
    public let url: URL

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShareWatching", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("data.json")
    }

    public func load() -> AppData {
        guard let d = try? Data(contentsOf: url) else { return .initial }
        do {
            return try JSONDecoder.app.decode(AppData.self, from: d)
        } catch {
            // Never let a file we cannot read be overwritten by the defaults: keep a copy first.
            let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
            try? FileManager.default.copyItem(at: url, to: url.deletingLastPathComponent()
                .appendingPathComponent("data.unreadable-\(stamp).json"))
            return .initial
        }
    }

    /// The folder of the launch copies, next to the data file.
    public var backupFolder: URL { url.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true) }

    /// A copy of the data file as this launch found it, before anything is saved over it; the
    /// last `keep` copies are kept. A copy of the app that knows fewer settings (an older version)
    /// drops what it does not know when it saves: the copy is what brings them back.
    @discardableResult
    public func backup(now: Date = .now, keep: Int = 10) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        try? fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let copy = backupFolder.appendingPathComponent("data-\(stamp).json")
        guard (try? fm.copyItem(at: url, to: copy)) != nil else { return nil }
        let all = ((try? fm.contentsOfDirectory(atPath: backupFolder.path)) ?? [])
            .filter { $0.hasPrefix("data-") && $0.hasSuffix(".json") }.sorted()
        for old in all.dropLast(max(1, keep)) { try? fm.removeItem(at: backupFolder.appendingPathComponent(old)) }
        return copy
    }

    public func save(_ data: AppData) throws {
        try JSONEncoder.app.encode(data).write(to: url, options: .atomic)
    }
}

public extension JSONEncoder {
    static var app: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

public extension JSONDecoder {
    static var app: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
