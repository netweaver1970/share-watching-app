// SPDX-License-Identifier: Apache-2.0
import Foundation
import Observation
import ShareWatchingCore
import SwiftUI

enum SidebarItem: Hashable {
    case instrument(String)  // Instrument.id
    case portfolio
}

@MainActor @Observable
final class AppModel {
    var data: AppData { didSet { scheduleSave() } }
    var quotes: [String: Quote] = [:]          // by Instrument.id
    var quoteErrors: [String: String] = [:]    // by provider config id
    var selection: SidebarItem?
    var lastRefresh: Date?
    var showSearch = false
    /// Bumped on every secret change: Keychain reads are not observable, this makes views refresh.
    var secretsRevision = 0

    let secrets: any SecretStore
    let cache: BarCache
    private let store: AppDataStore
    private var providers: [String: any MarketDataProvider] = [:]
    private var refreshTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    init(store: AppDataStore = AppDataStore(), secrets: any SecretStore = CachingSecretStore(KeychainStore()), cache: BarCache = BarCache()) {
        self.store = store
        self.secrets = secrets
        self.cache = cache
        self.data = store.load()
        if let first = data.watchlists.first?.items.first { selection = .instrument(first.id) }
        startRefreshing()
    }

    // MARK: persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            try? self.store.save(self.data)
        }
    }

    // MARK: providers

    var activeProvider: ProviderConfiguration? { config(data.activeProviderID) }

    func config(_ id: String) -> ProviderConfiguration? { data.providers.first { $0.id == id } }

    func provider(_ configID: String) throws -> any MarketDataProvider {
        if let p = providers[configID] { return p }
        guard let c = config(configID) else { throw ProviderError.notConfigured("provider \(configID) was removed") }
        let p = try ProviderRegistry.shared.make(c, secrets: secrets)
        providers[configID] = p
        return p
    }

    func updateProvider(_ c: ProviderConfiguration) {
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
    }

    func setSecret(_ value: String, field: String, provider id: String) {
        let ok = secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: id + "." + field)
        if !ok { quoteErrors[id] = "Could not write the key to the Keychain" }
        providers[id] = nil
        secretsRevision += 1
        Task { await refreshQuotes() }
    }

    func hasSecret(field: String, provider id: String) -> Bool {
        _ = secretsRevision
        return secrets.exists(account: id + "." + field)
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
        Task { await refreshQuotes() }
    }

    func remove(_ itemID: String, from listID: UUID) {
        guard let li = data.watchlists.firstIndex(where: { $0.id == listID }) else { return }
        data.watchlists[li].items.removeAll { $0.id == itemID }
    }

    // MARK: data

    func bars(for inst: Instrument, interval: BarInterval) async throws -> [Bar] {
        let p = try provider(inst.providerID)
        let range = DateInterval(start: .now.addingTimeInterval(-interval.defaultLookback), end: .now)
        return try await cache.bars(provider: p, symbol: inst.symbol, interval: interval, range: range)
    }

    func supportedIntervals(for inst: Instrument) -> [BarInterval] {
        guard let p = try? provider(inst.providerID) else { return [] }
        let native = p.capabilities.intervals
        return BarInterval.allCases.filter { native.contains($0) || BarAggregator.bestSource(for: $0, available: native) != nil }
    }

    func startRefreshing() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshQuotes()
                let secs = self?.data.refreshSeconds ?? 30
                try? await Task.sleep(for: .seconds(max(2, secs)))
            }
        }
    }

    func refreshQuotes() async {
        var symbols = Set(allItems.map(\.instrument))
        for t in data.transactions { symbols.insert(t.instrument) }
        let byProvider = Dictionary(grouping: symbols, by: \.providerID)
        await withTaskGroup(of: (String, [Instrument], Result<[Quote], Error>).self) { group in
            for (pid, insts) in byProvider {
                guard let p = try? provider(pid) else {
                    quoteErrors[pid] = "Provider not configured"
                    continue
                }
                group.addTask { (pid, insts, await Result(asyncCatching: { try await p.quotes(for: insts.map(\.symbol)) })) }
            }
            for await (pid, insts, result) in group {
                switch result {
                case .success(let qs):
                    quoteErrors[pid] = nil
                    for q in qs {
                        // Providers may echo the symbol differently (e.g. EODHD drops nothing, others upper-case).
                        if let inst = insts.first(where: { $0.symbol.caseInsensitiveCompare(q.symbol) == .orderedSame })
                            ?? (insts.count == 1 ? insts.first : nil) {
                            quotes[inst.id] = q
                        }
                    }
                case .failure(let e):
                    quoteErrors[pid] = e.localizedDescription
                }
            }
        }
        lastRefresh = .now
    }

    // MARK: portfolio

    var positions: Result<[Position], Error> {
        Result { try PortfolioMath.positions(data.transactions, method: data.costMethod) }
    }
}

extension Result where Failure == Error {
    init(asyncCatching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
