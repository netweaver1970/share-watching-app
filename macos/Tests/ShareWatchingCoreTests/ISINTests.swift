// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct ISINTests {
    @Test func checkDigit() {
        for good in ["IE00B4L5Y983", "US0378331005", "LU0274208692", "ie00b4l5y983"] { #expect(ISIN.isValid(good), "\(good)") }
        for bad in ["IE00B4L5Y984", "US0378331006", "IE00B4L5Y98", "IE00B4L5Y9833", "1E00B4L5Y983", "IE00B4L5Y98X", "", "IE00B4L5Y-83"] {
            #expect(!ISIN.isValid(bad), "\(bad)")
        }
    }

    @Test func foundInAName() {
        #expect(ISIN.find(in: "iShares Core MSCI World - TER 0.20% - IE00B4L5Y983") == "IE00B4L5Y983")
        #expect(ISIN.find(in: "Apple Inc (US0378331005)") == "US0378331005")
        // A 12-character word with a wrong check digit is not an ISIN.
        #expect(ISIN.find(in: "Fund IE00B4L5Y984 class") == nil)
        #expect(ISIN.find(in: "Synthetic Technology Co") == nil)
    }

    @Test func eodhdPicksTheListingOfTheSymbol() {
        let rows: [[String: Any]] = [
            ["Code": "IWDA", "Exchange": "LSE", "ISIN": "IE00B4L5Y983"],
            ["Code": "IWDA", "Exchange": "AS", "ISIN": "IE00B4L5Y983"],
            ["Code": "AAPL", "Exchange": "US", "ISIN": "US0378331005"],
            ["Code": "AAPL", "Exchange": "MX", "ISIN": NSNull()],
            ["Code": "BAD", "Exchange": "US", "ISIN": "US0378331006"],
        ]
        #expect(EODHDProvider.isin(in: rows, code: "AAPL", exchange: "US") == "US0378331005")
        #expect(EODHDProvider.isin(in: rows, code: "aapl", exchange: "us") == "US0378331005")
        #expect(EODHDProvider.isin(in: rows, code: "AAPL", exchange: "MX") == nil)
        #expect(EODHDProvider.isin(in: rows, code: "IWDA", exchange: nil) == "IE00B4L5Y983")
        // Another exchange's listing of the same code is not taken: it may be another security.
        #expect(EODHDProvider.isin(in: rows, code: "IWDA", exchange: "XETRA") == nil)
        // A malformed ISIN from the provider is ignored.
        #expect(EODHDProvider.isin(in: rows, code: "BAD", exchange: "US") == nil)
    }

    @Test func saxoPresetsAreSimPracticeAndLiveReal() throws {
        let kind = try #require(BrokerRegistry.shared.kind(BrokerRegistry.saxo))
        #expect(kind.presetsOnly)
        let ctx = BrokerContext(secrets: MemorySecretStore(), fetch: { _ in throw URLError(.notConnectedToInternet) })
        let sim = try BrokerRegistry.shared.make(SaxoBroker.sim, context: ctx)
        let live = try BrokerRegistry.shared.make(SaxoBroker.live, context: ctx)
        #expect(sim.capabilities.practice)
        #expect(!live.capabilities.practice)
    }
}
