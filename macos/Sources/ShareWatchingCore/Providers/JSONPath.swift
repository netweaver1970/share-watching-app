// SPDX-License-Identifier: Apache-2.0
// A tiny JSON path used by the no-code providers: "data.items", "chart.result[0].indicators.quote[0]",
// "$" for the root. Also parses the many time formats APIs use.
import Foundation

public enum JSONPath {
    public static func value(_ root: Any, _ path: String) -> Any? {
        let p = path.trimmingCharacters(in: .whitespaces)
        if p.isEmpty || p == "$" { return root }
        // A key that itself contains dots (e.g. Alpha Vantage's "1. open") wins over path splitting.
        if let d = root as? [String: Any], let v = d[p] { return v }
        var current: Any? = root
        for raw in p.split(separator: ".") {
            var part = Substring(raw)
            if part == "$" { continue }
            // name[0][1]
            let name = part.prefix { $0 != "[" }
            if !name.isEmpty { current = (current as? [String: Any])?[String(name)] }
            part = part.dropFirst(name.count)
            while part.hasPrefix("[") {
                guard let close = part.firstIndex(of: "]"),
                      let idx = Int(part[part.index(after: part.startIndex)..<close]) else { return nil }
                guard let arr = current as? [Any] else { return nil }
                let i = idx < 0 ? arr.count + idx : idx
                current = arr.indices.contains(i) ? arr[i] : nil
                part = part[part.index(after: close)...]
            }
            if current == nil { return nil }
        }
        return current
    }

    public static func double(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: d
        case let i as Int: Double(i)
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    public static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: s
        case let n as NSNumber: n.stringValue
        default: nil
        }
    }
}

/// How a provider writes times.
public enum TimeFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case unixSeconds = "Unix seconds"
    case unixMillis = "Unix milliseconds"
    case iso8601 = "ISO 8601"
    case date = "yyyy-MM-dd"
    case dateTime = "yyyy-MM-dd HH:mm:ss"
    /// Picks one of the above from the value itself.
    case auto = "Automatic"
    public var id: String { rawValue }

    public func parse(_ v: Any?) -> Date? {
        switch self {
        case .unixSeconds: return JSONPath.double(v).map { Date(timeIntervalSince1970: $0) }
        case .unixMillis: return JSONPath.double(v).map { Date(timeIntervalSince1970: $0 / 1000) }
        case .iso8601:
            guard let s = JSONPath.string(v) else { return nil }
            return Self.isoFrac.date(from: s) ?? Self.iso.date(from: s)
        case .date: return JSONPath.string(v).flatMap { Self.fixed("yyyy-MM-dd").date(from: $0) }
        case .dateTime: return JSONPath.string(v).flatMap { Self.fixed("yyyy-MM-dd HH:mm:ss").date(from: $0) }
        case .auto:
            if let d = JSONPath.double(v), !(v is String && (v as! String).contains("-")) {
                return d > 1e11 ? TimeFormat.unixMillis.parse(v) : TimeFormat.unixSeconds.parse(v)
            }
            for f in [TimeFormat.iso8601, .dateTime, .date] { if let d = f.parse(v) { return d } }
            return nil
        }
    }

    public func format(_ d: Date) -> String {
        switch self {
        case .unixSeconds, .auto: String(Int(d.timeIntervalSince1970))
        case .unixMillis: String(Int(d.timeIntervalSince1970 * 1000))
        case .iso8601: Self.iso.string(from: d)
        case .date: Self.fixed("yyyy-MM-dd").string(from: d)
        case .dateTime: Self.fixed("yyyy-MM-dd HH:mm:ss").string(from: d)
        }
    }

    nonisolated(unsafe) static let iso = ISO8601DateFormatter()
    nonisolated(unsafe) static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func fixed(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = pattern
        return f
    }
}
