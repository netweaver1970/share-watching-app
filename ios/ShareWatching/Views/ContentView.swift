// SPDX-License-Identifier: Apache-2.0
// The sidebar (a list on iPhone, a column on iPad) and the page shown beside it.
import ShareWatchingCore
import SwiftUI

enum Page: Hashable {
    case portfolio, watchlist(UUID), journal, trade, sync
}

/// An instrument to open a chart of (by Instrument.id).
struct ChartRef: Hashable {
    var id: String
}

struct ContentView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(PhoneSync.self) private var sync
    @State private var page: Page?
    @State private var path = NavigationPath()

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Section {
                    Label("Portfolio", systemImage: "chart.pie").tag(Page.portfolio)
                    ForEach(model.data.watchlists) { w in
                        Label(w.name, systemImage: "list.bullet").tag(Page.watchlist(w.id))
                    }
                    Label("Journal", systemImage: "book.closed").tag(Page.journal)
                    Label("Trade", systemImage: "arrow.left.arrow.right").tag(Page.trade)
                }
                Section {
                    Button { page = .watchlist(model.data.newWatchlist()) } label: {
                        Label("New Watchlist", systemImage: "plus")
                    }
                }
                Section {
                    HStack {
                        Label("Sync & Keys", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        SyncBadge()
                    }
                    .tag(Page.sync)
                }
            }
            .navigationTitle("SharesWatch")
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    switch page ?? .portfolio {
                    case .portfolio: PortfolioView()
                    case .watchlist(let id): WatchlistView(id: id)
                    case .journal: JournalView()
                    case .trade: TradeView()
                    case .sync: SyncView()
                    }
                }
                .navigationDestination(for: ChartRef.self) { ChartView(instrumentID: $0.id) }
            }
        }
        .onChange(of: page) { path = NavigationPath() }
        .onChange(of: model.data.watchlists.map(\.id)) { _, ids in
            // The list shown was deleted (here or on another device): back to the portfolio.
            if case .watchlist(let id)? = page, !ids.contains(id) { page = .portfolio }
        }
        .task {
            // Start on the portfolio once there is data; on the sync page until then.
            if page == nil { page = sync.isOn ? .portfolio : .sync }
            // Open orders this device placed are followed while the app runs.
            model.desk.watchOrders()
            await model.refreshQuotes()
        }
    }
}

/// A small status mark for the sidebar.
struct SyncBadge: View {
    @Environment(PhoneSync.self) private var sync
    var body: some View {
        switch sync.status {
        case .off: Text("Off").font(.caption).foregroundStyle(.secondary)
        case .syncing: ProgressView().controlSize(.small)
        case .synced: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .needsPassphrase: Image(systemName: "lock.fill").foregroundStyle(.orange)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}

/// Pull-to-refresh everywhere: sync first (other devices' changes), then prices.
struct RefreshAll: ViewModifier {
    @Environment(PhoneModel.self) private var model
    @Environment(PhoneSync.self) private var sync
    func body(content: Content) -> some View {
        content.refreshable {
            await sync.syncNow()
            await model.refreshQuotes()
        }
    }
}

extension View {
    func refreshesAll() -> some View { modifier(RefreshAll()) }

    /// A Done key above the keyboard (the number pad has no return key), and scrolling closes it.
    func keyboardDoneButton() -> some View {
        scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
    }
}

/// Price problems (no key on this device, a provider error), with the way to fix them.
struct PriceProblems: View {
    @Environment(PhoneModel.self) private var model
    var providerIDs: Set<String>
    var body: some View {
        let problems = model.quoteErrors.filter { providerIDs.contains($0.key) || $0.key == "fx" }.sorted { $0.key < $1.key }
        if !problems.isEmpty {
            Section {
                ForEach(problems, id: \.key) { p in
                    Label(p.value, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
            } footer: {
                Text("Prices show as unavailable until this is fixed; values then use what you paid.")
            }
        }
    }
}

enum Fmt {
    static func money(_ v: Double?, _ currency: String, decimals: Int = 2) -> String {
        guard let v else { return "–" }
        let sign = Currencies.symbol(currency)
        let n = v.formatted(.number.precision(.fractionLength(decimals)))
        return sign.count == 1 ? sign + " " + n : n + " " + sign
    }

    static func price(_ v: Double?) -> String {
        guard let v else { return "–" }
        let d = v >= 1_000 ? 2 : v >= 1 ? 2 : 4
        return v.formatted(.number.precision(.fractionLength(d)))
    }

    /// An amount with 2 decimals (fees in euro).
    static func amount(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(2)))
    }

    static func percent(_ v: Double?, signed: Bool = true) -> String {
        guard let v else { return "–" }
        return (signed && v > 0 ? "+" : "") + v.formatted(.number.precision(.fractionLength(2))) + "%"
    }

    static func color(_ v: Double?) -> Color {
        guard let v, v != 0 else { return .secondary }
        return v > 0 ? .green : .red
    }

    static func quantity(_ q: Double) -> String {
        q.formatted(.number.precision(.fractionLength(0...4)))
    }
}
