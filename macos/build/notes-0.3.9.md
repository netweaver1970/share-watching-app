Share Watching for macOS 0.3.9 (SwiftUI, macOS 14+, universal: Apple silicon and Intel).

**Download** `ShareWatching-macOS-0.3.9.zip`, unzip, and move *Share Watching* to Applications (replacing the older version; your data stays). The app is signed but not notarized: the first time, right-click it and choose **Open** (or System Settings → Privacy & Security → Open Anyway).

**Settings → Sync**: keep your data in one encrypted file, the way KeePassXC keeps passwords.

- **Any sync service:** put the file in a folder that Google Drive, OneDrive, Proton Drive, iCloud Drive, Dropbox or Syncthing shares between your devices. The app doesn't connect to any of these services itself.
- **Encrypted with your passphrase:** ChaCha20-Poly1305 with a 256-bit key (PBKDF2-SHA256, 600,000 rounds). The service only stores something it can't read. Only symmetric encryption with 256-bit keys is used, which stays safe against quantum computers. Each device asks for the passphrase once and keeps the key in its Keychain.
- **Merged, not overwritten:** each device works on its own copy. Changes made on another device are merged in: additions, edits and deletions on either side. When the same thing was changed on two devices, this Mac's version is kept, and Settings says where.
- **When it syncs:** at launch, a few seconds after a change, when the app comes to the front, and every two minutes.
- **What is not synced:** API keys, broker sign-ins and passwords (they stay in each device's Keychain), price history (fetched again), and which chart windows are open.
- **Off unless you turn it on.** There is no way to recover a forgotten passphrase: keep it in your password manager.

Not financial advice.
