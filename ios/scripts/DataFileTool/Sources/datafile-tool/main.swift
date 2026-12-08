// SPDX-License-Identifier: Apache-2.0
//   SW_TEST_PASSPHRASE=… swift run datafile-tool create <file.swdata>   demo data with holdings and a journal entry
//   SW_TEST_PASSPHRASE=… swift run datafile-tool show <file.swdata>     what the file holds
//   SW_TEST_PASSPHRASE=… swift run datafile-tool note <file.swdata> "…"  adds a journal note, as another device would
//   SW_TEST_PASSPHRASE=… swift run datafile-tool keyed <file.swdata>     adds an EODHD watchlist (a provider that needs a key)
// Keys are kept in memory only: nothing is written to this Mac's Keychain.
import Foundation
import ShareWatchingCore

final class MemoryStore: SecretStore, @unchecked Sendable {
    var values: [String: String] = [:]
    func get(account: String) -> String? { values[account] }
    func set(_ value: String?, account: String) -> Bool { values[account] = value; return true }
}

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else { fail("usage: datafile-tool create|show|note <file.swdata> [text]") }
let cmd = args[0], path = args[1]
guard let pass = ProcessInfo.processInfo.environment["SW_TEST_PASSPHRASE"], !pass.isEmpty else { fail("set SW_TEST_PASSPHRASE") }
let url = URL(fileURLWithPath: path)

switch cmd {
case "create":
    var data = AppData.initial
    let items = data.watchlists[0].items.map(\.instrument)
    let day: TimeInterval = 86_400
    data.transactions = [
        Trade(date: .now - 400 * day, kind: .deposit, instrument: .cash("EUR"), quantity: 1, price: 20_000),
        Trade(date: .now - 380 * day, kind: .buy, instrument: items[0], quantity: 25, price: 150, fees: 3),
        Trade(date: .now - 200 * day, kind: .buy, instrument: items[3], quantity: 60, price: 100, fees: 3),
    ]
    data.journal = [JournalEntry(date: .now - 200 * day, kind: .buy, instrument: items[3], price: 100,
                                 why: "Written on the Mac: a broad fund as the core.", reviewDate: .now - day)]
    let state = FileManager.default.temporaryDirectory.appendingPathComponent("datafile-tool-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: state) }
    let sync = DataFileSync(transport: FolderTransport(url: url), keys: DataFileKeyStore(secrets: MemoryStore()), folder: state)
    try await sync.create(from: try JSONEncoder.app.encode(data), passphrase: pass)
    print("created \(url.lastPathComponent): \(data.watchlists[0].items.count) watchlist items, \(data.transactions.count) transactions, \(data.journal.count) journal entry")
case "show":
    let file = try Data(contentsOf: url)
    let header = try EncryptedDataFile.header(of: file)
    let plain = try EncryptedDataFile.open(file, key: EncryptedDataFile.key(passphrase: pass, header: header))
    let data = try JSONDecoder.app.decode(AppData.self, from: plain)
    print("file \(header.fileID): \(data.watchlists.map(\.items.count).reduce(0, +)) watchlist items, \(data.transactions.count) transactions, \(data.journal.count) journal entries")
    for e in data.journal {
        print("- \(e.date.formatted(date: .abbreviated, time: .shortened)) \(e.kind.rawValue) \(e.symbol.isEmpty ? "(general)" : e.symbol) price \(e.price.map { "\($0)" } ?? "-"): \(e.why)")
    }
case "note", "keyed":
    // Changed in place with the same key, as another device's sync would write it.
    let file = try Data(contentsOf: url)
    let header = try EncryptedDataFile.header(of: file)
    let key = EncryptedDataFile.key(passphrase: pass, header: header)
    var data = try JSONDecoder.app.decode(AppData.self, from: try EncryptedDataFile.open(file, key: key))
    if cmd == "note" {
        guard args.count == 3 else { fail("note needs the text") }
        data.journal.insert(JournalEntry(kind: .note, instrument: nil, price: nil, why: args[2]), at: 0)
    } else {
        let eod = ProviderConfiguration(id: "eodhd-test", kind: ProviderRegistry.eodhd, name: "EODHD")
        data.providers.removeAll { $0.id == eod.id }
        data.providers.append(eod)
        data.watchlists.append(Watchlist(name: "Europe", items: [
            WatchItem(instrument: Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World", exchange: "XETRA",
                                             currency: "EUR", type: "ETF", providerID: eod.id)),
        ]))
    }
    try EncryptedDataFile.seal(try JSONEncoder.app.encode(data), header: header, key: key).write(to: url, options: .atomic)
    print("changed: \(data.journal.count) journal entries, \(data.watchlists.count) watchlists")
default:
    fail("unknown command \(cmd)")
}
