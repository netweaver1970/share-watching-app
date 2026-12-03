// SPDX-License-Identifier: Apache-2.0
// Ready-made "Custom HTTP / JSON" profiles. They double as worked examples of the mapping:
// duplicate one in Settings → Providers and change it for your own API.
import Foundation

public struct ProviderTemplate: Sendable {
    public var config: ProviderConfiguration
}

public enum ProviderTemplates {
    public static var all: [ProviderTemplate] { [binance, twelveData, alphaVantage] }

    /// Binance public market data: crypto, no key needed.
    public static var binance: ProviderTemplate {
        var p = CustomHTTPProfile()
        p.baseURL = "https://api.binance.com/api/v3"
        p.barsURLTemplate = "/klines?symbol={symbol}&interval={interval}&startTime={from}&endTime={to}&limit=1000"
        p.intervalNames = [.m1: "1m", .m5: "5m", .m15: "15m", .m30: "30m", .h1: "1h", .h4: "4h", .d1: "1d", .w1: "1w", .mn1: "1M"]
        p.rangeFormat = .unixMillis
        p.bars.layout = .rows
        p.bars.time = "[0]"; p.bars.open = "[1]"; p.bars.high = "[2]"; p.bars.low = "[3]"; p.bars.close = "[4]"; p.bars.volume = "[5]"
        p.bars.timeFormat = .unixMillis
        p.quotes.urlTemplate = "/ticker/24hr?symbol={symbol}"
        p.quotes.symbol = "symbol"; p.quotes.price = "lastPrice"; p.quotes.previousClose = "prevClosePrice"
        p.quotes.time = "closeTime"; p.quotes.timeFormat = .unixMillis
        p.minPollSeconds = 5
        p.testSymbol = "BTCUSDT"
        return ProviderTemplate(config: ProviderConfiguration(id: "tpl-binance", kind: ProviderRegistry.customHTTP,
                                                              name: "Binance (crypto, no key)", http: p))
    }

    /// Twelve Data: stocks, ETFs, forex, crypto. Free key at twelvedata.com.
    public static var twelveData: ProviderTemplate {
        var p = CustomHTTPProfile()
        p.baseURL = "https://api.twelvedata.com"
        p.barsURLTemplate = "/time_series?symbol={symbol}&interval={interval}&start_date={from}&end_date={to}&outputsize=5000&timezone=UTC&apikey={apiKey}"
        p.intervalNames = [.m1: "1min", .m5: "5min", .m15: "15min", .m30: "30min", .h1: "1h", .h4: "4h",
                           .d1: "1day", .w1: "1week", .mn1: "1month"]
        p.rangeFormat = .dateTime
        p.bars.listPath = "values"
        p.bars.time = "datetime"; p.bars.open = "open"; p.bars.high = "high"; p.bars.low = "low"; p.bars.close = "close"; p.bars.volume = "volume"
        p.bars.timeFormat = .auto
        p.quotes.urlTemplate = "/quote?symbol={symbol}&apikey={apiKey}"
        p.quotes.symbol = "symbol"; p.quotes.price = "close"; p.quotes.previousClose = "previous_close"
        p.quotes.time = "timestamp"; p.quotes.timeFormat = .unixSeconds
        p.search.urlTemplate = "/symbol_search?symbol={query}"
        p.search.listPath = "data"
        p.search.symbol = "symbol"; p.search.name = "instrument_name"; p.search.exchange = "exchange"
        p.search.currency = "currency"; p.search.type = "instrument_type"
        p.minPollSeconds = 60
        return ProviderTemplate(config: ProviderConfiguration(id: "tpl-twelvedata", kind: ProviderRegistry.customHTTP,
                                                              name: "Twelve Data", http: p))
    }

    /// Alpha Vantage daily series (the free tier serves daily bars). Free key at alphavantage.co.
    public static var alphaVantage: ProviderTemplate {
        var p = CustomHTTPProfile()
        p.baseURL = "https://www.alphavantage.co"
        p.barsURLTemplate = "/query?function={interval}&symbol={symbol}&outputsize=full&apikey={apiKey}"
        p.intervalNames = [.d1: "TIME_SERIES_DAILY"]
        p.rangeFormat = .date
        p.bars.listPath = "Time Series (Daily)"
        p.bars.layout = .keyedByTime
        p.bars.open = "1. open"; p.bars.high = "2. high"; p.bars.low = "3. low"; p.bars.close = "4. close"; p.bars.volume = "5. volume"
        p.bars.timeFormat = .date
        p.quotes.urlTemplate = "/query?function=GLOBAL_QUOTE&symbol={symbol}&apikey={apiKey}"
        p.quotes.listPath = "Global Quote"
        p.quotes.symbol = "01. symbol"; p.quotes.price = "05. price"; p.quotes.previousClose = "08. previous close"; p.quotes.time = ""
        p.search.urlTemplate = "/query?function=SYMBOL_SEARCH&keywords={query}&apikey={apiKey}"
        p.search.listPath = "bestMatches"
        p.search.symbol = "1. symbol"; p.search.name = "2. name"; p.search.exchange = "4. region"
        p.search.currency = "8. currency"; p.search.type = "3. type"
        p.minPollSeconds = 300
        return ProviderTemplate(config: ProviderConfiguration(id: "tpl-alphavantage", kind: ProviderRegistry.customHTTP,
                                                              name: "Alpha Vantage (daily)", http: p))
    }
}
