# Share Watching for macOS

A native SwiftUI rewrite of the Share Watching App for macOS 14+, with a **pluggable data provider**:
EODHD, a demo feed, any REST/JSON API you describe without code, your own program, or a Swift type.

## Build and run

```sh
cd macos
scripts/make-app.sh            # builds "build/Share Watching.app" (release, ad-hoc signed)
open "build/Share Watching.app"
scripts/make-app.sh --install  # also copies it to /Applications
swift test                     # core tests: indicators, providers, portfolio, cache
```

`swift run ShareWatching` also works for development, and `open Package.swift` opens it in Xcode.

## Features

- Watchlists (several, reorderable) with live quotes and day change, polled at a set interval.
- Charts (Swift Charts): candles, bars, line, area, Heikin Ashi; 1m to 1M intervals. Intervals a
  provider does not serve are built locally from finer bars. Drag or scroll to pan, pinch or
  scroll vertically to zoom, hover for OHLC values.
- Indicators: SMA, EMA, Bollinger Bands, VWAP (daily anchor intraday), RSI, MACD, volume.
- Portfolio: buy, sell and dividend transactions; FIFO or average cost; realised and unrealised
  P/L; CSV import and export.
- Bar cache: re-opening a chart only asks the provider for bars newer than the cached ones.
- API keys live in the macOS Keychain, never in the settings file or exported profiles.

## Choosing a data provider and entering your API key

Open **Settings → Data Providers** (⌘, or the antenna button in the toolbar / sidebar).

1. Click **+** and pick a kind (EODHD, Custom HTTP / JSON, Your own program) or a template
   (Binance, Twelve Data, Alpha Vantage).
2. Paste the key in **API key** and click **Save**: it goes to the Keychain.
3. Click **Test connection**.
4. Click **Make default**: new symbols you add (⌘K) come from this provider.

Each watchlist entry remembers its provider, so one watchlist can mix providers. Symbols already
on a list stay with the provider they were added from: add them again from the new one (EODHD
symbols are `CODE.EXCHANGE`, e.g. `AAPL.US`, `VWRL.LSE`).

## Using your own provider

Pick whichever fits; all three appear in the same provider list.

### 1. Custom HTTP / JSON (no code)

Describe the API in Settings: base URL, headers, URL templates and where the fields are in the
JSON. Placeholders: `{symbol}` `{symbols}` `{query}` `{interval}` `{from}` `{to}` `{apiKey}`
plus any extra field you add. Supported response shapes:

| Layout | Example |
|---|---|
| Array of rows (objects) | `[{"t": 1700000000, "o": 1, "h": 2, "l": 0.5, "c": 1.5, "v": 100}]` |
| Array of rows (arrays) | `[[1700000000000, "1", "2", "0.5", "1.5", "100"]]` — fields `[0]` … `[5]` |
| Parallel arrays | `{"t": [...], "o": [...], "h": [...], ...}` |
| Object keyed by time | `{"2024-01-02": {"1. open": "1", ...}}` |

Paths like `data.values` or `chart.result[0].indicators.quote[0]` reach nested data. Times can
be Unix seconds or milliseconds, ISO 8601, `yyyy-MM-dd` or `yyyy-MM-dd HH:mm:ss` (or automatic).
The Binance, Twelve Data and Alpha Vantage templates are worked examples. **Export profile…**
saves a provider as JSON (without secrets) to share or keep; **+ → Import profile…** loads one.

### 2. Your own program

Any executable that prints JSON: Python, Node, a shell script, a binary. The app runs

```
<program> [fixed args] search <query>
<program> [fixed args] bars <symbol> <interval> <fromUnix> <toUnix>
<program> [fixed args] quotes <symbol> [<symbol> ...]
```

with settings as `SWA_<FIELD>` environment variables (e.g. `SWA_APIKEY`). See
[`Examples/command-provider.py`](Examples/command-provider.py), which serves CSV files.

### 3. A Swift provider

Implement `MarketDataProvider` (`Sources/ShareWatchingCore/Providers/MarketDataProvider.swift`)
and register a kind at start-up:

```swift
ProviderRegistry.shared.register(ProviderKind(
    id: "mycorp", name: "MyCorp feed",
    fields: [ProviderField(key: "apiKey", label: "API key", secret: true)],
    make: { config, settings in try MyCorpProvider(id: config.id, settings: settings) }))
```

Providers declare their native intervals, search and quote support, streaming (`quoteStream`) and
minimum poll interval; the app adapts to what is there.

## Layout

```
Sources/ShareWatchingCore/   models, providers, indicators, portfolio, cache, Keychain (no UI)
Sources/ShareWatching/       the SwiftUI app
Tests/ShareWatchingCoreTests/
Examples/                    command-provider example
scripts/make-app.sh          .app bundler
```

## Relation to the Qt app

The Qt/C++ app in the repository root is the original (Windows-first, EODHD only). This macOS
app is a new implementation of its core: watchlist, charts, indicators, portfolio and data
access. Not ported (yet): user-scripted C++ indicators, drawings, triggers, layers and setups,
multi-window chart layouts, base-currency conversion, WebSocket streaming.

Licence: Apache-2.0, as the rest of the repository.
