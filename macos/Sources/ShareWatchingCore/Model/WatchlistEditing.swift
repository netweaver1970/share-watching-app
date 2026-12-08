// SPDX-License-Identifier: Apache-2.0
// Watchlist changes shared by the Mac and the iPhone app: add a symbol, remove one, delete a list,
// and forget what a symbol leaving every list and the portfolio leaves behind.
import Foundation

extension AppData {
    /// An instrument on a watchlist or in a transaction, by Instrument.id.
    public func knownInstrument(_ id: String) -> Instrument? {
        for l in watchlists { if let i = l.items.first(where: { $0.id == id }) { return i.instrument } }
        return transactions.first { $0.instrument.id == id }?.instrument
    }

    /// Adds a symbol to a list (the first when nil or gone; a new one when there is none). A symbol
    /// already on that list isn't added twice. Returns whether it was added.
    @discardableResult
    public mutating func addToWatchlist(_ inst: Instrument, list listID: UUID? = nil) -> Bool {
        guard let li = watchlists.firstIndex(where: { $0.id == listID }) ?? (watchlists.isEmpty ? nil : 0) else {
            watchlists.append(Watchlist(name: "Watchlist", items: [WatchItem(instrument: inst)]))
            return true
        }
        guard !watchlists[li].items.contains(where: { $0.id == inst.id }) else { return false }
        watchlists[li].items.append(WatchItem(instrument: inst))
        return true
    }

    /// Removes a symbol from one list. Returns the ids no longer known anywhere.
    @discardableResult
    public mutating func removeFromWatchlist(_ itemID: String, list listID: UUID) -> [String] {
        guard let li = watchlists.firstIndex(where: { $0.id == listID }) else { return [] }
        watchlists[li].items.removeAll { $0.id == itemID }
        return forgetUnused([itemID])
    }

    /// A new, empty list with a numbered name. Returns its id.
    @discardableResult
    public mutating func newWatchlist() -> UUID {
        let w = Watchlist(name: "Watchlist \(watchlists.count + 1)")
        watchlists.append(w)
        return w.id
    }

    /// Renames a list; an empty name gets a plain one back (a list keeps a name).
    public mutating func renameWatchlist(_ id: UUID, to name: String) {
        guard let li = watchlists.firstIndex(where: { $0.id == id }) else { return }
        let t = name.trimmingCharacters(in: .whitespaces)
        watchlists[li].name = t.isEmpty ? "Watchlist" : t
    }

    /// Deletes a list (never the last one). Returns the ids no longer known anywhere.
    @discardableResult
    public mutating func deleteWatchlist(_ id: UUID) -> [String] {
        guard watchlists.count > 1, let list = watchlists.first(where: { $0.id == id }) else { return [] }
        watchlists.removeAll { $0.id == id }
        return forgetUnused(list.items.map(\.id))
    }

    /// After symbols leave the watchlists: those no longer on any list nor in the portfolio drop
    /// their target weight and Compare place (nothing can price them). Returns those ids.
    @discardableResult
    public mutating func forgetUnused(_ ids: [String]) -> [String] {
        var gone: [String] = []
        for id in ids where knownInstrument(id) == nil {
            targets[id] = nil
            for g in allocation.indices { allocation[g].members.removeAll { $0 == id } }
            compareIDs?.removeAll { $0 == id }
            gone.append(id)
        }
        return gone
    }
}
