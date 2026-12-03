// SPDX-License-Identifier: Apache-2.0
// What an EODHD plan allows, learnt without spending API calls: real-time streaming from a test
// connection to the WebSocket at start-up, intraday prices from the account's feed list (the free
// /user read) or else from the first answer or refusal of an intraday request. Plan names are
// never hard-coded. The app locks out what the plan lacks.
import CryptoKit
import Foundation

public enum Availability: String, Codable, Sendable {
    case unknown, yes, no
}

public struct PlanFeatures: Codable, Hashable, Sendable {
    /// Which key this was learnt for (a hash, never the key).
    public var keyHash: String
    /// As /user reports it.
    public var subscription: String?
    public var realtime: Availability = .unknown
    public var intraday: Availability = .unknown
    /// Fundamentals (what a fund holds): from the plan's data feeds, or a refusal.
    public var fundamentals: Availability = .unknown
    public var realtimeNote = ""
    public var intradayNote = ""
    /// The account listed its data feeds: intraday is then taken from that list.
    public var feedsKnown = false
    /// Symbols whose intraday request was refused (HTTP 403).
    public var intradayRefused: [String] = []
    public var checked: Date?

    public init(keyHash: String) { self.keyHash = keyHash }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyHash = try c.decode(String.self, forKey: .keyHash)
        subscription = try c.decodeIfPresent(String.self, forKey: .subscription)
        realtime = (try? c.decodeIfPresent(Availability.self, forKey: .realtime)) ?? .unknown
        intraday = (try? c.decodeIfPresent(Availability.self, forKey: .intraday)) ?? .unknown
        fundamentals = (try? c.decodeIfPresent(Availability.self, forKey: .fundamentals)) ?? .unknown
        realtimeNote = try c.decodeIfPresent(String.self, forKey: .realtimeNote) ?? ""
        intradayNote = try c.decodeIfPresent(String.self, forKey: .intradayNote) ?? ""
        feedsKnown = try c.decodeIfPresent(Bool.self, forKey: .feedsKnown) ?? false
        intradayRefused = try c.decodeIfPresent([String].self, forKey: .intradayRefused) ?? []
        checked = try c.decodeIfPresent(Date.self, forKey: .checked)
    }

    /// Values handed to the provider, so its capabilities follow the plan.
    public var providerValues: [String: String] {
        ["plan.intraday": intraday.rawValue, "plan.realtime": realtime.rawValue, "plan.fundamentals": fundamentals.rawValue]
    }
}

public enum EODHDPlan {
    public static func keyHash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// From the /user answer (it costs no API call).
    public static func applyAccount(_ o: [String: Any], to f: inout PlanFeatures) {
        f.subscription = JSONPath.string(o["subscriptionType"]) ?? f.subscription
        let raw = o["availableDataFeeds"]
        let list = (raw as? [Any])?.compactMap { JSONPath.string($0) } ?? (JSONPath.string(raw).map { [$0] } ?? [])
        let feeds = list.joined(separator: " ").lowercased()
        f.feedsKnown = !feeds.isEmpty
        guard f.feedsKnown else { return }
        f.fundamentals = ["fundamental", "all-in-one", "all in one"].contains { feeds.contains($0) } ? .yes : .no
        let has = ["intraday", "all world", "all-in-one", "all in one"].contains { feeds.contains($0) }
        f.intraday = has ? .yes : .no
        f.intradayNote = has ? "Your plan (\(f.subscription ?? "?")) lists intraday data."
            : "Your plan (\(f.subscription ?? "?")) has no intraday prices: its data feeds are \(list.joined(separator: ", "))."
    }

    /// Reads one message of the stream test: nil while it isn't decisive yet.
    /// EODHD answers {"status_code":200,"message":"Authorized"} for a key that may stream and, for
    /// one that may not, e.g. {"status":403,"message":"Server error"} (another field name).
    public static func probeAnswer(_ text: String) -> (Availability, String)? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        let code = statusCode(o)
        if code == 200 || (code == nil && o["s"] != nil) { return (.yes, "The real-time stream accepted the key.") }
        if let code, code >= 400 {
            let msg = JSONPath.string(o["message"]) ?? ""
            return (.no, "The real-time stream refused the key (\(code)\(msg.isEmpty ? "" : " " + msg)): your plan has no real-time data.")
        }
        return nil
    }

    static func statusCode(_ o: [String: Any]) -> Int? {
        if let c = JSONPath.double(o["status_code"]) { return Int(c) }
        if let c = o["status"] as? NSNumber { return c.intValue }
        return nil
    }

    /// An intraday request was refused (403). A refusal can be about one market rather than the
    /// feature; US symbols are in every plan that has it, so one US refusal settles it, else two.
    public static func intradayRefused(symbol: String, to f: inout PlanFeatures) {
        guard f.intraday != .no else { return }
        if !f.intradayRefused.contains(symbol) { f.intradayRefused.append(symbol) }
        if symbol.uppercased().hasSuffix(".US") || f.intradayRefused.count >= 2 {
            f.intraday = .no
            f.intradayNote = "EODHD refused intraday requests (HTTP 403 for \(f.intradayRefused.joined(separator: ", "))): not in this plan."
        }
    }

    public static func intradayServed(to f: inout PlanFeatures) {
        guard f.intraday == .unknown else { return }
        f.intraday = .yes
        f.intradayNote = "EODHD served intraday prices."
    }

    // MARK: stream symbols

    public enum Stream: String, CaseIterable, Sendable { case us, crypto, forex }

    /// The stream and code a symbol is pushed on; nil when no stream covers it (non-US equities).
    public static func stream(for symbol: String) -> (stream: Stream, code: String)? {
        guard let dot = symbol.lastIndex(of: "."), dot > symbol.startIndex else { return nil }
        let code = String(symbol[..<dot]), ex = symbol[symbol.index(after: dot)...].uppercased()
        switch ex {
        case "US": return (.us, code)
        case "CC": return (.crypto, code)
        case "FOREX": return (.forex, code)
        default: return nil
        }
    }

    /// A price message: trades carry `p`, forex quotes `a`/`b` (mid used).
    public static func tick(_ text: String, stream: Stream) -> (code: String, price: Double, time: Date)? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              statusCode(o) == nil, let s = JSONPath.string(o["s"]) else { return nil }
        let price: Double?
        if stream == .forex {
            price = JSONPath.double(o["a"]).flatMap { a in JSONPath.double(o["b"]).map { (a + $0) / 2 } }
        } else {
            price = JSONPath.double(o["p"])
        }
        guard let price, price.isFinite, price > 0 else { return nil }
        let t = JSONPath.double(o["t"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .now
        return (s, price, t)
    }
}

/// EODHD's WebSocket streams: a test connection, and the live connections (one per stream).
public final class EODHDStream: @unchecked Sendable {
    public static let base = "wss://ws.eodhistoricaldata.com/ws/"

    /// Tests whether the key may stream, at no API cost. `.unknown` on a network fault (never
    /// locks a feature out for that).
    public static func probe(key: String, timeout: TimeInterval = 10) async -> (Availability, String) {
        guard let url = URL(string: base + "us?api_token=" + key) else { return (.unknown, "bad stream address") }
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }
        return await withTaskGroup(of: (Availability, String)?.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    do {
                        let m = try await task.receive()
                        let text: String
                        switch m {
                        case .string(let s): text = s
                        case .data(let d): text = String(decoding: d, as: UTF8.self)
                        @unknown default: continue
                        }
                        if let r = EODHDPlan.probeAnswer(text) { return r }
                    } catch {
                        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
                        if status == 401 || status == 403 {
                            return (.no, "The real-time stream refused the key (HTTP \(status)): your plan has no real-time data.")
                        }
                        if task.closeCode != .invalid {
                            return (.no, "The real-time stream closed the connection without accepting the key.")
                        }
                        return (.unknown, "The real-time stream could not be reached (\(error.localizedDescription)).")
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return (.unknown, "The real-time stream did not answer in time.")
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? (.unknown, "The real-time stream test was stopped.")
        }
    }

    public typealias TickHandler = @Sendable (EODHDPlan.Stream, String, Double, Date) -> Void
    public typealias RefusedHandler = @Sendable (String) -> Void

    private let key: String
    private let onTick: TickHandler
    private let onRefused: RefusedHandler
    private let lock = NSLock()
    private var wanted: [EODHDPlan.Stream: Set<String>] = [:]
    private var subscribed: [EODHDPlan.Stream: Set<String>] = [:]
    private var tasks: [EODHDPlan.Stream: URLSessionWebSocketTask] = [:]
    private var loops: [EODHDPlan.Stream: Task<Void, Never>] = [:]
    private var refused = false

    public init(key: String, onTick: @escaping TickHandler, onRefused: @escaping RefusedHandler) {
        self.key = key
        self.onTick = onTick
        self.onRefused = onRefused
    }

    deinit { stop() }

    /// Sets the codes to stream per stream; connects, subscribes and unsubscribes as needed.
    public func update(_ codes: [EODHDPlan.Stream: Set<String>]) {
        lock.lock()
        wanted = codes
        let isRefused = refused
        lock.unlock()
        guard !isRefused else { return }
        for s in EODHDPlan.Stream.allCases {
            let want = codes[s] ?? []
            lock.lock()
            let running = loops[s] != nil
            lock.unlock()
            if !want.isEmpty && !running { connect(s) } else if running { sync(s) }
        }
    }

    public func stop() {
        lock.lock()
        let ls = loops, ts = tasks
        loops = [:]; tasks = [:]; subscribed = [:]
        lock.unlock()
        ls.values.forEach { $0.cancel() }
        ts.values.forEach { $0.cancel(with: .goingAway, reason: nil) }
    }

    private func connect(_ s: EODHDPlan.Stream) {
        let loop = Task { [weak self] in
            var delay: Double = 5
            while !Task.isCancelled, let self {
                guard let url = URL(string: Self.base + s.rawValue + "?api_token=" + self.key) else { return }
                let task = URLSession.shared.webSocketTask(with: url)
                self.lock.withLock { self.tasks[s] = task; self.subscribed[s] = [] }
                task.resume()
                self.sync(s)
                var gotData = false
                while !Task.isCancelled {
                    guard let m = try? await task.receive() else { break }
                    guard case .string(let text) = m else { continue }
                    if let (a, why) = EODHDPlan.probeAnswer(text), a == .no {
                        // The plan (or key) has no real-time streaming: stop, never retry.
                        self.lock.withLock { self.refused = true }
                        self.onRefused(why)
                        self.stop()
                        return
                    }
                    if let t = EODHDPlan.tick(text, stream: s) {
                        gotData = true
                        self.onTick(s, t.code, t.price, t.time)
                    }
                }
                task.cancel(with: .goingAway, reason: nil)
                let stillWanted = self.lock.withLock { !(self.wanted[s] ?? []).isEmpty && !self.refused }
                guard stillWanted, !Task.isCancelled else { break }
                // Reconnect, backing off when nothing came through.
                delay = gotData ? 5 : min(delay * 2, 300)
                try? await Task.sleep(for: .seconds(delay))
            }
            self?.lock.withLock { self?.loops[s] = nil; self?.tasks[s] = nil }
        }
        lock.lock(); loops[s] = loop; lock.unlock()
    }

    private func sync(_ s: EODHDPlan.Stream) {
        lock.lock()
        guard let task = tasks[s] else { lock.unlock(); return }
        let want = wanted[s] ?? [], have = subscribed[s] ?? []
        subscribed[s] = want
        lock.unlock()
        let add = want.subtracting(have), drop = have.subtracting(want)
        if !drop.isEmpty {
            task.send(.string(#"{"action":"unsubscribe","symbols":"\#(drop.sorted().joined(separator: ","))"}"#)) { _ in }
        }
        if !add.isEmpty {
            task.send(.string(#"{"action":"subscribe","symbols":"\#(add.sorted().joined(separator: ","))"}"#)) { _ in }
        }
    }
}
