SharesWatch for macOS 0.4.0 (SwiftUI, macOS 14+, universal: Apple silicon and Intel).

**Share Watching is now SharesWatch**, with an icon of its own: an eye watching the market, candles in its iris.

**Download** `SharesWatch-macOS-0.4.0.zip`, unzip, and move *SharesWatch* to Applications. Then delete the old *Share Watching* from Applications. Your data, Keychain entries and settings carry over: it is the same app under a new name. The app is signed but not notarized: the first time, right-click it and choose **Open** (or System Settings → Privacy & Security → Open Anyway).

**Settings → Sync → Use a WebDAV server…**: the encrypted data file can now also live on your own server (Nextcloud, ownCloud, a NAS, anything that speaks WebDAV), not only in a synced folder.

- **Connection:** https only, and the password is kept in the Keychain. The app checks that the file hasn't changed in the meantime before it writes, so devices don't overwrite each other.
- **Quantum safety:** the file is encrypted before it leaves your Mac, quantum-safe (256-bit symmetric). The connection itself uses quantum-safe TLS on macOS 26 when your server supports it too.
- **Test Connection** checks the address and your sign-in, and tells you whether the file is already there (open it) or not (create it).
- **Stop Syncing** also removes the WebDAV password from this Mac.

Not financial advice.
