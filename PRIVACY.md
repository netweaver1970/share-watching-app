# SharesWatch privacy policy

*Last updated: 8 December 2026. Applies to the SharesWatch apps for macOS, iPhone and iPad.*

SharesWatch keeps your data on your own devices. There is no SharesWatch server, account,
analytics, advertising or tracking. Nobody behind the app receives your data.

## What the app stores, and where

- **Your data:** watchlists, transactions, plans, alerts, journal and settings. It's kept in the
  app's own folder on each device.
- **API keys and passwords:** kept in the device's Keychain.
- **Sync:** only if you turn it on. Your data is then also written to one file in a place you
  choose: a synced folder, your own WebDAV server, Google Drive or OneDrive. That file is
  encrypted on your device with a key made from your passphrase (ChaCha20-Poly1305, 256-bit key)
  before it leaves the device. The storage service can't read it, and neither can we. API keys
  are written to the file only if you turn on full sync, and then also only inside the
  encryption.

## Google Drive and OneDrive

If you sign in to Google Drive or OneDrive in the app:

- **Why:** the app uses that access only to find, read and write its own data file. The default
  is `SharesWatch/SharesWatch.swdata`, or the path you enter.
- **Other files:** it doesn't read, list, change or delete any other file. It only looks up the
  folders on the way to that path.
- **Your sign-in:** the provider's own sign-in page handles it. The app never sees your Google or
  Microsoft password. It keeps the sign-in token in the device's Keychain, and **Stop Syncing**
  removes it.
- **Who receives what:** data obtained through Google APIs goes to nobody but you, on your own
  devices. It isn't used for advertising, isn't sold, and isn't used to train AI models.
- **Google's policy:** SharesWatch's use and transfer of information received from Google APIs
  adheres to the
  [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
  including the Limited Use requirements.

## Services the app contacts for you

The app connects directly from your device to:

- the market data providers you set up, for prices and fund data;
- the European Central Bank, for exchange rates;
- the broker you connect, if any;
- the language model you choose for the advisor, if any.

Each receives only what it needs for the request, under its own privacy policy. For example, the
advisor sends the portfolio summary you ask it about.

## Removing your data

- Delete the app, or its folder, to remove the data on that device.
- Delete the data file from your cloud storage to remove the synced copy.
- To cut off the app's access, remove the sign-in on the provider's side:
  - Google: [myaccount.google.com/permissions](https://myaccount.google.com/permissions)
  - Microsoft: [account.live.com/consent/Manage](https://account.live.com/consent/Manage)

## Contact

Questions: open an issue at
[github.com/netweaver1970/share-watching-app](https://github.com/netweaver1970/share-watching-app/issues).
