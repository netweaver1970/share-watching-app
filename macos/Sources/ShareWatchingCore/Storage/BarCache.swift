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

    /// Earliest start already asked for per key, and when: a provider that has no older history
    /// (or whose plan stops at a year) is not asked again for the same span within a day.
    var backfills: [String: Backfill]?
    struct Backfill: Codable { var from: Date; var at: Date }

    func backfill(_ k: String) -> Backfill? {
        if backfills == nil {
            backfills = (try? JSONDecoder.app.decode([String: Backfill].self,
                from: Data(contentsOf: directory.appendingPathComponent("backfills.json")))) ?? [:]
        }
        return backfills?[k]
    }

    func noteBackfill(_ k: String, from: Date, now: Date) {
        _ = backfill(k)
        backfills?[k] = Backfill(from: from, at: now)
        try? JSONEncoder.app.encode(backfills).write(to: directory.appendingPathComponent("backfills.json"), options: .atomic)
    }

    /// Bars for the range, fetching only what the cache lacks. Cached bars are never dropped:
    /// when older history can't be fetched the chart still shows what is there.
    public func bars(provider: any MarketDataProvider, symbol: String, interval: BarInterval,
                     range: DateInterval, now: Date = .now) async throws -> [Bar] {
        let k = key(provider.id, symbol, interval)
        var have = cached(k)
        let slack = interval.seconds * 3
        let covered = have.first.map { $0.time <= range.start.addingTimeInterval(slack) } ?? false
        let asked = backfill(k).map { $0.from <= range.start.addingTimeInterval(slack) && now.timeIntervalSince($0.at) < 86_400 } ?? false

        if let first = have.first, !covered, !asked {
            // Older history: just the span before the cache.
            do {
                let older = try await provider.resolvedBars(for: symbol, interval: interval,
                                                            range: DateInterval(start: range.start, end: first.time))
                have = Self.merge(have, older)
                store(k, have)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep what we have; try again tomorrow.
            }
            noteBackfill(k, from: range.start, now: now)
        }

        if have.isEmpty {
            // First load. Some plans refuse long histories (EODHD free: one year), so fall back to a year.
            let fresh: [Bar]
            do {
                fresh = try await provider.resolvedBars(for: symbol, interval: interval, range: range)
            } catch let first where !(first is CancellationError) {
                let year = range.end.addingTimeInterval(-366 * 86_400)
                guard year > range.start,
                      let short = try? await provider.resolvedBars(for: symbol, interval: interval,
                                                                   range: DateInterval(start: year, end: range.end)),
                      !short.isEmpty else { throw first }
                fresh = short
            }
            have = Self.merge(have, fresh)
            store(k, have)
            noteBackfill(k, from: range.start, now: now)  // the provider gave what it has
        } else if let last = have.last, last.time < range.end {
            do {
                let fresh = try await provider.resolvedBars(for: symbol, interval: interval,
                                                            range: DateInterval(start: last.time, end: range.end))
                have = Self.merge(have, fresh)
                store(k, have)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Offline or out of requests: the cached bars are still worth showing.
            }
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
        backfills = nil  // its file goes with the folder; nil reads it again (empty) when needed
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: the local store, for the Data Browser

    public struct Entry: Sendable, Identifiable, Hashable {
        public var provider: String
        public var symbol: String
        public var interval: BarInterval
        public var bars: Int
        public var first: Date?
        public var last: Date?
        public var bytes: Int
        public var id: String { "\(provider)_\(symbol)_\(interval.rawValue)" }
    }

    /// Everything stored for one provider (when it is removed): bars, splits and backfill marks.
    public func removeAll(provider: String) {
        let prefix = provider + "_"
        memory = memory.filter { !$0.key.hasPrefix(prefix) }
        let fm = FileManager.default
        for dir in [directory, directory.appendingPathComponent("splits", isDirectory: true)] {
            for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                where url.lastPathComponent.hasPrefix(prefix) { try? fm.removeItem(at: url) }
        }
        _ = backfill(prefix)  // loads them
        if let b = backfills?.filter({ !$0.key.hasPrefix(prefix) }) {
            backfills = b
            try? JSONEncoder.app.encode(b).write(to: directory.appendingPathComponent("backfills.json"), options: .atomic)
        }
    }

    /// What is stored: one entry per provider, symbol and interval. `providers` are the known
    /// provider ids, to split the file names (ids contain no "_", symbols may). Files of a
    /// provider that is no longer configured are listed under the id before the first "_".
    public func inventory(providers: [String]) -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.compactMap { url -> Entry? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", name != "backfills",
                  let provider = providers.first(where: { name.hasPrefix($0 + "_") }) ?? name.split(separator: "_").first.map(String.init),
                  let u = name.lastIndex(of: "_"), let interval = BarInterval(rawValue: String(name[name.index(after: u)...])) else { return nil }
            let start = name.index(name.startIndex, offsetBy: provider.count + 1)
            guard start <= u else { return nil }
            let symbol = String(name[start..<u])
            let bars = cached(name)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Entry(provider: provider, symbol: symbol, interval: interval, bars: bars.count,
                         first: bars.first?.time, last: bars.last?.time, bytes: size)
        }
        .sorted { ($0.symbol, $0.interval.seconds) < ($1.symbol, $1.interval.seconds) }
    }

    /// Stored bars only; never asks the provider.
    public func stored(provider: String, symbol: String, interval: BarInterval) -> [Bar] {
        cached(key(provider, symbol, interval))
    }

    /// Splits as last fetched, by provider and symbol.
    public func storeSplits(_ splits: [StockSplit], provider: String, symbol: String) {
        let url = directory.appendingPathComponent("splits", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? JSONEncoder.app.encode(splits).write(to: url.appendingPathComponent(key(provider, symbol, .d1) + ".json"), options: .atomic)
    }

    public func storedSplits(provider: String, symbol: String) -> [StockSplit]? {
        let url = directory.appendingPathComponent("splits/" + key(provider, symbol, .d1) + ".json")
        return try? JSONDecoder.app.decode([StockSplit].self, from: Data(contentsOf: url))
    }

    public func totalBytes() -> Int {
        let e = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        var n = 0
        while let u = e?.nextObject() as? URL { n += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return n
    }

    /// Removes one entry's bars.
    public func remove(provider: String, symbol: String, interval: BarInterval) {
        let k = key(provider, symbol, interval)
        memory[k] = nil
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(k + ".json"))
        backfills?[k] = nil
        if let b = backfills { try? JSONEncoder.app.encode(b).write(to: directory.appendingPathComponent("backfills.json"), options: .atomic) }
    }
}
