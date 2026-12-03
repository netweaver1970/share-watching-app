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
    public init() {}
}

public struct AppData: Codable, Sendable {
    public var providers: [ProviderConfiguration]
    public var activeProviderID: String
    public var watchlists: [Watchlist]
    public var transactions: [Trade]
    public var costMethod: CostMethod
    public var chart: ChartSettings
    public var refreshSeconds: Int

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

public struct AppDataStore: Sendable {
    public let url: URL

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShareWatching", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("data.json")
    }

    public func load() -> AppData {
        guard let d = try? Data(contentsOf: url), let v = try? JSONDecoder.app.decode(AppData.self, from: d) else { return .initial }
        return v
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
