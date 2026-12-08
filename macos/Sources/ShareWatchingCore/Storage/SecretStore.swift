// SPDX-License-Identifier: Apache-2.0
// API keys live in the macOS Keychain, never in the JSON settings or logs.
import Foundation
import Security

public protocol SecretStore: Sendable {
    func get(account: String) -> String?
    /// Whether a secret is stored, without reading it (reading may make macOS ask for access).
    func exists(account: String) -> Bool
    /// Empty or nil removes the secret.
    @discardableResult func set(_ value: String?, account: String) -> Bool
}

public extension SecretStore {
    func exists(account: String) -> Bool { get(account: account) != nil }
}

public struct KeychainStore: SecretStore {
    public let service: String
    public init(service: String = "com.sharewatching.mac") { self.service = service }

    func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func get(account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, !d.isEmpty else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Marks an item emptied because macOS would not delete it (see `set`).
    static let removedMark = Data("removed".utf8)

    /// Asks for attributes only: macOS does not prompt for that.
    public func exists(account: String) -> Bool {
        var q = base(account)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return false }
        return (out as? [String: Any])?[kSecAttrGeneric as String] as? Data != Self.removedMark
    }

    @discardableResult public func set(_ value: String?, account: String) -> Bool {
        guard let value, !value.isEmpty else {
            let s = SecItemDelete(base(account) as CFDictionary)
            if s == errSecSuccess || s == errSecItemNotFound { return true }
            // macOS may refuse to delete an item an earlier build of the app made, while still
            // letting this one change it: empty it and mark it removed instead.
            return SecItemUpdate(base(account) as CFDictionary,
                                 [kSecValueData as String: Data(), kSecAttrGeneric as String: Self.removedMark] as CFDictionary) == errSecSuccess
        }
        // Update in place, so the item keeps the access the user already granted.
        let data = Data(value.utf8)
        let s = SecItemUpdate(base(account) as CFDictionary,
                              [kSecValueData as String: data, kSecAttrGeneric as String: Data()] as CFDictionary)
        if s == errSecSuccess { return true }
        guard s == errSecItemNotFound else { return false }
        var q = base(account)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        q[kSecAttrLabel as String] = "SharesWatch API key"
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// Reads each secret from the underlying store at most once per run, so macOS asks at most once.
public final class CachingSecretStore: SecretStore, @unchecked Sendable {
    private let inner: any SecretStore
    private let lock = NSLock()
    private var values: [String: String?] = [:]

    public init(_ inner: any SecretStore) { self.inner = inner }

    public func get(account: String) -> String? {
        lock.lock()
        if let v = values[account] { lock.unlock(); return v }
        lock.unlock()
        let v = inner.get(account: account)
        lock.lock(); values[account] = v; lock.unlock()
        return v
    }

    public func exists(account: String) -> Bool {
        lock.lock()
        if let v = values[account] { lock.unlock(); return v != nil }
        lock.unlock()
        return inner.exists(account: account)
    }

    @discardableResult public func set(_ value: String?, account: String) -> Bool {
        let ok = inner.set(value, account: account)
        lock.lock()
        // On failure forget what we knew, so the next read asks the Keychain again.
        if ok { values[account] = .some((value?.isEmpty ?? true) ? nil : value) } else { values.removeValue(forKey: account) }
        lock.unlock()
        return ok
    }
}

/// In-memory store for tests and previews.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    public private(set) var reads = 0
    public init() {}
    public func get(account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        reads += 1
        return items[account]
    }
    public func exists(account: String) -> Bool { lock.lock(); defer { lock.unlock() }; return items[account] != nil }
    @discardableResult public func set(_ value: String?, account: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        items[account] = (value?.isEmpty ?? true) ? nil : value
        return true
    }
}
