# Mac ↔ iPhone/iPad feature parity

Inventory of 2026-12-08 (branch `macos-native`, after dd82f7a). Sources: `macos/Sources/ShareWatching/{Views,App}`
and `ios/ShareWatching/{Views,App}`.

**Both** = on both apps (the iOS version may be simpler, noted). **Mac** = Mac only, could come to iOS.
**Mac (n/a)** = can't, or makes no sense, on iOS (reason given). **iOS** = iOS only.

Most Mac logic sits in `AppModel` (Mac app target, imports AppKit), not in `ShareWatchingCore`. The iOS
app has its own `PhoneModel`. Closing a gap usually means first moving that logic into Core.

## Watchlists and symbols

| Feature | Where | Notes |
|---|---|---|
| Watchlists with live quotes, change % | Both | iOS: no "≈ base currency" line under foreign prices |
| Add symbol (provider search, or typed as-is) | Mac | iOS says "Add symbols on the Mac" |
| New / rename / delete watchlist, reorder, remove a symbol | Mac | |
| Context menu per symbol: Buy/Sell, order costs, add alert, open in new window | Mac | Each depends on that feature reaching iOS |
| Auto-refresh every N seconds | Mac | iOS refreshes on opening the app and on pull-to-refresh |
| EODHD real-time stream (WebSocket) | Mac | Possible on iOS while the app is in front |
| Price problems (no key, provider error) | Both | |
| Last-refresh time, EODHD plan badges, API calls left today | Mac | |

## Portfolio

| Feature | Where | Notes |
|---|---|---|
| Total value, gain, holdings, cash in base currency (ECB FX) | Both | iOS: summary list, no realised gains |
| Positions table (realised/unrealised, cost method) | Mac | |
| Transactions: list, add, edit, delete, bank/broker per transaction | Mac | iOS: "Transactions are entered on the Mac" |
| Import / export CSV | Mac | Possible on iOS (file importer, share sheet) |
| Check for splits (provider) and add the ones picked | Mac | |
| Allocation: groups, targets, what-if | Mac | |
| Asset mix & risk, banks | Mac | |
| X-ray (what the funds hold together) | Mac | |
| Stress test | Mac | |

## Charts

| Feature | Where | Notes |
|---|---|---|
| Price chart, daily | Both | iOS: line or candles, 1M–Max, 200-day average |
| Intraday intervals | Mac | |
| All 10 chart styles (hollow, Heikin Ashi, Renko, Kagi…) | Mac | iOS: line and candles |
| Indicators (overlays, sub-panes: volume, RSI, MACD…), indicator builder | Mac | iOS ignores the indicators in the synced chart settings |
| Saved chart setups (per symbol / general) | Mac | Setups sync; iOS could at least show them |
| Drawings with layers | Mac | Drawings sync; iOS doesn't show them |
| Triggers ("A crosses B"), markers, scorecard | Mac | |
| Trigger events list | Mac | |
| Hover OHLC, zoom, scroll | Mac | iOS: none |
| Context: 52-week range, 200-day average, largest falls | Both | |
| Your position on the chart page | iOS | Mac shows it in the Portfolio |
| Trading-window badge (Europe and New York both open) | Mac | |
| Extra chart windows, reopened at launch | Mac (n/a) | No windows on iPhone; iPad could, low value |
| Draw/View/Market menus, keyboard shortcuts | Mac (n/a) | macOS menus. iPad hardware-keyboard shortcuts possible |

## Decisions and planning

| Feature | Where | Notes |
|---|---|---|
| Journal: read, write a new entry | Both | |
| Journal: edit, delete, look back (Done / Later), filter | Mac | iOS lists "Time to look back" but can't do it |
| Monthly plan (set up, orders due, log) and reminder | Mac | |
| Advisor: the app's checks, preferences | Mac | |
| Advisor: second opinion from a language model | Mac | Keys sync with full sync, so possible |
| Capital gains tax tracker | Mac | |
| Order cost calculator | Mac | |
| Rebalance / group rebalance | Mac | |
| Compare (ETFs rebased to 100) | Mac | |
| Backtest | Mac | |

## Alerts

| Feature | Where | Notes |
|---|---|---|
| Alert rules (price, indicator), editor, recent events | Mac | Rules and events sync, so iOS could show and edit them |
| Notifications while the app is open | Mac | Possible on iOS (local notifications) |
| Checking with no window open (menu-bar item, keeps running) | Mac (n/a) | iOS doesn't let an app keep running. Background App Refresh runs now and then, when iOS decides, so it can't promise to catch a crossing. Real alerts on a closed phone would need a server and push |

## Trading

| Feature | Where | Notes |
|---|---|---|
| Order ticket: cost estimate, entry check, practice vs real money | Mac | |
| Orders list, detail, cancel, executions to the portfolio | Mac | |
| Practice (simulated) broker | Mac | Fills against the app's quotes: works on iOS |
| Ticket broker (place it at the bank, record the execution) | Mac | Works on iOS |
| Saxo order API | Mac | Possible on iOS with its own sign-in (refresh tokens rotate, never synced). Real orders: never in testing |

## Settings

| Feature | Where | Notes |
|---|---|---|
| API keys for data providers | Both | iOS: Sync & Keys, providers in use only |
| Saxo sign-in for prices | Both | Per device |
| Data providers: add, edit, remove (EODHD, custom HTTP, demo, Saxo prices) | Mac | |
| "Command" data provider (runs a local program) | Mac (n/a) | iOS apps can't start other programs (no `Process`, sandbox). `CommandProvider.run` throws `unsupported` on iOS; such symbols show as unavailable there |
| Brokers: connections, secrets, tariffs, add to portfolio | Mac | |
| Costs & taxes: tariffs, venue tiers | Mac | |
| Advisor: language-model keys | Mac | Sync with full sync; no iOS editor |
| General: refresh interval, cost method, base currency, ECB conversion, update rates, clear bar cache | Mac | iOS uses the synced base currency |
| Data browser (local store answered like the EODHD API) | Mac | Little use on a phone |
| `--data-dir` | Mac (n/a) | Command-line option; iOS has one sandbox |

## Sync

| Feature | Where | Notes |
|---|---|---|
| Open a data file, passphrase, sync now, stop | Both | |
| Full key sync toggle | Both | |
| Create a data file | Mac | iOS can only open one |
| Change passphrase | Mac | |
| Data file in a folder | Both | iOS: document picker (Files, cloud providers) |
| WebDAV server | Mac | Core's `WebDAVTransport` already builds for iOS; needs UI and a `SyncLocation` case |
| Google Drive / OneDrive sign-in in the app | iOS | Mac uses the drive's own sync app and a folder |
| Show the file in Finder | Mac (n/a) | |
