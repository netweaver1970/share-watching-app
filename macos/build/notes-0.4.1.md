SharesWatch for macOS 0.4.1 (SwiftUI, macOS 14+, universal: Apple silicon and Intel).

**Download** `SharesWatch-macOS-0.4.1.zip`, unzip, and move *SharesWatch* to Applications, replacing the old one. Your data, Keychain entries and settings carry over. The app is signed but not notarized: the first time, right-click it and choose **Open** (or System Settings → Privacy & Security → Open Anyway).

**Full sync (opt-in): Settings → Sync → Also sync API keys.** When it's on, your API keys travel with your data, so a new device works straight away.

- **What syncs:** the keys of your data providers, language models and broker connections.
- **Where they go:** only into the passphrase-encrypted data file, never into a readable file.
- **Never synced:** broker sign-in sessions, which belong to one device, your WebDAV password, and the data file's own key.
- **Which version wins:** the newest change to a key, and removing a key on one device removes it everywhere.
- **One switch for all devices:** the switch syncs too. Turn it off and the keys leave the file; each device keeps the keys it already has.
- **Before you switch it on:** update every device that uses the data file to this version first.

**Password managers:** the passphrase fields now accept AutoFill, so you can fill the passphrase from your password manager.

Not financial advice.
