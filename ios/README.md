# SharesWatch for iPhone and iPad

(The app shows as "SharesWatch"; the Xcode target, scheme and folder keep the name
"Share Watching" / `ShareWatching`, and the bundle id stays `com.sharewatching.ios`.)

A read-mostly companion to the Mac app. It shares data with the Mac through the
encrypted data file (Settings › Sync on the Mac), the way KeePassXC shares a database:
open the same file from a synced folder, type the passphrase once, and both devices
merge their changes into it.

What it does (v1):

- **Sync & Keys**: open the data file with the document picker (a security-scoped
  bookmark is kept), enter the passphrase (the derived key goes to the Keychain through
  `DataFileKeyStore`). Syncs at launch, when the app becomes active, after a change, on
  pull-to-refresh and every two minutes while open. Shows status and conflicts.
  API keys stay in each device's Keychain unless full sync is on ("Also sync API keys",
  the same setting as on the Mac); then they travel in the encrypted file, newest change
  per key winning. They never go into `data.json` or `sync-base.json`.
- **Portfolio** in the base currency (ECB rates for other listings).
- **Watchlists** with quotes.
- **Chart** per instrument (line or candles, 200-day average) with the context numbers
  from Core (52-week range, drawdowns), your position and its journal entries.
- **Journal**: read entries from any device; a new entry syncs back to the Mac.

Ordering, alerts and the settings editors stay on the Mac for now.

## Build

Open `ShareWatching.xcodeproj` in Xcode, or:

```bash
xcodebuild -project ios/ShareWatching.xcodeproj -scheme "Share Watching" \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

The app depends on the local package `../macos` (product `ShareWatchingCore`).
Signing is automatic with the team set in the project; a device build needs an Apple
account signed in under Xcode › Settings › Accounts so Xcode can make the profile.

## Code layout

- `ShareWatching/App/PhoneModel.swift`: the app's data (`AppData`), quotes, FX, portfolio.
- `ShareWatching/App/PhoneSync.swift`: where the data file lives (`SyncLocation`) and the
  sync engine. A new kind of location (WebDAV) is a new `SyncLocation` case plus a branch
  in `PhoneSync.transport(for:)`.
- `ShareWatching/Views/`: one file per screen.

## Scripts

- The app icon is the eye icon from `macos/Resources/AppIcon-iOS-1024.png`
  (made by `macos/scripts/icon/make-icons.sh`), copied into `AppIcon.appiconset/icon-1024.png`.
- `scripts/DataFileTool`: a test tool that makes and reads data files with Core, for trying
  the sync without the Mac app. The passphrase comes from `SW_TEST_PASSPHRASE`; it never
  touches the Keychain. Commands: `create`, `show`, `note`, `keyed`, `fullsync on|off`, `setkey <account> <value>`
  (made-up keys only: `show` prints them).
