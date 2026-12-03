// SPDX-License-Identifier: Apache-2.0
// Offline synthetic data: deterministic per symbol, no key. Labelled synthetic everywhere.
import Foundation

public struct DemoProvider: MarketDataProvider {
    public let id: String
    public var displayName: String { "Demo (synthetic)" }
    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(intervals: [.m1, .m5, .m15, .m30, .h1, .h4, .d1], minPollSeconds: 2)
    }

    public init(id: String = "demo") { self.id = id }

    static let universe: [(String, String, Double)] = [
        ("DEMO-TECH", "Synthetic Technology Co", 180), ("DEMO-BANK", "Synthetic Bank plc", 42),
        ("DEMO-ENERGY", "Synthetic Energy Inc", 95), ("DEMO-ETF", "Synthetic World ETF", 110),
        ("DEMO-FX", "Synthetic EUR/USD", 1.08), ("DEMO-COIN", "Synthetic Coin", 64_000),
    ]

    /// Synthetic too: the demo fund is mostly shares with some cash, the rest are companies.
    public var offersFundAllocation: Bool { true }
    public func fundAllocation(for instrument: Instrument) async throws -> FundAllocation? {
        guard Self.universe.contains(where: { $0.0 == instrument.symbol }) else { return nil }
        let mix = instrument.symbol == "DEMO-ETF" ? AssetMix(shares: 96, bonds: 1, cash: 3) : .only(.shares)
        return FundAllocation(mix: mix, other: 0, source: displayName, date: .now)
    }

    public func search(_ query: String) async throws -> [Instrument] {
        let q = query.lowercased()
        return Self.universe
            .filter { q.isEmpty || $0.0.lowercased().contains(q) || $0.1.lowercased().contains(q) }
            .map { Instrument(symbol: $0.0, name: $0.1, exchange: "DEMO", currency: "USD", type: "Synthetic", providerID: id) }
    }

    public func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
        let step = interval.seconds
        let start = (range.start.timeIntervalSince1970 / step).rounded(.down) * step
        let end = min(range.end, .now).timeIntervalSince1970
        var out: [Bar] = []
        var t = start
        while t <= end {
            out.append(bar(symbol, at: t, step: step))
            t += step
        }
        return out
    }

    public func quotes(for symbols: [String]) async throws -> [Quote] {
        let now = Date.now.timeIntervalSince1970
        return symbols.map { s in
            let day = 86_400.0
            let prev = price(s, at: (now / day).rounded(.down) * day - 1)
            return Quote(symbol: s, price: price(s, at: now), previousClose: prev, time: .now)
        }
    }

    public func testConnection() async throws -> String { "Demo data is always available (synthetic, offline)." }

    // Deterministic fractal value noise (Brownian-like at every scale): looks like a market, costs
    // the same at any point in time, and needs no state.
    func price(_ symbol: String, at t: TimeInterval) -> Double {
        let base = Self.universe.first { $0.0 == symbol }?.2 ?? 100
        var seed: UInt64 = 1469598103934665603
        for b in symbol.utf8 { seed = (seed ^ UInt64(b)) &* 1099511628211 }
        let days = t / 86_400
        var logReturn = 0.0
        // Octaves from ~3 years down to ~4 minutes; amplitude ~ sqrt(period) like a random walk.
        var period = 1_024.0
        var octave: UInt64 = 0
        while period > 0.003 {
            logReturn += 0.012 * period.squareRoot() * Self.noise(days / period, seed &+ octave &* 0x9E37_79B9_7F4A_7C15)
            period /= 2
            octave += 1
        }
        return base * exp(logReturn * 0.6)
    }

    /// Smoothly interpolated hash noise in [-1, 1].
    static func noise(_ x: Double, _ seed: UInt64) -> Double {
        let i = x.rounded(.down)
        let f = x - i
        let u = f * f * (3 - 2 * f)
        return hash(Int64(i), seed) * (1 - u) + hash(Int64(i) + 1, seed) * u
    }

    static func hash(_ i: Int64, _ seed: UInt64) -> Double {
        var z = UInt64(bitPattern: i) &+ seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 52) - 1
    }

    func bar(_ symbol: String, at t: TimeInterval, step: TimeInterval) -> Bar {
        let samples = 6
        let prices = (0...samples).map { price(symbol, at: t + step * Double($0) / Double(samples)) }
        let vol = 1_000 * step / 60 * (1.2 + sin(t / 3_600))
        return Bar(time: Date(timeIntervalSince1970: t), open: prices.first!, high: prices.max()!,
                   low: prices.min()!, close: prices.last!, volume: vol.rounded())
    }
}
