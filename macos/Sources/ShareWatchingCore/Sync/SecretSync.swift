// SPDX-License-Identifier: Apache-2.0
// Full sync: the API keys travel in the encrypted data file, newest change winning per key.
// The Keychain has no change times, so this store keeps them beside the data (times only,
// never a value; seconds to the fraction), including when a key was removed, so a removal reaches the other devices.
import Foundation

public final class TrackingSecretStore: SecretStore, @unchecked Sendable {
    private let inner: any SecretStore
    private let timesURL: URL
    private let lock = NSLock()
    private var times: [String: Date]

    public init(_ inner: any SecretStore, timesFile: URL) {
        self.inner = inner
        timesURL = timesFile
        times = (try? Data(contentsOf: timesFile)).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
    }

    public func get(account: String) -> String? { inner.get(account: account) }
    public func exists(account: String) -> Bool { inner.exists(account: account) }

    @discardableResult public func set(_ value: String?, account: String) -> Bool {
        // A removal of something that was never there is no change.
        let was = inner.exists(account: account)
        let ok = inner.set(value, account: account)
        if ok, was || !(value ?? "").isEmpty { stamp(account, .now) }
        return ok
    }

    /// This device's keys among `accounts`, with their times (removed ones as a removal).
    public func snapshot(_ accounts: Set<String>) -> [String: SyncedSecret] {
        lock.lock(); let t = times; lock.unlock()
        var out: [String: SyncedSecret] = [:]
        for a in accounts {
            if let v = inner.get(account: a), !v.isEmpty {
                out[a] = SyncedSecret(value: v, modified: t[a] ?? .distantPast)
            } else if let when = t[a] {
                out[a] = SyncedSecret(value: nil, modified: when)
            }
        }
        return out
    }

    /// Takes over the synced keys among `accounts` that differ here; returns whether any did.
    @discardableResult public func apply(_ synced: [String: SyncedSecret], accounts: Set<String>) -> Bool {
        var changed = false
        for (a, s) in synced where accounts.contains(a) {
            let mine = inner.get(account: a)
            if (mine ?? "") == (s.value ?? "") {
                lock.lock(); let t = times[a]; lock.unlock()
                if t != s.modified, s.modified != .distantPast { stamp(a, s.modified) }
                continue
            }
            if inner.set(s.value, account: a) {
                stamp(a, s.modified)
                changed = true
            }
        }
        return changed
    }

    private func stamp(_ account: String, _ date: Date) {
        lock.lock()
        times[account] = date
        let copy = times
        lock.unlock()
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        try? e.encode(copy).write(to: timesURL, options: .atomic)
    }
}

public extension AppData {
    /// The Keychain accounts full sync carries: data provider keys, language model keys and the
    /// keys of broker connections. Not broker sign-in sessions (tokens that rotate and belong to
    /// one device), the WebDAV password or the data file's key (other Keychain services).
    var syncableSecretAccounts: Set<String> {
        var out = Set<String>()
        for c in providers {
            for f in ProviderRegistry.shared.fields(for: c) where f.secret { out.insert(c.id + "." + f.key) }
        }
        for k in LLMKind.allCases { out.insert(k.keyAccount) }
        for b in brokers {
            for f in BrokerRegistry.shared.kind(b.kind)?.fields ?? [] where f.secret { out.insert(b.secretAccount(f.key)) }
        }
        return out
    }
}
