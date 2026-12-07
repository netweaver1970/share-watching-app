# Share Watching for macOS

A native SwiftUI rewrite of the Share Watching App for macOS 14+, with a **pluggable data provider**:
EODHD, a demo feed, any REST/JSON API you describe without code, your own program, or a Swift type.

## Build and run

```sh
cd macos
scripts/make-app.sh            # builds "build/Share Watching.app" (release, signed)
open "build/Share Watching.app"
scripts/make-app.sh --install  # also copies it to /Applications
swift test                     # core tests
scripts/package-release.sh     # universal app, zipped for a release
```

`swift run ShareWatching` also works for development, and `open Package.swift` opens it in Xcode.

![Chart with indicators](docs/screenshots/indicators.png)

## How it differs from the Windows version

Both apps share the goal (watch and analyse shares and ETFs with EODHD data) and many ideas, but
the macOS app is its own implementation, written for macOS, and leans towards the private
investor who saves monthly into a few ETFs.

| | Windows (Qt/C++) | macOS (SwiftUI) |
|---|---|---|
| Indicators | Written in **C++** scripts (NTF), compiled and hot-reloaded; built-ins are editable scripts | **No code**: pick a type and set its inputs in a builder (moving averages, Bollinger, price channel, VWAP, RSI, MACD, stochastic, ATR, rate of change, distance from high, period opens, volume profile, RSI divergence, fills between lines); each comes with a plain-language explanation |
| Data | EODHD only | **Pluggable**: EODHD, a demo feed, any REST/JSON API described in Settings without code (Binance, Twelve Data, Alpha Vantage templates), your own program, or a Swift type |
| Windows | Up to eight docked chart windows with layout presets and link groups | One main window plus any number of chart windows (linked or fixed) |
| Layers | Indicator, trigger and drawing layers with visibility, order, opacity, icon and lock | Drawing layers with the same controls; indicators and triggers are lists per chart |
| Triggers | Rule builder or indicator alert conditions | Rule builder plus a **scorecard**: how the price did after each past signal, against buying on any day |
| Advisor | — | **Advisor**: next steps (buy, hold, trim, use the tax allowance) from your portfolio, target mix, monthly plan and preferences, with an optional **second opinion from a language model** (Claude, OpenAI, Gemini, Mistral, or a local Ollama model, your own API key in the Keychain; the page shows exactly what is sent) |
| Saving plan | — | **Monthly plan**: amount, buy day and broker; each month the orders to place (whole units, with costs), a reminder while the market is open, and a log |
| Costs and taxes | — | Order costs per broker (Belgian stock exchange tax, commission, currency fee, spread), Belgian capital gains tax with the yearly allowance, rebalancing, compare, and a saving-plan backtest |
| Trading | — | **Trade** from the app through one broker interface: a **practice broker** (practice money against the app's quotes), an **order ticket** for brokers without an order API (for any bank in the list, MeDirect ready-made: the app prepares the order, you place it and record the execution), and **Saxo Bank OpenAPI** (sign-in in your browser, SIM test environment first). Executions can be booked into the Portfolio |
| Alerts | Trigger notifications | Price and indicator alerts, also from the menu bar when the window is closed |

What both have: watchlists, candles to Renko and Kagi, base-currency conversion, a transaction
portfolio (FIFO or average cost, cash accounts, splits, CSV), drawings anchored to time and price,
a trigger events list, the EODHD plan detection (real-time stream and intraday lock-out), a request
planner that spends the daily allowance by priority, a local store with a Data Browser that answers
like the API, and a demo mode.

## Screenshots

| | |
|---|---|
| ![Triggers and scorecard](docs/screenshots/triggers.png) Triggers with the scorecard | ![Drawing layers](docs/screenshots/drawing-layers.png) Drawing layers: a locked support layer and an ideas layer at 50% |
| ![Advisor](docs/screenshots/advisor-llm.png) Advisor: the app's checks, then an optional second opinion | ![Language models](docs/screenshots/settings-llm.png) Pick a language model and add its key |
| ![Monthly plan](docs/screenshots/monthly-plan.png) Monthly plan: this month's orders with costs | ![Portfolio](docs/screenshots/portfolio.png) Portfolio with a cash account |
| ![Trigger events](docs/screenshots/trigger-events.png) Trigger events | ![Data Browser](docs/screenshots/data-browser.png) Data Browser: the local store, queried like the API |

All screenshots use the built-in demo feed (synthetic prices).

## Features

- Watchlists (several, reorderable) with live quotes and day change; EODHD real-time streaming
  where the plan has it, polling otherwise.
- Charts (Swift Charts): candles, hollow and volume candles, bars, line, stepped line, area, Heikin
  Ashi, Renko and Kagi; 1m to 1M. Intervals a provider does not serve are built from finer bars.
  Drag or scroll to pan, pinch to zoom, hover for values; extra chart windows, linked or fixed.
- No-code indicators and triggers per chart (or one general setup), saved setups, undo.
- Drawings (trend line, ray, extended line, horizontal and vertical lines, rectangle, Fibonacci) in
  layers with visibility, order, opacity, icon and lock.
- Trigger events list and notifications; price and indicator alerts.
- Portfolio: buys, sells, dividends, cash deposits and withdrawals, interest, costs and splits
  (with split suggestions from the provider), each with the bank or broker it is at; FIFO or average cost; CSV import and export.
- Target allocation: your own groups (US shares, Europe, gold, cash, money held elsewhere…) with a target share each,
  the drift from it, and a what-if: price moves, money in or out, buying or rebalancing towards the targets, other targets
  (once a group with ETFs has a target, Rebalance, the monthly plan and the advisor work over the groups).
- Asset mix and risk: each holding's split over shares, bonds, gold and cash (from the data provider where it knows
  the fund, else guessed from its name; editable, with a "Look it up" link to the fund's justETF page), the
  split of everything, the risk level it amounts to next to your profile, and what is held at each bank.
- Banks and brokers: one list for the whole app (Belfius Re=Bel, MeDirect, Saxo Bank built in, your own added),
  each with its price sheet.
- Base currency with ECB rates; order costs per broker; Belgian capital gains tax; rebalancing;
  compare; saving-plan backtest; monthly plan; advisor.
- Entry check on the order ticket: whether the markets that price the fund are open (and not in the first or last
  15 minutes), the spread, fees as a share of the order, and the price against its 52-week range and 200-day average.
- Trading: practice broker, order tickets for any bank in the list, Saxo Bank OpenAPI (SIM and live); orders are
  followed until filled and can be booked into the Portfolio.
- Saxo Bank as a price source (read-only, through a Saxo connection): delayed prices with bid and ask and price
  history, without a daily allowance; any instrument can take its prices from it while keeping its own data.
- EODHD: plan detection without spending calls, a request planner (priorities, de-duplication,
  pacing, back-off, a reserve of the daily allowance), the calls left in the status bar and what they were spent on.
- Local store: re-opening a chart only asks for bars newer than the stored ones; the Data Browser
  (Market → Data Browser…, ⌥⌘D) queries it like the EODHD API without a single request.
- API keys live in the macOS Keychain, never in the settings file or exported profiles.

## Download

Releases carry a universal app (Apple silicon and Intel). It is signed but not notarized: the first
time, right-click the app and choose **Open** (or System Settings → Privacy & Security → Open
Anyway).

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

The Qt/C++ app in the repository root is the original (Windows-first, EODHD only). This macOS app
is a separate implementation; see *How it differs from the Windows version* above.

Licence: Apache-2.0, as the rest of the repository.
