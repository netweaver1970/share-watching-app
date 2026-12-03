// SPDX-License-Identifier: Apache-2.0
// Minimal HTTP layer shared by the network providers. `HTTPFetcher` is injectable for tests.
import Foundation

public typealias HTTPFetcher = @Sendable (URLRequest) async throws -> (Data, Int)

public enum HTTP {
    public static let live: HTTPFetcher = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// GET + JSON decode with uniform error mapping. Secrets in the URL are redacted from errors.
    public static func json(_ url: URL, headers: [String: String] = [:], fetch: HTTPFetcher,
                            redact: [String] = []) async throws -> Any {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, status) = try await fetch(req)
        switch status {
        case 200..<300: break
        case 401, 403: throw ProviderError.unauthorized
        case 404: throw ProviderError.unknownSymbol(url.lastPathComponent)
        case 429: throw ProviderError.rateLimited(retryAfter: nil)
        case 402:
            var msg = String(decoding: data.prefix(300), as: UTF8.self)
            for s in redact where !s.isEmpty { msg = msg.replacingOccurrences(of: s, with: "<redacted>") }
            throw ProviderError.quotaExceeded(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            var msg = String(decoding: data.prefix(300), as: UTF8.self)
            for s in redact where !s.isEmpty { msg = msg.replacingOccurrences(of: s, with: "<redacted>") }
            throw ProviderError.http(status: status, message: msg)
        }
        do {
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw ProviderError.badResponse(String(decoding: data.prefix(200), as: UTF8.self))
        }
    }
}
