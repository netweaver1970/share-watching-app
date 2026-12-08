// SPDX-License-Identifier: Apache-2.0
// A decision journal: why you bought or sold, and what would make you change your mind, written
// when you decide; the app asks you to look back after a while and shows what happened since.
// Your own patterns become visible, which helps more than one more indicator.
import Foundation

public struct JournalEntry: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case buy = "Buy", sell = "Sell", hold = "Hold", note = "Note"
        public var id: String { rawValue }
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    /// Instrument.id, with the symbol and name as they were (the instrument may be removed later).
    public var instrumentID: String?
    public var symbol: String
    public var name: String
    /// The price when you wrote it, in the listing's currency.
    public var price: Double?
    public var why: String
    public var changeMind: String
    /// When to look back.
    public var reviewDate: Date?
    /// When you looked back, and what you thought then.
    public var reviewed: Date?
    public var lookingBack: String
    /// The order it was written with (on the order ticket).
    public var orderID: UUID?

    public init(id: UUID = UUID(), date: Date = .now, kind: Kind, instrument: Instrument?, price: Double?, why: String,
                changeMind: String = "", reviewDate: Date? = nil, orderID: UUID? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.instrumentID = instrument?.id
        self.symbol = instrument?.symbol ?? ""
        self.name = instrument?.name ?? ""
        self.price = price
        self.why = why
        self.changeMind = changeMind
        self.reviewDate = reviewDate
        self.reviewed = nil
        self.lookingBack = ""
        self.orderID = orderID
    }

    public func due(at now: Date = .now) -> Bool {
        reviewed == nil && (reviewDate.map { $0 <= now } ?? false)
    }

    /// The price's move since the entry, percent.
    public func change(now price: Double?) -> Double? {
        guard let a = self.price, a > 0, let b = price, b > 0 else { return nil }
        return (b / a - 1) * 100
    }

    /// The review delays offered: 1, 3, 6 or 12 months.
    public static let reviewMonths = [1, 3, 6, 12]

    public static func reviewDate(months: Int?, from d: Date = .now) -> Date? {
        months.flatMap { Calendar.current.date(byAdding: .month, value: $0, to: d) }
    }
}

public enum JournalStats {
    /// Of the reviewed buys, how many were higher after; and what you wrote looking back.
    public static func summary(_ entries: [JournalEntry], prices: (String) -> Double?) -> (written: Int, reviewed: Int, due: Int, higher: Int, priced: Int) {
        let now = Date()
        var higher = 0, priced = 0
        for e in entries where e.kind == .buy {
            if let id = e.instrumentID, let c = e.change(now: prices(id)) {
                priced += 1
                if c > 0 { higher += 1 }
            }
        }
        return (entries.count, entries.filter { $0.reviewed != nil }.count, entries.filter { $0.due(at: now) }.count, higher, priced)
    }
}

// Journal changes shared by the Mac and the iPhone app.
extension AppData {
    /// Adds a new entry (newest first) or replaces the one with the same id.
    public mutating func saveJournal(_ e: JournalEntry) {
        if let i = journal.firstIndex(where: { $0.id == e.id }) { journal[i] = e } else { journal.insert(e, at: 0) }
    }

    public mutating func deleteJournal(_ id: UUID) {
        journal.removeAll { $0.id == id }
    }

    /// The look back: what you think now, written today. An empty text changes nothing.
    public mutating func reviewJournal(_ id: UUID, lookingBack text: String, at date: Date = .now) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = journal.firstIndex(where: { $0.id == id }) else { return }
        journal[i].reviewed = date
        journal[i].lookingBack = t
    }

    /// "Later": ask again in a month (from today).
    public mutating func postponeJournal(_ id: UUID, months: Int = 1, from date: Date = .now) {
        guard let i = journal.firstIndex(where: { $0.id == id }) else { return }
        journal[i].reviewDate = JournalEntry.reviewDate(months: months, from: date)
    }
}

extension JournalEntry {
    /// Points the entry at another instrument (or none), with that instrument's price now.
    public mutating func setInstrument(_ inst: Instrument?, price: Double?) {
        instrumentID = inst?.id
        symbol = inst?.symbol ?? ""
        name = inst?.name ?? ""
        self.price = price
    }
}
