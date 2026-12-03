// SPDX-License-Identifier: Apache-2.0
// Read-through bar cache: re-opening a chart only asks the provider for bars newer than the
// last cached one (the last cached bar is always refetched, as it may still have been forming).
import Foundation

public actor BarCache {
    let directory: URL
    var memory: [String: [Bar]] = [:]

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShareWatching/bars", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.directory = base
    }

    func key(_ provider: String, _ symbol: String, _ interval: BarInterval) -> String {
        "\(provider)_\(symbol)_\(interval.rawValue)".replacingOccurrences(of: "/", with: "-")
    }

    func cached(_ k: String) -> [Bar] {
        if let m = memory[k] { return m }
        let url = directory.appendingPathComponent(k + ".json")
        let bars = (try? JSONDecoder.app.decode([Bar].self, from: Data(contentsOf: url))) ?? []
        memory[k] = bars
        return bars
    }

    func store(_ k: String, _ bars: [Bar]) {
        memory[k] = bars
        let url = directory.appendingPathComponent(k + ".json")
        try? JSONEncoder.app.encode(bars).write(to: url, options: .atomic)
    }

    /// Bars for the range, fetching only what the cache lacks.
    public func bars(provider: any MarketDataProvider, symbol: String, interval: BarInterval,
                     range: DateInterval) async throws -> [Bar] {
        let k = key(provider.id, symbol, interval)
        var have = cached(k)
        let needFrom: Date
        if let first = have.first, first.time <= range.start.addingTimeInterval(interval.seconds * 3), let last = have.last {
            needFrom = last.time
        } else {
            needFrom = range.start
            have = have.filter { $0.time < range.start }  // a gap before the cache: refetch the span
        }
        if needFrom < range.end {
            let fresh = try await provider.resolvedBars(for: symbol, interval: interval,
                                                        range: DateInterval(start: needFrom, end: range.end))
            have = Self.merge(have, fresh)
            store(k, have)
        }
        return have.filter { $0.time >= range.start && $0.time <= range.end }
    }

    /// Later bars replace earlier ones with the same time.
    static func merge(_ a: [Bar], _ b: [Bar]) -> [Bar] {
        var byTime: [Date: Bar] = [:]
        for x in a { byTime[x.time] = x }
        for x in b { byTime[x.time] = x }
        return byTime.values.sorted { $0.time < $1.time }
    }

    public func clear() {
        memory.removeAll()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
