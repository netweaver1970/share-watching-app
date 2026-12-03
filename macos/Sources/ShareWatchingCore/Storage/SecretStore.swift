// SPDX-License-Identifier: Apache-2.0
// API keys live in the macOS Keychain, never in the JSON settings or logs.
import Foundation
import Security

public protocol SecretStore: Sendable {
    func get(account: String) -> String?
    /// Empty or nil removes the secret.
    @discardableResult func set(_ value: String?, account: String) -> Bool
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
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult public func set(_ value: String?, account: String) -> Bool {
        SecItemDelete(base(account) as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// In-memory store for tests and previews.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    public init() {}
    public func get(account: String) -> String? { lock.lock(); defer { lock.unlock() }; return items[account] }
    @discardableResult public func set(_ value: String?, account: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        items[account] = (value?.isEmpty ?? true) ? nil : value
        return true
    }
}
