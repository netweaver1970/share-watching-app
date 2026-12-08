// SPDX-License-Identifier: Apache-2.0
// Merging two copies of the data file that were both changed since they last agreed, the way
// KeePassXC merges a database: what changed on one side only is taken from that side; what
// changed on both is taken from the side that is saving now (and counted, so it can be said).
// Three-way: the version both started from (the last one synced) tells an addition from a
// deletion, so no change times or tombstones are needed in the data itself.
import Foundation

/// A JSON value, for merging the data file field by field.
public indirect enum JSONValue: Codable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] } else { return nil }
    }
    var string: String? { if case .string(let s) = self { return s } else { return nil } }
}

public enum SyncMerge {
    public struct Result: Sendable {
        public var merged: JSONValue
        /// Places changed on both sides differently, where this side's version was kept.
        public var conflicts: [String]
    }

    /// Fields that belong to one Mac and are not taken from the other copy.
    public static let deviceOnly: Set<String> = ["chartWindows", "keepRunningForAlerts", "refreshSeconds"]

    public static func merge(base: JSONValue?, local: JSONValue, remote: JSONValue) -> Result {
        var conflicts: [String] = []
        var merged = value(base, local, remote, path: "", conflicts: &conflicts)
        // Device-only fields: always this Mac's.
        if case .object(var o) = merged, case .object(let l) = local {
            for k in deviceOnly { o[k] = l[k] }
            merged = .object(o)
        }
        return Result(merged: merged, conflicts: conflicts)
    }

    /// Merges whole AppData values (encoded with the app's encoder).
    public static func merge(base: Data?, local: Data, remote: Data) throws -> (data: Data, conflicts: [String]) {
        let d = JSONDecoder()
        let r = merge(base: try base.map { try d.decode(JSONValue.self, from: $0) },
                      local: try d.decode(JSONValue.self, from: local), remote: try d.decode(JSONValue.self, from: remote))
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try e.encode(r.merged), r.conflicts)
    }

    static func value(_ base: JSONValue?, _ local: JSONValue, _ remote: JSONValue, path: String, conflicts: inout [String]) -> JSONValue {
        if local == remote { return local }
        if let base {
            if local == base { return remote }
            if remote == base { return local }
        }
        switch (local, remote) {
        case (.object(let l), .object(let r)):
            var b: [String: JSONValue]? = nil
            if case .object(let bo)? = base { b = bo }
            return .object(objects(b, l, r, path: path, conflicts: &conflicts))
        case (.array(let l), .array(let r)):
            var b: [JSONValue]? = nil
            if case .array(let ba)? = base { b = ba }
            if let merged = arrays(b, l, r, path: path, conflicts: &conflicts) { return .array(merged) }
        default: break
        }
        conflicts.append(path.isEmpty ? "(all)" : path)
        return local
    }

    static func objects(_ base: [String: JSONValue]?, _ l: [String: JSONValue], _ r: [String: JSONValue],
                        path: String, conflicts: inout [String]) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for k in Set(l.keys).union(r.keys) {
            let p = path.isEmpty ? k : path + "." + k
            switch (l[k], r[k]) {
            case let (lv?, rv?): out[k] = value(base?[k], lv, rv, path: p, conflicts: &conflicts)
            case let (lv?, nil):
                // Removed on the other side: gone unless changed here since.
                if let bv = base?[k], bv == lv { continue }
                if base?[k] != nil { conflicts.append(p) }
                out[k] = lv
            case let (nil, rv?):
                if let bv = base?[k], bv == rv { continue }
                if base?[k] != nil { conflicts.append(p) }
                out[k] = rv
            case (nil, nil): break
            }
        }
        return out
    }

    /// What an element of a list is known by: its id, or for plain strings the string itself.
    static func identity(_ v: JSONValue) -> String? {
        switch v {
        case .string(let s): return "s:" + s
        case .number(let n): return "n:\(n)"
        case .object(let o):
            if let id = o["id"] {
                if let s = id.string { return "id:" + s }
                if case .number(let n) = id { return "id:\(n)" }
            }
            if let k = o["key"]?.string { return "key:" + k }
            if let inst = o["instrument"], let p = inst["providerID"]?.string, let s = inst["symbol"]?.string { return "inst:\(p):\(s)" }
            if let p = o["providerID"]?.string, let s = o["symbol"]?.string { return "inst:\(p):\(s)" }
            return nil
        default: return nil
        }
    }

    /// An object without its id (nil for anything else), to tell copies made on two devices apart from new items.
    static func withoutID(_ v: JSONValue) -> JSONValue? {
        guard case .object(var o) = v, o["id"] != nil else { return nil }
        o["id"] = nil
        return o.isEmpty ? nil : .object(o)
    }

    /// Lists whose elements have an identity are merged element by element, in this side's order
    /// with the other side's additions where they stood; other lists can't be (nil).
    static func arrays(_ base: [JSONValue]?, _ l: [JSONValue], _ r: [JSONValue], path: String, conflicts: inout [String]) -> [JSONValue]? {
        func keyed(_ a: [JSONValue]) -> [(String, JSONValue)]? {
            var out: [(String, JSONValue)] = [], seen = Set<String>()
            for v in a {
                guard let id = identity(v), seen.insert(id).inserted else { return nil }
                out.append((id, v))
            }
            return out
        }
        guard var lk = keyed(l), let rk = keyed(r) else { return nil }
        if base == nil {
            // Joining: nothing in common yet. What this side has that the other has too, under
            // another id (the starter watchlist each device made, a CSV imported on both), is one.
            let remoteContent = Set(rk.compactMap { withoutID($0.1) })
            let remoteIDs = Set(rk.map(\.0))
            lk.removeAll { !remoteIDs.contains($0.0) && withoutID($0.1).map(remoteContent.contains) == true }
        }
        let bk = base.flatMap(keyed)
        let bMap = Dictionary(uniqueKeysWithValues: bk ?? [])
        let lMap = Dictionary(uniqueKeysWithValues: lk), rMap = Dictionary(uniqueKeysWithValues: rk)

        func resolved(_ id: String) -> JSONValue? {
            let p = path + "[" + id + "]"
            switch (lMap[id], rMap[id]) {
            case let (lv?, rv?): return value(bMap[id], lv, rv, path: p, conflicts: &conflicts)
            case let (lv?, nil):
                if let bv = bMap[id] {
                    if bv == lv { return nil }          // removed there, untouched here
                    conflicts.append(p)                 // removed there, changed here: keep
                }
                return lv
            case let (nil, rv?):
                if let bv = bMap[id] {
                    if bv == rv { return nil }
                    conflicts.append(p)
                }
                return rv
            case (nil, nil): return nil
            }
        }

        // This side's order; each of the other side's new elements goes right after its predecessor there.
        var order = lk.map(\.0)
        var placed = Set(order)
        for (i, (id, _)) in rk.enumerated() where !placed.contains(id) {
            let after = rk[..<i].reversed().first { placed.contains($0.0) }?.0
            let at = after.flatMap { a in order.firstIndex(of: a).map { $0 + 1 } } ?? 0
            order.insert(id, at: at)
            placed.insert(id)
        }
        return order.compactMap(resolved)
    }
}
