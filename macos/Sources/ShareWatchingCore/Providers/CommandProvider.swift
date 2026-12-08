// SPDX-License-Identifier: Apache-2.0
// Runs your own program (Python, Node, a shell script, a binary) as the data provider.
//
// The program is called as:
//   <executable> [fixed args...] search  <query>
//   <executable> [fixed args...] bars    <symbol> <interval> <fromUnixSeconds> <toUnixSeconds>
//   <executable> [fixed args...] quotes  <symbol> [<symbol>...]
// and must print JSON on stdout (non-zero exit = error, stderr is shown):
//   search: [{"symbol": "AAPL", "name": "Apple", "exchange": "NASDAQ", "currency": "USD", "type": "Stock"}]
//   bars:   [{"t": 1700000000, "o": 1.0, "h": 1.0, "l": 1.0, "c": 1.0, "v": 100}]   (t in Unix seconds)
//   quotes: [{"symbol": "AAPL", "price": 190.1, "previousClose": 188.0, "time": 1700000000}]
// Settings are passed as environment variables SWA_<FIELD> (e.g. SWA_APIKEY); secrets never go on
// the command line. See Examples/command-provider.py.
import Foundation

public struct CommandProfile: Codable, Hashable, Sendable {
    public var executable = "/usr/bin/python3"
    public var arguments: [String] = []
    public var intervals: Set<BarInterval> = [.d1]
    public var supportsSearch = true
    public var minPollSeconds = 30
    public var timeoutSeconds = 30.0
    public init() {}
}

public struct CommandProvider: MarketDataProvider {
    public let id: String
    public let displayName: String
    let profile: CommandProfile
    let settings: ProviderSettings

    public init(id: String, name: String, profile: CommandProfile, settings: ProviderSettings) {
        self.id = id
        self.displayName = name
        self.profile = profile
        self.settings = settings
    }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(intervals: profile.intervals, search: profile.supportsSearch, minPollSeconds: profile.minPollSeconds)
    }

    func run(_ args: [String]) async throws -> Any {
        #if os(macOS)
        let profile = self.profile
        var env = ProcessInfo.processInfo.environment
        for (k, v) in settings.values { env["SWA_" + k.uppercased()] = v }
        return try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: (profile.executable as NSString).expandingTildeInPath)
            p.arguments = profile.arguments.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { ($0 as NSString).expandingTildeInPath } + args
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            // Read concurrently so a large answer cannot fill the pipe and stall the program.
            let outBox = DataBox(), errBox = DataBox()
            out.fileHandleForReading.readabilityHandler = { outBox.append($0.availableData) }
            err.fileHandleForReading.readabilityHandler = { errBox.append($0.availableData) }
            nonisolated(unsafe) let proc = p
            nonisolated(unsafe) let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            p.terminationHandler = { proc in
                timer.cancel()
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                outBox.append(out.fileHandleForReading.readDataToEndOfFile())
                errBox.append(err.fileHandleForReading.readDataToEndOfFile())
                if proc.terminationStatus != 0 {
                    let msg = String(decoding: errBox.data.prefix(500), as: UTF8.self)
                    cont.resume(throwing: ProviderError.badResponse("exit \(proc.terminationStatus): \(msg)"))
                    return
                }
                do { cont.resume(returning: try JSONSerialization.jsonObject(with: outBox.data, options: [.fragmentsAllowed])) }
                catch { cont.resume(throwing: ProviderError.badResponse(String(decoding: outBox.data.prefix(200), as: UTF8.self))) }
            }
            do {
                try p.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + profile.timeoutSeconds, execute: timer)
            } catch {
                cont.resume(throwing: ProviderError.notConfigured("cannot run \(profile.executable): \(error.localizedDescription)"))
            }
        }
        #else
        // iOS can't run other programs: the profile still syncs, it only works on the Mac.
        throw ProviderError.unsupported("running a program (this provider works on the Mac only)")
        #endif
    }

    public func search(_ query: String) async throws -> [Instrument] {
        guard profile.supportsSearch else { throw ProviderError.unsupported("search") }
        let rows = try await run(["search", query]) as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let s = JSONPath.string(r["symbol"]) else { return nil }
            return Instrument(symbol: s, name: JSONPath.string(r["name"]) ?? "", exchange: JSONPath.string(r["exchange"]) ?? "",
                              currency: JSONPath.string(r["currency"]) ?? "", type: JSONPath.string(r["type"]) ?? "", providerID: id)
        }
    }

    public func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
        let json = try await run(["bars", symbol, interval.rawValue,
                                  TimeFormat.unixSeconds.format(range.start), TimeFormat.unixSeconds.format(range.end)])
        var m = CustomHTTPProfile.BarMapping()
        m.timeFormat = .auto
        return CustomHTTPProvider.parseBars(json, m)
    }

    public func quotes(for symbols: [String]) async throws -> [Quote] {
        let rows = try await run(["quotes"] + symbols) as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let s = JSONPath.string(r["symbol"]), let p = JSONPath.double(r["price"]) else { return nil }
            return Quote(symbol: s, price: p, previousClose: JSONPath.double(r["previousClose"]),
                         time: TimeFormat.auto.parse(r["time"]) ?? .now)
        }
    }

    public func testConnection() async throws -> String {
        let q = try await quotes(for: ["AAPL"])
        return "Program answered: \(q.count) quote(s)" + (q.first.map { ", \($0.symbol) \($0.price)" } ?? "")
    }
}

final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _data = Data()
    func append(_ d: Data) { lock.lock(); _data.append(d); lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return _data }
}
