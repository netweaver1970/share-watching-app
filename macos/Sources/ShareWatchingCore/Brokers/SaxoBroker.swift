// SPDX-License-Identifier: Apache-2.0
// Saxo Bank through its OpenAPI (developer.saxo). Two environments: SIM, a copy of the live
// system with simulated money (the test mode), and LIVE. Sign-in is OAuth 2 with PKCE in your
// browser (an app registered on developer.saxo gives the app key); for SIM a 24-hour developer
// token works too. Orders are placed with POST /trade/v2/orders and followed through the order
// audit (/cs/v1/audit/orderactivities), which gives the filled amount and average price.
import CryptoKit
import Foundation

/// A broker you sign in to in the browser (OAuth): the app opens the page, catches the redirect
/// on this Mac and hands back the code.
public protocol BrowserSignIn: Broker {
    /// The redirect the broker's app registration names (the app picks the port).
    var redirectTemplate: URL { get }
    /// The page to open, and the PKCE verifier to keep until the redirect comes back.
    func signInRequest(redirect: URL, state: String) throws -> (url: URL, verifier: String)
    /// Exchanges the redirect's code for a session, keeps it in the Keychain; a short summary.
    func completeSignIn(code: String, verifier: String, redirect: URL) async throws -> String
    func signOut() async
    func isSignedIn() async -> Bool
}

public struct SaxoSession: Codable, Hashable, Sendable {
    public var accessToken: String
    public var accessExpires: Date
    public var refreshToken: String
    public var refreshExpires: Date
    public var verifier: String
}

public enum SaxoAuth {
    public static func authBase(live: Bool) -> URL { URL(string: live ? "https://live.logonvalidation.net" : "https://sim.logonvalidation.net")! }
    public static func gateway(live: Bool) -> String { live ? "https://gateway.saxobank.com/openapi" : "https://gateway.saxobank.com/sim/openapi" }

    /// 32 random octets, base64url: the PKCE code verifier.
    public static func makeVerifier() -> String {
        var g = SystemRandomNumberGenerator()
        return base64url(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) }))
    }

    public static func challenge(_ verifier: String) -> String { base64url(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func authorizeURL(live: Bool, appKey: String, redirect: URL, verifier: String, state: String) -> URL {
        var c = URLComponents(url: authBase(live: live).appendingPathComponent("authorize"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: appKey),
                        URLQueryItem(name: "state", value: state), URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
                        URLQueryItem(name: "code_challenge", value: challenge(verifier)),
                        URLQueryItem(name: "code_challenge_method", value: "S256")]
        return c.url!
    }

    public static func exchange(code: String, verifier: String, redirect: URL, appKey: String, live: Bool,
                                fetch: HTTPFetcher, now: Date) async throws -> SaxoSession {
        try await token(["grant_type": "authorization_code", "client_id": appKey, "code": code,
                         "redirect_uri": redirect.absoluteString, "code_verifier": verifier],
                        verifier: verifier, live: live, fetch: fetch, now: now)
    }

    /// A new access token; the refresh token is replaced too (the old one stops working).
    public static func refresh(_ s: SaxoSession, appKey: String, live: Bool, fetch: HTTPFetcher, now: Date) async throws -> SaxoSession {
        try await token(["grant_type": "refresh_token", "refresh_token": s.refreshToken, "code_verifier": s.verifier, "client_id": appKey],
                        verifier: s.verifier, live: live, fetch: fetch, now: now)
    }

    static func token(_ form: [String: String], verifier: String, live: Bool, fetch: HTTPFetcher, now: Date) async throws -> SaxoSession {
        var req = URLRequest(url: authBase(live: live).appendingPathComponent("token"), timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = Data(formEncode(form).utf8)
        let (data, status) = try await fetch(req)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status), let access = j["access_token"] as? String, let refresh = j["refresh_token"] as? String else {
            let why = (j["error_description"] as? String) ?? (j["error"] as? String) ?? "HTTP \(status)"
            if status == 400 || status == 401 { throw BrokerError.notSignedIn("Saxo (\(why))") }
            throw BrokerError.http(status: status, message: why)
        }
        let ex = SaxoBroker.number(j["expires_in"]) ?? 1_200, rex = SaxoBroker.number(j["refresh_token_expires_in"]) ?? 3_600
        return SaxoSession(accessToken: access, accessExpires: now.addingTimeInterval(ex), refreshToken: refresh,
                           refreshExpires: now.addingTimeInterval(rex), verifier: verifier)
    }

    static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&")
    }
}

public actor SaxoBroker: BrowserSignIn {
    public nonisolated let id: String
    public nonisolated let displayName: String
    public nonisolated let live: Bool
    nonisolated let appKey: String?
    nonisolated let developerToken: String?
    public nonisolated let redirectTemplate: URL
    nonisolated let sessionAccount: String
    let context: BrokerContext
    private var clientKey: String?
    private var defaultAccount: String?

    public nonisolated var capabilities: BrokerCapabilities {
        BrokerCapabilities(placesOrders: true, practice: !live, fractional: false)
    }

    public init(config: BrokerConfiguration, settings: ProviderSettings, context: BrokerContext) {
        id = config.id
        displayName = config.name
        live = settings["environment"] == "live"
        appKey = settings["appKey"]
        developerToken = settings["token"]
        redirectTemplate = Self.redirect(settings["redirect"])
        // SIM and LIVE sessions are kept apart: a token of one never goes to the other.
        sessionAccount = config.secretAccount(live ? "session.live" : "session")
        self.context = context
    }

    /// The redirect the sign-in uses: the typed one when it is http on localhost (the only kind the
    /// app can catch), else the standard one. Only its path counts; the app picks the port.
    static func redirect(_ typed: String?) -> URL {
        let standard = URL(string: "http://localhost/sharewatching")!
        guard let t = typed?.trimmingCharacters(in: .whitespaces), let u = URL(string: t),
              u.scheme?.lowercased() == "http", ["localhost", "127.0.0.1"].contains(u.host()?.lowercased() ?? "") else { return standard }
        return u
    }

    public static var kind: BrokerKind {
        BrokerKind(
            id: BrokerRegistry.saxo, name: "Saxo Bank (OpenAPI)",
            summary: "Orders through Saxo's OpenAPI. SIM is Saxo's test environment with simulated money; register an app on developer.saxo for the app key.",
            fields: [ProviderField(key: "appKey", label: "App key", placeholder: "from developer.saxo → Apps", optional: true),
                     ProviderField(key: "redirect", label: "Redirect URL", placeholder: "http://localhost/sharewatching", optional: true),
                     ProviderField(key: "token", label: "24-hour token (SIM)", placeholder: "developer.saxo → Get 24-hour token", secret: true, optional: true)],
            choices: ["environment": [.init("", "SIM: simulated money (test)"), .init("live", "LIVE: real money")]],
            internalSecrets: ["session", "session.live"],
            presets: [sim, live], presetsOnly: true,
            choiceLabels: ["environment": "Environment"],
            signInRequires: ["appKey"],
            help: BrokerHelp(
                title: "Setting up Saxo",
                steps: ["1. Sign in on developer.saxo with your Saxo login and create an application (Apps → Add app).",
                        "2. Grant type: PKCE. Redirect URL: http://localhost/sharewatching, with http and not https (the app catches the sign-in on this Mac; any port is accepted).",
                        "3. Copy its App Key into App key above, keep the environment on SIM, and sign in.",
                        "4. Try orders on SIM (simulated money). For LIVE, Saxo asks you to create a live app once your account is funded; then switch the environment and sign in again.",
                        "For a quick test on SIM, a 24-hour token from developer.saxo works without an app."],
                link: URL(string: "https://www.developer.saxo/openapi/appmanagement"), linkLabel: "developer.saxo")
        ) { c, s, ctx in SaxoBroker(config: c, settings: s, context: ctx) }
    }

    /// Saxo's test environment: simulated money, so a practice broker.
    public static let sim = BrokerConfiguration(id: "saxo-sim", kind: BrokerRegistry.saxo, name: "Saxo Bank SIM", values: ["tariffID": BrokerTariff.saxo.id])
    public static let live = BrokerConfiguration(id: "saxo", kind: BrokerRegistry.saxo, name: "Saxo Bank", values: ["environment": "live", "tariffID": BrokerTariff.saxo.id])

    // MARK: sign-in

    public nonisolated func signInRequest(redirect: URL, state: String) throws -> (url: URL, verifier: String) {
        guard let appKey else { throw BrokerError.notSignedIn("Saxo: enter the app key of your developer.saxo app first") }
        let v = SaxoAuth.makeVerifier()
        return (SaxoAuth.authorizeURL(live: live, appKey: appKey, redirect: redirect, verifier: v, state: state), v)
    }

    public func completeSignIn(code: String, verifier: String, redirect: URL) async throws -> String {
        guard let appKey else { throw BrokerError.notSignedIn("Saxo: no app key") }
        let s = try await SaxoAuth.exchange(code: code, verifier: verifier, redirect: redirect, appKey: appKey, live: live,
                                            fetch: context.fetch, now: context.now())
        store(s)
        return try await testConnection()
    }

    public func signOut() async {
        Self.write(nil, context.secrets, sessionAccount)
    }

    public func isSignedIn() async -> Bool {
        if let s = Self.read(context.secrets, sessionAccount), s.refreshExpires > context.now() { return true }
        return !live && developerToken != nil
    }

    // The session is read from the Keychain each time (the app's store caches it), so every broker
    // instance sees the latest refresh token.
    static func read(_ secrets: any SecretStore, _ account: String) -> SaxoSession? {
        secrets.get(account: account).flatMap { try? JSONDecoder.app.decode(SaxoSession.self, from: Data($0.utf8)) }
    }

    static func write(_ s: SaxoSession?, _ secrets: any SecretStore, _ account: String) {
        let text = s.flatMap { try? JSONEncoder.app.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        secrets.set(text, account: account)
    }

    private func store(_ s: SaxoSession?) { Self.write(s, context.secrets, sessionAccount) }

    /// A valid access token: the session's (refreshed when about to expire) or the SIM developer token.
    func accessToken() async throws -> String {
        let now = context.now()
        if let s = Self.read(context.secrets, sessionAccount) {
            if s.accessExpires > now.addingTimeInterval(60) { return s.accessToken }
            if s.refreshExpires > now.addingTimeInterval(5), let appKey {
                let (ctx, account, live, name) = (context, sessionAccount, live, displayName)
                let r = try await SaxoRefreshes.shared.run(account) {
                    // Another caller may have refreshed it meanwhile: use theirs.
                    guard let cur = Self.read(ctx.secrets, account) else { throw BrokerError.notSignedIn(name) }
                    if cur.accessExpires > ctx.now().addingTimeInterval(60) { return cur }
                    let r = try await SaxoAuth.refresh(cur, appKey: appKey, live: live, fetch: ctx.fetch, now: ctx.now())
                    Self.write(r, ctx.secrets, account)
                    return r
                }
                return r.accessToken
            }
            store(nil)
        }
        if !live, let t = developerToken { return t }
        throw BrokerError.notSignedIn(displayName)
    }

    // MARK: requests

    func call(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil,
              requestID: String? = nil) async throws -> [String: Any] {
        var c = URLComponents(string: SaxoAuth.gateway(live: live) + path)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var req = URLRequest(url: c.url!, timeoutInterval: 30)
        req.httpMethod = method
        req.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        if method != "GET" { req.setValue(requestID ?? UUID().uuidString, forHTTPHeaderField: "x-request-id") }
        let (data, status) = try await context.fetch(req)
        let json = data.isEmpty ? [:] : ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        switch status {
        case 200..<300:
            if let e = Self.errorMessage(json) { throw BrokerError.rejected(e) }
            return json
        case 401:
            throw BrokerError.notSignedIn(displayName + (live ? "" : " SIM"))
        case 409:
            throw BrokerError.rejected("Saxo refuses an identical order within 15 seconds of the last one")
        case 429:
            throw BrokerError.http(status: 429, message: "Too many requests to Saxo: wait a minute")
        case 400..<500:
            throw BrokerError.rejected(Self.errorMessage(json) ?? String(decoding: data.prefix(300), as: UTF8.self))
        default:
            throw BrokerError.http(status: status, message: Self.errorMessage(json) ?? String(decoding: data.prefix(200), as: UTF8.self))
        }
    }

    /// A read-only request for the price source, as JSON bytes (they cross from this actor).
    func readJSON(_ path: String, query: [String: String]) async throws -> Data {
        try JSONSerialization.data(withJSONObject: try await call("GET", path, query: query))
    }

    static func errorMessage(_ j: [String: Any]) -> String? {
        if let e = j["ErrorInfo"] as? [String: Any] {
            return (e["Message"] as? String) ?? (e["ErrorCode"] as? String) ?? "error"
        }
        if j["OrderId"] == nil, let m = j["Message"] as? String, let code = j["ErrorCode"] as? String { return "\(m) (\(code))" }
        return nil
    }

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: d
        case let i as Int: Double(i)
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s)
        default: nil
        }
    }

    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: s
        case let n as NSNumber: n.stringValue
        default: nil
        }
    }

    func myClientKey() async throws -> String {
        if let clientKey { return clientKey }
        let me = try await call("GET", "/port/v1/users/me")
        guard let k = me["ClientKey"] as? String else { throw BrokerError.badResponse("no ClientKey in users/me") }
        clientKey = k
        return k
    }

    func accountKey(_ requested: String?) async throws -> String {
        if let requested, !requested.isEmpty { return requested }
        if let defaultAccount { return defaultAccount }
        guard let a = try await accounts().first else { throw BrokerError.notFound("an account") }
        defaultAccount = a.id
        return a.id
    }

    // MARK: Broker

    public func testConnection() async throws -> String {
        let me = try await call("GET", "/port/v1/users/me")
        clientKey = me["ClientKey"] as? String
        let n = (try? await accounts().count) ?? 0
        return "Signed in to Saxo \(live ? "LIVE" : "SIM")" + ((me["Name"] as? String).map { " as \($0)" } ?? "") + ": \(n) account\(n == 1 ? "" : "s")."
    }

    public func accounts() async throws -> [BrokerAccount] {
        let j = try await call("GET", "/port/v1/accounts/me")
        let rows = j["Data"] as? [[String: Any]] ?? []
        let ck = try? await myClientKey()
        var out: [BrokerAccount] = []
        for r in rows where (r["Active"] as? Bool) ?? true {
            guard let key = r["AccountKey"] as? String else { continue }
            var cash: Double?
            if let ck, let b = try? await call("GET", "/port/v1/balances", query: ["ClientKey": ck, "AccountKey": key]) {
                cash = Self.number(b["CashAvailableForTrading"]) ?? Self.number(b["CashBalance"])
            }
            out.append(BrokerAccount(id: key, name: (r["DisplayName"] as? String) ?? (r["AccountId"] as? String) ?? key,
                                     currency: (r["Currency"] as? String) ?? "", cash: cash))
        }
        if defaultAccount == nil { defaultAccount = out.first?.id }
        return out
    }

    public func find(_ instrument: Instrument, isin: String?) async throws -> [BrokerInstrument] {
        let base = instrument.symbol.split(separator: ".").first.map(String.init) ?? instrument.symbol
        let key = (isin?.isEmpty == false) ? isin! : base
        let j = try await call("GET", "/ref/v1/instruments", query: ["Keywords": key, "AssetTypes": "Stock,Etf,Etc,Etn,Fund", "IncludeNonTradable": "false"])
        let rows = j["Data"] as? [[String: Any]] ?? []
        let found = rows.compactMap { r -> BrokerInstrument? in
            guard let uic = Self.string(r["Identifier"]), let type = r["AssetType"] as? String else { return nil }
            return BrokerInstrument(ref: "\(uic):\(type)", symbol: (r["Symbol"] as? String) ?? "", name: (r["Description"] as? String) ?? "",
                                    exchange: (r["ExchangeId"] as? String) ?? "", currency: (r["CurrencyCode"] as? String) ?? "")
        }
        // Listings in the instrument's own currency first.
        let ccy = instrument.currency.uppercased()
        return found.filter { $0.currency.uppercased() == ccy } + found.filter { $0.currency.uppercased() != ccy }
    }

    func orderBody(_ r: OrderRequest, account: String) throws -> [String: Any] {
        let parts = r.brokerInstrument.ref.split(separator: ":")
        guard parts.count == 2, let uic = Int(parts[0]) else { throw BrokerError.notFound("Saxo instrument for \(r.instrument.symbol)") }
        var b: [String: Any] = ["AccountKey": account, "Uic": uic, "AssetType": String(parts[1]),
                                "BuySell": r.side == .buy ? "Buy" : "Sell", "Amount": r.quantity,
                                "OrderType": r.type == .limit ? "Limit" : "Market", "ManualOrder": true,
                                "OrderDuration": ["DurationType": r.duration == .day || r.type == .market ? "DayOrder" : "GoodTillCancel"]]
        if r.type == .limit {
            guard let l = r.limitPrice, l > 0 else { throw BrokerError.rejected("a limit order needs a limit price") }
            b["OrderPrice"] = l
        }
        return b
    }

    public func check(_ r: OrderRequest) async throws -> OrderCheck {
        var body = try orderBody(r, account: try await accountKey(r.accountID))
        body["FieldGroups"] = ["Costs"]
        let j: [String: Any]
        do { j = try await call("POST", "/trade/v2/orders/precheck", body: body) } catch BrokerError.rejected(let m) {
            return OrderCheck(ok: false, messages: [m])
        }
        let result = j["PreCheckResult"] as? String
        var messages: [String] = []
        if let result, result != "Ok" { messages.append("Saxo's check: \(result)") }
        let fees = Self.find("TotalCost", in: j["Cost"] ?? j["Costs"] ?? [:])
        return OrderCheck(ok: result == nil || result == "Ok", estimatedCash: Self.number(j["EstimatedCashRequired"]),
                          fees: fees, messages: messages)
    }

    /// The first number under `key` anywhere in a JSON value.
    static func find(_ key: String, in v: Any) -> Double? {
        if let d = v as? [String: Any] {
            if let n = number(d[key]) { return n }
            for x in d.values { if let n = find(key, in: x) { return n } }
        } else if let a = v as? [Any] {
            for x in a { if let n = find(key, in: x) { return n } }
        }
        return nil
    }

    public func place(_ r: OrderRequest, reference: String) async throws -> OrderUpdate {
        let account = try await accountKey(r.accountID)
        var body = try orderBody(r, account: account)
        // The app's id goes along: to find the order if the answer is lost, and as the request id,
        // so Saxo refuses the same order sent twice.
        body["ExternalReference"] = reference
        let j = try await call("POST", "/trade/v2/orders", body: body, requestID: reference)
        guard let id = Self.string(j["OrderId"]) else { throw BrokerError.badResponse("no OrderId in Saxo's answer") }
        return OrderUpdate(status: .working, brokerOrderID: id, message: "Placed at Saxo \(live ? "LIVE" : "SIM").")
    }

    public func update(_ o: BrokerOrder) async throws -> OrderUpdate {
        var same = OrderUpdate(status: o.status, brokerOrderID: o.brokerOrderID, filledQuantity: o.filledQuantity,
                               averagePrice: o.averagePrice, fees: o.fees)
        guard let id = o.brokerOrderID else {
            // The answer to the order was lost: is it among the open orders, by its reference?
            let open = try await call("GET", "/port/v1/orders/me")
            if let row = (open["Data"] as? [[String: Any]] ?? []).first(where: { ($0["ExternalReference"] as? String) == o.id.uuidString }),
               let found = Self.string(row["OrderId"]) {
                return OrderUpdate(status: .working, brokerOrderID: found, message: "Found at Saxo after its answer was lost.")
            }
            same.status = .unknown
            same.message = "The answer to the order was lost and Saxo doesn't list it as open: check at Saxo whether it was placed or executed, and record the execution here if it was."
            return same
        }
        var q = ["OrderId": id, "EntryType": "All"]
        if let ck = try? await myClientKey() { q["ClientKey"] = ck }
        var auditError: Error?
        do {
            let j = try await call("GET", "/cs/v1/audit/orderactivities", query: q)
            let rows = (j["Data"] as? [[String: Any]] ?? []).sorted { (Self.number($0["LogId"]) ?? 0) < (Self.number($1["LogId"]) ?? 0) }
            if let last = rows.last {
                // The whole history, so a fill followed by a cancel before the next look still counts.
                var u = Self.fromAudit(last, id: id)
                if let most = rows.max(by: { (Self.number($0["FilledAmount"]) ?? 0) < (Self.number($1["FilledAmount"]) ?? 0) }),
                   let amount = Self.number(most["FilledAmount"]), amount > u.filledQuantity {
                    u.filledQuantity = amount
                    u.averagePrice = Self.number(most["AveragePrice"])
                }
                return u
            }
        } catch {
            if case BrokerError.notSignedIn = error { throw error }
            auditError = error
        }
        // Not in the order history (yet), or no history (Saxo leaves some reporting out of SIM):
        // still among the open orders, or a position it opened?
        let open = try await call("GET", "/port/v1/orders/me")
        if (open["Data"] as? [[String: Any]] ?? []).contains(where: { Self.string($0["OrderId"]) == id }) {
            same.status = o.filledQuantity > 0 ? .partiallyFilled : .working
            return same
        }
        if let pos = try? await call("GET", "/port/v1/positions/me", query: ["FieldGroups": "PositionBase"]) {
            for p in pos["Data"] as? [[String: Any]] ?? [] {
                guard let base = p["PositionBase"] as? [String: Any], Self.string(base["SourceOrderId"]) == id,
                      let amount = Self.number(base["Amount"]), let price = Self.number(base["OpenPrice"]) else { continue }
                // A position may hold more than this order (netting, later buys): at most the order's quantity.
                return OrderUpdate(status: .filled, brokerOrderID: id, filledQuantity: min(abs(amount), o.request.quantity), averagePrice: price)
            }
        }
        same.status = .unknown
        same.message = "Saxo no longer lists the order as open" + (auditError.map { " and its order history could not be read (\($0.localizedDescription))" } ?? "")
            + ". Check it at Saxo and, if it executed, record the execution here."
        return same
    }

    static func fromAudit(_ last: [String: Any], id: String) -> OrderUpdate {
        let status: OrderStatus = switch last["Status"] as? String ?? "" {
        case "Placed", "Changed", "Working": .working
        case "Fill": .partiallyFilled
        case "FinalFill": .filled
        case "Cancelled": .cancelled
        case "Expired", "DoneForDay": .expired
        case "Rejected", "Error": .rejected
        default: .unknown
        }
        let filled = number(last["FilledAmount"]) ?? (status == .filled ? number(last["Amount"]) : nil) ?? 0
        return OrderUpdate(status: status, brokerOrderID: id, filledQuantity: filled, averagePrice: number(last["AveragePrice"]),
                           message: status == .unknown ? "Saxo says \(last["Status"] as? String ?? "?")" : nil)
    }

    /// Saxo cancels asynchronously (a fill may still come first): the order is followed until it says.
    public func cancel(_ o: BrokerOrder) async throws -> OrderUpdate? {
        guard let id = o.brokerOrderID else { throw BrokerError.notFound("the Saxo order id: cancel it at Saxo") }
        let account = try await accountKey(o.request.accountID)
        _ = try await call("DELETE", "/trade/v2/orders/\(id)", query: ["AccountKey": account])
        return nil
    }
}

/// One token refresh at a time per session, across broker instances: Saxo replaces the refresh
/// token each time it is used, so a second refresh with the same one would fail.
actor SaxoRefreshes {
    static let shared = SaxoRefreshes()
    private var running: [String: Task<SaxoSession, Error>] = [:]

    func run(_ account: String, _ work: @escaping @Sendable () async throws -> SaxoSession) async throws -> SaxoSession {
        if let t = running[account] { return try await t.value }
        let t = Task { try await work() }
        running[account] = t
        defer { running[account] = nil }
        return try await t.value
    }
}
