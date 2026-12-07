// SPDX-License-Identifier: Apache-2.0
// Provider kinds, saved provider configurations and the factory that turns one into a provider.
//
// To add a provider in Swift: implement `MarketDataProvider`, then register a kind once at start-up:
//
//   ProviderRegistry.shared.register(ProviderKind(
//       id: "mycorp", name: "MyCorp feed",
//       fields: [ProviderField(key: "apiKey", label: "API key", secret: true)],
//       make: { config, settings in try MyCorpProvider(id: config.id, settings: settings) }))
//
// Without writing Swift, use the "Custom HTTP / JSON" kind or the "Your own program" kind.
import Foundation

public struct ProviderKind: Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var fields: [ProviderField]
    public var make: @Sendable (ProviderConfiguration, ProviderSettings) throws -> any MarketDataProvider

    public init(id: String, name: String, summary: String = "", fields: [ProviderField],
                make: @escaping @Sendable (ProviderConfiguration, ProviderSettings) throws -> any MarketDataProvider) {
        self.id = id
        self.name = name
        self.summary = summary
        self.fields = fields
        self.make = make
    }
}

/// A saved provider: its kind, non-secret values and (for the no-code kinds) its profile.
public struct ProviderConfiguration: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: String
    public var name: String
    public var values: [String: String]
    public var http: CustomHTTPProfile?
    public var command: CommandProfile?
    /// Extra user-defined fields (custom kinds): referenced as {key} in templates or SWA_KEY env vars.
    public var extraFields: [ProviderField]

    public init(id: String = UUID().uuidString, kind: String, name: String, values: [String: String] = [:],
                http: CustomHTTPProfile? = nil, command: CommandProfile? = nil, extraFields: [ProviderField] = []) {
        self.id = id
        self.kind = kind
        self.name = name
        self.values = values
        self.http = http
        self.command = command
        self.extraFields = extraFields
    }
}

public final class ProviderRegistry: @unchecked Sendable {
    public static let shared = ProviderRegistry()
    private let lock = NSLock()
    private var kinds: [String: ProviderKind] = [:]
    private var order: [String] = []

    public static let demo = "demo", eodhd = "eodhd", customHTTP = "custom-http", command = "command", saxoPrices = "saxo-prices"

    init() {
        register(ProviderKind(id: Self.demo, name: "Demo (synthetic)", summary: "Offline synthetic prices, no key.",
                              fields: []) { c, _ in DemoProvider(id: c.id) })
        register(ProviderKind(
            id: Self.eodhd, name: "EODHD", summary: "eodhd.com end-of-day, intraday and delayed quotes.",
            fields: [ProviderField(key: "apiKey", label: "API key", placeholder: "from eodhd.com/cp/settings", secret: true),
                     ProviderField(key: "baseURL", label: "Base URL", placeholder: "https://eodhd.com/api/", optional: true)]
        ) { c, s in try EODHDProvider(id: c.id, settings: s) })
        register(SaxoPriceProvider.kind)
        register(ProviderKind(
            id: Self.customHTTP, name: "Custom HTTP / JSON",
            summary: "Any REST API that returns JSON: describe its URLs and fields.",
            fields: [ProviderField(key: "apiKey", label: "API key", placeholder: "used as {apiKey}", secret: true, optional: true)]
        ) { c, s in CustomHTTPProvider(id: c.id, name: c.name, profile: c.http ?? CustomHTTPProfile(), settings: s) })
        register(ProviderKind(
            id: Self.command, name: "Your own program",
            summary: "Runs a local script or program that prints JSON.",
            fields: [ProviderField(key: "apiKey", label: "API key", placeholder: "passed as SWA_APIKEY", secret: true, optional: true)]
        ) { c, s in CommandProvider(id: c.id, name: c.name, profile: c.command ?? CommandProfile(), settings: s) })
    }

    public func register(_ kind: ProviderKind) {
        lock.lock(); defer { lock.unlock() }
        if kinds[kind.id] == nil { order.append(kind.id) }
        kinds[kind.id] = kind
    }

    public var allKinds: [ProviderKind] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { kinds[$0] }
    }

    public func kind(_ id: String) -> ProviderKind? {
        lock.lock(); defer { lock.unlock() }
        return kinds[id]
    }

    public func fields(for config: ProviderConfiguration) -> [ProviderField] {
        (kind(config.kind)?.fields ?? []) + config.extraFields
    }

    /// Builds the provider, reading secret fields from the secret store.
    public func make(_ config: ProviderConfiguration, secrets: SecretStore) throws -> any MarketDataProvider {
        guard let kind = kind(config.kind) else { throw ProviderError.notConfigured("unknown provider kind \(config.kind)") }
        var values = config.values
        for f in fields(for: config) where f.secret {
            values[f.key] = secrets.get(account: config.id + "." + f.key)
        }
        return try kind.make(config, ProviderSettings(values: values))
    }
}
