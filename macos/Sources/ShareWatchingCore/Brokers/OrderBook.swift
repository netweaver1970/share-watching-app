// SPDX-License-Identifier: Apache-2.0
// Bookkeeping shared by every broker: turning what a broker reports into fills, fills into
// Portfolio trades, and a practice broker's orders into holdings and cash.
import Foundation

public enum OrderBook {
    /// Applies a broker's update to an order and returns the fills it adds. Brokers report running
    /// totals (units filled, their average price, fees so far); the new fill is the difference,
    /// never more than the order's quantity. An order is only closed as filled when its fills
    /// cover what the broker reports: units without a price leave it open to be recorded by hand.
    @discardableResult
    public static func apply(_ u: OrderUpdate, to order: inout BrokerOrder, at date: Date) -> [OrderFill] {
        let before = (order.status, order.fills.count, order.brokerOrderID)
        if let id = u.brokerOrderID { order.brokerOrderID = id }
        if let m = u.message { order.message = m }
        var added: [OrderFill] = []
        let reported = min(max(0, u.filledQuantity), order.request.quantity)
        let had = order.filledQuantity
        let q = reported - had
        if q > 1e-9, let avg = u.averagePrice, avg > 0 {
            // The units filled now are at the price that brings the running average to the broker's.
            let before = order.fills.map { $0.quantity * $0.price }.reduce(0, +)
            var price = (reported * avg - before) / q
            if !(price > 0) || !price.isFinite { price = avg }
            let fees: Double
            if let total = u.fees { fees = max(0, total - order.fees) }
            else { fees = (order.request.estimatedFees ?? 0) * q / max(order.request.quantity, q) }
            let f = OrderFill(date: date, quantity: q, price: price, fees: fees)
            order.fills.append(f)
            added.append(f)
        }
        order.status = u.status
        let unpriced = reported - order.filledQuantity > 1e-9
        if unpriced || (u.status == .filled && order.filledQuantity <= 1e-9) {
            order.status = .unknown
            order.message = "\(order.brokerName) reports \(reported.formatted()) executed but not at what price: record the execution from the broker's note."
        } else if order.request.quantity - order.filledQuantity < 1e-9 {
            // Everything ordered is filled, whatever the broker calls the state.
            order.status = .filled
        }
        // Stamped only when something changed: an order whose state stays unknown keeps its time.
        if before != (order.status, order.fills.count, order.brokerOrderID) { order.updated = date }
        return added
    }

    /// Records an execution you report yourself (a ticket placed at the broker).
    @discardableResult
    public static func record(_ fill: OrderFill, in order: inout BrokerOrder) -> OrderFill {
        order.fills.append(fill)
        order.updated = fill.date
        order.status = order.filledQuantity >= order.request.quantity - 1e-9 ? .filled : .partiallyFilled
        return fill
    }

    /// The Portfolio trade for a fill.
    public static func trade(_ fill: OrderFill, of order: BrokerOrder, bank: String? = nil) -> Trade {
        Trade(date: fill.date, kind: order.request.side == .buy ? .buy : .sell, instrument: order.request.instrument,
              quantity: fill.quantity, price: fill.price, fees: fill.fees,
              note: "\(order.brokerName) order" + (order.brokerOrderID.map { " \($0)" } ?? "") + (order.practice ? " (practice)" : ""),
              broker: bank)
    }

    /// Units held through one broker's orders, by Instrument.id (for practice money).
    public static func holdings(_ orders: [BrokerOrder], broker: String) -> [String: Double] {
        var out: [String: Double] = [:]
        for o in orders where o.brokerID == broker {
            let q = o.filledQuantity
            out[o.request.instrument.id, default: 0] += o.request.side == .buy ? q : -q
        }
        return out.filter { abs($0.value) > 1e-9 }
    }

    /// Cash moved by one broker's orders, by currency: prices in the listing's currency, fees in
    /// `account`'s. The caller adds the starting cash and converts.
    public static func cashFlows(_ orders: [BrokerOrder], broker: String, account: String) -> [String: Double] {
        var out: [String: Double] = [:]
        for o in orders where o.brokerID == broker {
            let ccy = o.request.instrument.currency.isEmpty ? account : o.request.instrument.currency
            for f in o.fills {
                out[ccy, default: 0] += (o.request.side == .buy ? -1 : 1) * f.quantity * f.price
                out[account, default: 0] -= f.fees
            }
        }
        return out
    }

    /// Units an open order (a ticket too) still sets aside (sells) or cash it may still need (buys,
    /// in the listing's currency at its limit or last fill), so two orders can't spend the same thing.
    public static func reserved(_ orders: [BrokerOrder], broker: String, instrument: String? = nil) -> (units: Double, buyValue: [String: Double]) {
        var units = 0.0, value: [String: Double] = [:]
        for o in orders where o.brokerID == broker && o.status.isOpen {
            let left = max(0, o.request.quantity - o.filledQuantity)
            if o.request.side == .sell, instrument == nil || o.request.instrument.id == instrument { units += left }
            if o.request.side == .buy {
                let p = o.request.limitPrice ?? o.fills.last?.price ?? 0
                value[o.request.instrument.currency, default: 0] += left * p
            }
        }
        return (units, value)
    }
}
