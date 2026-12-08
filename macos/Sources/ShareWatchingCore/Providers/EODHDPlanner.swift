// SPDX-License-Identifier: Apache-2.0
// The EODHD request planner: every call to EODHD goes through it. It spends the plan's daily
// allowance by priority (what you are looking at first, background checks last), shares one
// answer between identical requests in flight, paces the calls under the per-minute limit, backs
// off when told to, and keeps a reserve of calls for what you open yourself. The allowance comes
// from the free /user endpoint and the calls counted since.
import Foundation

/// How urgent a request is; lower comes first. Set it around a piece of work with
/// `RequestPriority.$current.withValue(.background) { … }`.
public enum RequestPriority: Int, Comparable, CaseIterable, Sendable {
    case interactive = 1, backfill, fx, refresh, background
    @TaskLocal public static var current: RequestPriority = .interactive
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .interactive: "what you open"
        case .backfill: "pages you are on"
        case .fx: "exchange rates"
        case .refresh: "price refreshes"
        case .background: "background checks"
        }
    }
}

public struct APIBudget: Equatable, Sendable {
    /// From /user: the plan's daily calls, extra calls bought, calls used when it was read.
    public var dailyLimit = 0
    public var extra = 0
    public var usedAtSync = 0
    /// Calls counted by the app since that read.
    public var usedSince = 0
    public var reservePercent = 10.0
    public var queued = 0
    public var heldBack = 0
    public var exhausted = false
    public var synced: Date?
    public var subscription = ""
    /// What this app spent its calls on today, by kind (calls made elsewhere with the same key,
    /// or before the app started, are only in the total).
    public var spent: [String: Int] = [:]

    public init() {}
    public var known: Bool { dailyLimit > 0 }
    public var used: Int { usedAtSync + usedSince }
    public var limit: Int { dailyLimit + extra }
    public var remaining: Int { max(0, limit - used) }

    /// How many symbols a quote refresh may ask for (one call each): all that is left for what
    /// you ask (⌘R), what is above the reserve for the timed refreshes. Unlimited when not known.
    public func symbolsAllowed(asked: Bool) -> Int {
        guard known else { return .max }
        return max(0, asked ? remaining : remaining - reserve)
    }
    public var reserve: Int { Int((Double(dailyLimit) * reservePercent / 100).rounded()) }
}

public actor EODHDPlanner {
    // MARK: shared planners, one per API key

    nonisolated(unsafe) private static var planners: [String: EODHDPlanner] = [:]
    private static let lock = NSLock()

    public static func shared(key: String) -> EODHDPlanner {
        let h = EODHDPlan.keyHash(key)
        return lock.withLock {
            if let p = planners[h] { return p }
            let p = EODHDPlanner(keyHash: h)
            planners[h] = p
            return p
        }
    }

    /// Every planner's budget, by key hash (for the status bar).
    public static func existing(key: String) -> EODHDPlanner? {
        lock.withLock { planners[EODHDPlan.keyHash(key)] }
    }

    // MARK: what the calls were spent on, kept over restarts

    /// The file that keeps each key's "spent on" list for the day (next to the app's data), so the
    /// breakdown survives a restart. Nil: kept in memory only.
    nonisolated(unsafe) public static var spentFile: URL?
    private static let fileLock = NSLock()

    /// Day and list for one key hash: {"<hash>": {"day": "2026-12-08", "spent": {...}}}.
    static func loadSpent(_ hash: String, day: String) -> [String: Int] {
        guard let f = spentFile else { return [:] }
        return fileLock.withLock {
            guard let d = try? Data(contentsOf: f),
                  let all = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]],
                  let e = all[hash], e["day"] as? String == day else { return [:] }
            return e["spent"] as? [String: Int] ?? [:]
        }
    }

    static func saveSpent(_ hash: String, day: String, _ spent: [String: Int]) {
        guard let f = spentFile else { return }
        fileLock.withLock {
            var all = ((try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            all[hash] = ["day": day, "spent": spent]
            if let d = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) { try? d.write(to: f, options: .atomic) }
        }
    }

    private func spend(_ what: String, _ cost: Int) {
        budget.spent[what, default: 0] += cost
        if let keyHash { Self.saveSpent(keyHash, day: day, budget.spent) }
    }

    // MARK: state

    let keyHash: String?

    let transport: HTTPFetcher
    let maxActive: Int
    /// Seconds between calls (EODHD allows 1000 a minute; keep under it).
    let spacing: TimeInterval
    let now: @Sendable () -> Date
    let sleep: @Sendable (TimeInterval) async -> Void

    private var budget = APIBudget()
    private var day: String
    private var active = 0
    private var seq = 0
    private var waiters: [(priority: Int, seq: Int, go: CheckedContinuation<Void, Never>)] = []
    private var inflight: [String: Task<(Data, Int), Error>] = [:]
    private var nextSend = Date.distantPast
    private var pausedUntil = Date.distantPast

    public init(keyHash: String? = nil, transport: @escaping HTTPFetcher = HTTP.live, maxActive: Int = 6, perMinute: Int = 900,
                reservePercent: Double = 10,
                now: @escaping @Sendable () -> Date = { .now },
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.transport = transport
        self.maxActive = maxActive
        self.spacing = 60 / Double(max(1, perMinute))
        self.now = now
        self.sleep = sleep
        self.day = Self.dayKey(now())
        self.keyHash = keyHash
        budget.reservePercent = reservePercent
        if let keyHash { budget.spent = Self.loadSpent(keyHash, day: day) }
    }

    /// The fetcher to hand to the provider.
    public nonisolated var fetcher: HTTPFetcher { { [self] req in try await self.fetch(req) } }

    public func currentBudget() -> APIBudget {
        rollDay()
        var b = budget
        b.queued = waiters.count
        return b
    }

    public func setReserve(percent: Double) { budget.reservePercent = min(50, max(0, percent)) }

    // MARK: costs

    /// What a request costs in API calls (EODHD's published weights).
    public static func cost(_ url: URL) -> Int {
        var parts = url.path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "api") { parts.removeFirst(i + 1) }
        let endpoint = parts.first ?? ""
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch endpoint {
        case "user": return 0
        case "intraday": return 5
        case "fundamentals": return 10
        case "eod-bulk-last-day": return 100
        case "real-time":
            // One per symbol: the one in the path plus the list in s=.
            let extra = query.first { $0.name == "s" }?.value?.split(separator: ",").count ?? 0
            return 1 + extra
        default: return 1
        }
    }

    /// What a request was for, in words, for the "spent on" list.
    public static func purpose(_ url: URL, _ priority: RequestPriority) -> String {
        var parts = url.path.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "api") { parts.removeFirst(i + 1) }
        switch parts.first ?? "" {
        case "real-time":
            switch priority {
            case .interactive, .backfill: return "latest prices for what you opened (1 per symbol)"
            case .background: return "alert and trigger checks (1 per symbol)"
            default: return "price refreshes every few minutes (1 per symbol each time)"
            }
        case "eod": return "daily prices for charts and values"
        case "intraday": return "intraday prices for charts (5 each)"
        case "search": return "searches and ISIN lookups"
        case "fundamentals": return "fund data (10 each)"
        case "splits", "div": return "split checks"
        case "exchange-rates", "eod-bulk-last-day": return "exchange rates and bulk prices"
        default: return parts.first ?? "other"
        }
    }

    static func dayKey(_ d: Date) -> String {
        // EODHD resets the count at midnight GMT.
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "GMT")!
        let x = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", x.year!, x.month!, x.day!)
    }

    private func rollDay() {
        let d = Self.dayKey(now())
        guard d != day else { return }
        day = d
        budget.usedAtSync = 0
        budget.usedSince = 0
        budget.exhausted = false
        budget.heldBack = 0
        budget.spent = [:]
    }

    // MARK: fetching

    public func fetch(_ req: URLRequest) async throws -> (Data, Int) {
        rollDay()
        let priority = RequestPriority.current
        guard let url = req.url else { return try await transport(req) }
        let key = url.absoluteString
        if let t = inflight[key] { return try await t.value }       // the same request is on its way
        let cost = Self.cost(url)
        if cost > 0 {
            if budget.exhausted && priority > .interactive {
                return (Data("Daily API limit reached; the app tries again tomorrow.".utf8), 402)
            }
            if budget.known && priority >= .refresh && budget.remaining - cost < budget.reserve {
                budget.heldBack += 1
                throw ProviderError.heldBack("\(budget.remaining) calls left today, \(budget.reserve) kept for what you open")
            }
        }
        let t = Task { try await self.send(req, priority: priority, cost: cost) }
        inflight[key] = t
        defer { inflight[key] = nil }
        return try await t.value
    }

    private func send(_ req: URLRequest, priority: RequestPriority, cost: Int) async throws -> (Data, Int) {
        await acquire(priority)
        defer { release() }
        // Pace the calls, and wait out a back-off.
        let at = max(now(), nextSend, pausedUntil)
        nextSend = at.addingTimeInterval(spacing)
        let wait = at.timeIntervalSince(now())
        if wait > 0 { await sleep(wait) }
        try Task.checkCancellation()
        let (data, status) = try await transport(req)
        switch status {
        case 200..<300:
            budget.usedSince += cost
            if cost > 0, let u = req.url { spend(Self.purpose(u, priority), cost) }
            if cost == 0, req.url?.path.hasSuffix("/user") == true { applyUser(data) }
        case 402:
            budget.exhausted = true
        case 429:
            budget.usedSince += cost
            if cost > 0, let u = req.url { spend(Self.purpose(u, priority), cost) }
            pausedUntil = now().addingTimeInterval(60)
        default:
            if status >= 400 {
                budget.usedSince += cost
                if cost > 0, req.url != nil { spend("refused requests", cost) }
            }
        }
        return (data, status)
    }

    /// Reads /user: {"subscriptionType", "apiRequests", "dailyRateLimit", "extraLimit", "apiRequestsDate"}.
    func applyUser(_ data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        func int(_ k: String) -> Int? { JSONPath.double(o[k]).map { Int($0) } }
        if let l = int("dailyRateLimit") { budget.dailyLimit = l }
        budget.extra = int("extraLimit") ?? 0
        let sameDay = (JSONPath.string(o["apiRequestsDate"]) ?? day) == day
        budget.usedAtSync = sameDay ? (int("apiRequests") ?? 0) : 0
        budget.usedSince = 0
        budget.subscription = JSONPath.string(o["subscriptionType"]) ?? ""
        budget.synced = now()
        budget.exhausted = budget.known && budget.remaining <= 0
    }

    // MARK: slots, by priority

    private func acquire(_ p: RequestPriority) async {
        if active < maxActive && waiters.isEmpty {
            active += 1
            return
        }
        seq += 1
        let s = seq
        // release() hands its slot over (active stays the same).
        await withCheckedContinuation { c in waiters.append((p.rawValue, s, c)) }
    }

    private func release() {
        guard let i = waiters.indices.min(by: { (waiters[$0].priority, waiters[$0].seq) < (waiters[$1].priority, waiters[$1].seq) }) else {
            active -= 1
            return
        }
        waiters.remove(at: i).go.resume()
    }
}
