// SPDX-License-Identifier: Apache-2.0
// Signing in to Google Drive or OneDrive from the app itself, without their apps or the Files app:
// OAuth 2.0 for native apps (RFC 8252) with PKCE (RFC 7636). The browser sheet
// (ASWebAuthenticationSession, driven by the app) shows the provider's own sign-in page; the app
// never sees the password, only a code it trades for tokens. No client secret: the app is a public
// client, PKCE proves the code came back to the app that asked for it.
//
// The refresh token is kept in this device's Keychain (service com.sharewatching.cloud), never in
// the data file or on disk; the access token only in memory. The data file itself stays encrypted
// with the passphrase before it travels, so the cloud only ever stores something it can't read.
import CryptoKit
import Foundation

public enum CloudProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case google, microsoft
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .google: "Google Drive"
        case .microsoft: "OneDrive"
        }
    }

    public var company: String {
        switch self {
        case .google: "Google"
        case .microsoft: "Microsoft"
        }
    }
}

/// The app's registration with a provider (its client ID). Read from the app's Info.plist
/// (`SWGoogleClientID`, `SWMicrosoftClientID`, optional `SWMicrosoftTenant`), so a build with its
/// own registration needs no code change. Client IDs of public clients are not secrets.
public struct CloudClient: Sendable, Equatable {
    public var provider: CloudProvider
    public var clientID: String
    public var redirectURI: String
    /// "consumers" (personal accounts only), "common" (personal and work or school).
    public var tenant = "common"

    public init(provider: CloudProvider, clientID: String, redirectURI: String, tenant: String = "common") {
        self.provider = provider
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.tenant = tenant
    }

    /// The registration in `bundle`'s Info.plist, nil when the app has none for `provider`.
    public static func configured(_ provider: CloudProvider, bundle: Bundle = .main) -> CloudClient? {
        func value(_ key: String) -> String? {
            (bundle.object(forInfoDictionaryKey: key) as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch provider {
        case .google:
            return value("SWGoogleClientID").map { google(clientID: $0) }
        case .microsoft:
            guard let id = value("SWMicrosoftClientID") else { return nil }
            // A custom address under "Mobile and desktop applications" in the app registration (the
            // msauth one under "iOS / macOS" is for Microsoft's own library).
            let redirect = value("SWMicrosoftRedirectURI") ?? "sharewatching-auth://microsoft"
            return CloudClient(provider: .microsoft, clientID: id, redirectURI: redirect, tenant: value("SWMicrosoftTenant") ?? "common")
        }
    }

    /// Google's native-app clients answer at the client ID reversed:
    /// 123-abc.apps.googleusercontent.com → com.googleusercontent.apps.123-abc:/oauth2redirect
    public static func google(clientID: String) -> CloudClient {
        let reversed = clientID.split(separator: ".").reversed().joined(separator: ".")
        return CloudClient(provider: .google, clientID: clientID, redirectURI: reversed + ":/oauth2redirect")
    }

    /// The URL scheme the browser sheet waits for.
    public var callbackScheme: String { String(redirectURI.prefix { $0 != ":" }) }

    public var authorizeURL: URL {
        switch provider {
        case .google: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        case .microsoft: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize")!
        }
    }

    public var tokenURL: URL {
        switch provider {
        case .google: URL(string: "https://oauth2.googleapis.com/token")!
        case .microsoft: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token")!
        }
    }

    /// Google: all of Drive, so the file the Mac keeps through Google Drive for desktop can be
    /// found (the narrower drive.file only sees files this app made itself).
    /// Microsoft: the user's files; offline_access for a refresh token.
    public var scopes: [String] {
        switch provider {
        case .google: ["https://www.googleapis.com/auth/drive"]
        case .microsoft: ["Files.ReadWrite", "offline_access"]
        }
    }
}

public enum CloudError: Error, Equatable, LocalizedError {
    case notConfigured(CloudProvider)
    case cancelled
    case signInFailed(String)
    case signedOut
    case notFound(String)
    case server(Int, String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let p): "This build has no \(p.company) sign-in set up (no client ID in its Info.plist)."
        case .cancelled: "Sign-in was cancelled."
        case .signInFailed(let why): "Sign-in didn't work: \(why)"
        case .signedOut: "This device is no longer signed in. Sign in again under Sync."
        case .notFound(let what): "There's no \(what)."
        case .server(let status, let why): "The cloud service answered with an error (HTTP \(status))\(why.isEmpty ? "" : ": " + why)."
        case .network(let why): "Can't reach the cloud service: \(why)"
        }
    }
}

/// What the token endpoint answers.
public struct OAuthTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expires: Date

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in"
    }

    public init(accessToken: String, refreshToken: String?, expires: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expires = expires
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try c.decode(String.self, forKey: .accessToken)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
        expires = Date().addingTimeInterval(TimeInterval(try c.decodeIfPresent(Int.self, forKey: .expiresIn) ?? 3600))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accessToken, forKey: .accessToken)
        try c.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try c.encode(Int(expires.timeIntervalSinceNow), forKey: .expiresIn)
    }
}

/// One sign-in in progress: the page to show, and what the answer must match.
public struct CloudSignIn: Sendable {
    public let client: CloudClient
    let verifier: String
    let state: String
    public let url: URL

    public init(client: CloudClient) {
        self.client = client
        verifier = Self.random(32)
        state = Self.random(16)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(url: client.authorizeURL, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: client.clientID),
            URLQueryItem(name: "redirect_uri", value: client.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: client.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        switch client.provider {
        // The account chooser (more than one Google account). Installed apps always get a refresh token.
        case .google: items += [URLQueryItem(name: "access_type", value: "offline"), URLQueryItem(name: "prompt", value: "select_account")]
        case .microsoft: items += [URLQueryItem(name: "prompt", value: "select_account")]
        }
        c.queryItems = items
        url = c.url!
    }

    static func random(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URL
    }

    /// The code in the page's answer (the redirect back to the app), checked against `state`.
    public func code(from callback: URL) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let e = item("error") {
            throw e == "access_denied" ? CloudError.cancelled : CloudError.signInFailed(item("error_description") ?? e)
        }
        guard item("state") == state else { throw CloudError.signInFailed("the answer doesn't belong to this sign-in") }
        guard let code = item("code"), !code.isEmpty else { throw CloudError.signInFailed("no code in the answer") }
        return code
    }

    /// Trades the answer for tokens.
    public func finish(callback: URL, session: URLSession = .shared) async throws -> OAuthTokens {
        let code = try code(from: callback)
        let t = try await OAuth.token(client, session: session, form: [
            "grant_type": "authorization_code", "code": code, "redirect_uri": client.redirectURI,
            "client_id": client.clientID, "code_verifier": verifier,
        ])
        guard t.refreshToken != nil else { throw CloudError.signInFailed("no refresh token was given") }
        return t
    }
}

enum OAuth {
    static func token(_ client: CloudClient, session: URLSession, form: [String: String]) async throws -> OAuthTokens {
        var q = URLRequest(url: client.tokenURL)
        q.httpMethod = "POST"
        q.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        q.httpBody = Data(form.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").utf8)
        let (data, r): (Data, URLResponse)
        do { (data, r) = try await session.data(for: q) } catch { throw CloudError.network(error.localizedDescription) }
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if body?["error"] as? String == "invalid_grant" { throw CloudError.signedOut }
            throw CloudError.signInFailed((body?["error_description"] ?? body?["error"]) as? String ?? "HTTP \(status)")
        }
        do { return try JSONDecoder().decode(OAuthTokens.self, from: data) } catch { throw CloudError.signInFailed("an answer the app can't read") }
    }

    static func refresh(_ client: CloudClient, refreshToken: String, session: URLSession) async throws -> OAuthTokens {
        var form = ["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": client.clientID]
        if client.provider == .microsoft { form["scope"] = client.scopes.joined(separator: " ") }
        var t = try await token(client, session: session, form: form)
        // Google keeps the refresh token; Microsoft sends a new one each time.
        if t.refreshToken == nil { t.refreshToken = refreshToken }
        return t
    }
}

/// Hands out a valid access token for one account, refreshing it (and keeping a new refresh token)
/// when needed. One per account, shared by every request to it.
public actor CloudTokens {
    public let client: CloudClient
    let secrets: any SecretStore
    let account: String
    let session: URLSession
    var current: OAuthTokens?

    public static let keychainService = "com.sharewatching.cloud"

    public init(client: CloudClient, account: String, secrets: any SecretStore, session: URLSession = .shared) {
        self.client = client
        self.account = account
        self.secrets = secrets
        self.session = session
    }

    /// Right after sign-in: keep the refresh token (the access token stays in memory).
    public func store(_ t: OAuthTokens) {
        current = t
        if let r = t.refreshToken { secrets.set(r, account: account) }
    }

    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let c = current, c.expires.timeIntervalSinceNow > 60 { return c.accessToken }
        guard let refresh = current?.refreshToken ?? secrets.get(account: account) else { throw CloudError.signedOut }
        let t: OAuthTokens
        do { t = try await OAuth.refresh(client, refreshToken: refresh, session: session) } catch CloudError.signedOut {
            secrets.set(nil, account: account)
            current = nil
            throw CloudError.signedOut
        }
        store(t)
        return t.accessToken
    }

    /// Signs out on this device: forgets the refresh token.
    public func forget() {
        current = nil
        secrets.set(nil, account: account)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
