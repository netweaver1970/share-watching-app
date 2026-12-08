// SPDX-License-Identifier: Apache-2.0
// Price chart with overlays and sub-panes (volume, RSI, MACD), built on Swift Charts.
// The x axis is the bar index, so nights, weekends and holidays leave no gaps.
import AppKit
import Charts
import ShareWatchingCore
import SwiftUI

struct Computed {
    var bars: [Bar] = []
    /// What indicators and triggers run on: the raw bars, or the bricks/lines of Renko and Kagi
    /// (they have no time axis, so lines computed on time bars would not line up).
    var base: [Bar] = []
    /// Kagi: thick (yang) segments.
    var yang: [Bool] = []
    /// Renko: the box size used.
    var box: Double?
    var outputs: [IndicatorOutput] = []
    /// Every indicator, hidden ones too: triggers may use them.
    var allOutputs: [UUID: IndicatorOutput] = [:]
    var triggers: [TriggerResult] = []
    var fills: [FillData] = []

    /// A fill's two series; `pane` is the indicator whose pane it belongs in (nil = price chart).
    struct FillData: Identifiable {
        var spec: IndicatorSpec
        var a: [Double?], b: [Double?]
        var pane: UUID?
        var id: UUID { spec.id }
    }

    init() {}

    /// - external: the bars of the market indexes on the chart, by key.
    init(raw: [Bar], settings s: ChartSettings, external: [String: [Bar]] = [:]) {
        switch s.style {
        case .heikinAshi:
            bars = BarAggregator.heikinAshi(raw); base = raw
        case .renko:
            let r = BarAggregator.renko(raw, box: s.renkoBox ?? 0)
            bars = r.bricks; base = r.bricks; box = r.box
        case .kagi:
            let k = BarAggregator.kagi(raw, percent: s.kagiPercent ?? 4)
            bars = k.lines; base = k.lines; yang = k.yang
        default:
            bars = raw; base = raw
        }
        let all = s.specs.map { IndicatorEngine.compute($0, bars: base, intraday: s.interval.isIntraday && !s.style.timeless, external: external) }
        allOutputs = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        outputs = all.filter(\.spec.visible)
        triggers = s.triggerRules.filter(\.enabled).map { TriggerEngine.evaluate($0, bars: base, outputs: allOutputs) }
        let specs = s.specs
        fills = outputs.compactMap { o in
            guard o.spec.kind == .fill, let f = o.spec.fill else { return nil }
            func paneOf(_ x: TriggerOperand) -> UUID?? {
                guard case .line(let id, _) = x else { return .some(nil) }  // price or value: any pane
                guard let sp = specs.first(where: { $0.id == id }) else { return nil }
                return .some(sp.kind.overlay ? nil : sp.id)
            }
            guard let pa = paneOf(f.a), let pb = paneOf(f.b) else { return nil }
            // Both ends must share a pane; a value goes with either.
            let pane: UUID?
            switch (f.a, f.b) {
            case (.value, _): pane = pb
            case (_, .value): pane = pa
            default:
                guard pa == pb else { return nil }
                pane = pa
            }
            return FillData(spec: o.spec, a: TriggerEngine.values(f.a, bars: base, outputs: allOutputs),
                            b: TriggerEngine.values(f.b, bars: base, outputs: allOutputs), pane: pane)
        }
    }

    var overlays: [IndicatorOutput] { outputs.filter { $0.spec.kind.overlay } }
    var panes: [IndicatorOutput] { outputs.filter { !$0.spec.kind.overlay } }
}

extension Color {
    /// "#RRGGBB"; `shade` > 0 turns the hue for a spec's second line.
    init(hex: String, shade: Int = 0) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        let c = NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                        blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        guard shade > 0 else { self.init(nsColor: c); return }
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.usingColorSpace(.sRGB)?.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        self.init(hue: (h + 0.12 * Double(shade) + 0.05).truncatingRemainder(dividingBy: 1), saturation: max(sat, 0.6), brightness: max(b, 0.75))
    }

    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

struct ChartScreen: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument

    @State private var raw: [Bar] = []
    @State private var computed = Computed()
    /// The market indexes on the chart: their bars, where they came from, and why one has none.
    @State private var indexBars: [String: [Bar]] = [:]
    @State private var indexSources: [String: String] = [:]
    @State private var indexNotes: [String: String] = [:]
    /// The general setup and this symbol's own setup as they were before the latest change:
    /// what an undo puts back (both, so turning Own Setup off and undoing restores it exactly).
    @State private var undoBase: UndoBase?
    @State private var loading = false
    @State private var error: String?
    @State private var hover: Int?
    @AppStorage("showContext") private var showContext = false
    @AppStorage("inspectorTab") private var inspectorTab = "context"
    @State private var scrollX = 0
    @State private var visible = 150
    @State private var zoomBase: Int?
    /// Back and forward through the places the chart showed (interval, style, dates).
    @State private var history = ChartHistory()
    /// The dates to show once the bars of a new interval or style are in.
    @State private var pendingRange: DateInterval?
    /// A past decline picked in Context: drawn as a band (peak → trough → recovery).
    @State private var focusDecline: Drawdown?
    @State private var paneWidth: CGFloat = 800
    @State private var priceHeight: CGFloat = 400
    /// Drawing being placed: the tool and the points clicked so far.
    var drawTool: DrawTool? {
        get { model.drawTool }
        nonmutating set { model.drawTool = newValue }
    }
    var pending: [DrawingAnchor] {
        get { model.drawPending }
        nonmutating set { model.drawPending = newValue }
    }
    @State var hoverPrice: Double?

    /// Swift Charts only draws fixed-width marks on a numeric axis, so bar width follows the zoom.
    var barWidth: CGFloat { max(1, (paneWidth - 60) / CGFloat(visible + 2) * 0.72) }

    /// The chart as shown: an intraday interval the plan lacks shows daily bars (the saved
    /// interval is kept, so it comes back when the plan allows it).
    private var settings: ChartSettings {
        var s = model.chart(for: instrument.id)
        s.interval = model.usableInterval(s.interval, for: instrument)
        return s
    }
    private var intervalLocked: Bool { model.chart(for: instrument.id).interval != settings.interval }
    private var chart: Binding<ChartSettings> { model.chartBinding(instrument.id) }
    @Environment(\.undoManager) private var undoManager
    @State private var savingSetup = false
    @State private var setupName = ""
    @State private var renamingSetup: NamedChartSetup?
    @State private var deletingSetup: NamedChartSetup?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            if let tool = drawTool {
                HStack {
                    Image(systemName: tool.systemImage)
                    Text("\(tool.rawValue): click \(tool.points - pending.count == 1 ? (tool.points == 1 ? "a point" : "the second point") : "the first point") on the price chart.")
                    Spacer()
                    Button("Cancel") { cancelDrawing() }.keyboardShortcut(.cancelAction)
                }
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.12))
            }
            if intervalLocked, let note = model.intradayLockNote(instrument) {
                HStack {
                    Image(systemName: "lock.fill")
                    Text("Showing daily bars. \(note)")
                    Spacer()
                }
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 5)
                .background(Color.orange.opacity(0.12))
            }
            Divider()
            if let error {
                ContentUnavailableView("No data", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if computed.bars.isEmpty {
                if loading { ProgressView("Loading \(instrument.symbol)…").frame(maxHeight: .infinity) }
                else { ContentUnavailableView("No bars", systemImage: "chart.xyaxis.line") }
            } else {
                panes
                    .gesture(MagnifyGesture()
                        .onChanged { v in
                            let base = zoomBase ?? visible
                            zoomBase = base
                            setVisible(Int(Double(base) / v.magnification))
                        }
                        .onEnded { _ in zoomBase = nil })
            }
        }
        .inspector(isPresented: $showContext) {
            VStack(spacing: 0) {
                Picker("", selection: $inspectorTab) {
                    Text("Context").tag("context")
                    Text("Indicators").tag("indicators")
                    Text("Triggers").tag("triggers")
                    Text("Drawings").tag("drawings")
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.top, 10)
                if inspectorTab == "indicators" {
                    IndicatorBuilder(chart: chart, instrument: instrument)
                } else if inspectorTab == "drawings" {
                    DrawingList(instrument: instrument)
                } else if inspectorTab == "triggers" {
                    TriggerBuilder(instrument: instrument, chart: chart, bars: computed.base, outputs: computed.allOutputs, interval: settings.interval)
                } else {
                    ContextPanel(instrument: instrument, onDecline: { focus($0) })
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 320, max: 440)
        }
        .toolbar { toolbar }
        .task(id: LoadKey(instrument: instrument.id, interval: settings.interval)) { await load() }
        .task(id: IndexKey(instrument: instrument.id, interval: settings.interval, keys: indexKeys)) { await loadIndexes() }
        .onChange(of: settings) { old, new in
            computed = Computed(raw: raw, settings: new, external: indexBars)
            registerUndo(old, new)
            undoBase = UndoBase(model.data, instrument.id)
            // Renko and Kagi have far fewer bars than time charts: show the latest ones again.
            if old.style.timeless != new.style.timeless || old.renkoBox != new.renkoBox || old.kagiPercent != new.kagiPercent {
                let n = computed.bars.count
                visible = new.style.timeless ? max(n, 20) : min(150, max(n, 20))
                scrollX = max(0, n - visible)
            }
            if old.interval == new.interval, let r = pendingRange {
                pendingRange = nil
                showDates(r)
            }
        }
        .onChange(of: instrument.id, initial: true) {
            undoBase = UndoBase(model.data, instrument.id)
            history = ChartHistory()
            pendingRange = nil
            focusDecline = nil
        }
        .onChange(of: DrawingState(drawings: drawings, layers: model.data.drawingLayers[instrument.id])) { old, new in
            guard old != new, let um = undoManager else { return }
            let id = instrument.id
            // Drawings and layers together: undoing a layer removal brings back the layer too.
            um.registerUndo(withTarget: model) { m in
                m.data.drawings[id] = old.drawings.isEmpty ? nil : old.drawings
                m.data.drawingLayers[id] = old.layers
            }
            um.setActionName("Drawing")
        }
        .modifier(SetupDialogs(saving: $savingSetup, name: $setupName, settings: settings,
                               renaming: $renamingSetup, deleting: $deletingSetup))
        .navigationTitle(instrument.symbol)
        .navigationSubtitle(instrument.name)
    }

    struct LoadKey: Equatable { var instrument: String; var interval: BarInterval }
    struct IndexKey: Equatable { var instrument: String; var interval: BarInterval; var keys: [String] }

    var indexKeys: [String] { Array(Set(settings.specs.filter { $0.kind == .marketIndex }.compactMap(\.index))).sorted() }

    /// Loads the bars of the market indexes on the chart (again when one is added, or the
    /// instrument or interval changes; the bar cache keeps what was loaded before).
    func loadIndexes() async {
        var bars: [String: [Bar]] = [:], sources: [String: String] = [:], notes: [String: String] = [:]
        for k in indexKeys {
            do {
                let r = try await model.indexBars(k, interval: settings.interval, for: instrument)
                bars[k] = r.bars
                sources[k] = r.source
            } catch is CancellationError {
                return
            } catch {
                notes[k] = error.localizedDescription
            }
        }
        indexBars = bars
        indexSources = sources
        indexNotes = notes
        computed = Computed(raw: raw, settings: settings, external: bars)
    }

    /// The overlays as drawn: a market index starts at the price of the first bar on screen.
    var shownOverlays: [IndicatorOutput] {
        let closes = computed.bars.map(\.close)
        return computed.overlays.map { o in
            guard o.spec.kind == .marketIndex else { return o }
            var c = o
            c.lines = o.lines.map { l in
                var r = l
                r.values = IndexAlign.rebased(l.values, closes: closes, from: domainRange.lowerBound)
                return r
            }
            return c
        }
    }

    func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let b = try await model.bars(for: instrument, interval: settings.interval)
            raw = b
            computed = Computed(raw: b, settings: settings, external: indexBars)
            if let r = pendingRange {
                pendingRange = nil
                showDates(r)
            } else {
                scrollX = max(0, b.count - visible)
            }
            model.recordTriggers(computed.triggers, bars: computed.base, settings: settings, instrument: instrument)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            raw = []
            computed = Computed()
        }
    }

    enum ChartRange: String, CaseIterable, Identifiable {
        case m3 = "3 months", m6 = "6 months", y1 = "1 year", y3 = "3 years", y5 = "5 years", max = "All history"
        var id: String { rawValue }
        var seconds: TimeInterval? {
            switch self {
            case .m3: 91 * 86_400
            case .m6: 182 * 86_400
            case .y1: 365 * 86_400
            case .y3: 3 * 365 * 86_400
            case .y5: 5 * 365 * 86_400
            case .max: nil
            }
        }
    }

    /// Shows the bars that fall in the range, ending at the latest bar.
    func show(_ r: ChartRange) {
        let bars = computed.bars
        guard let last = bars.last else { return }
        let n: Int
        if let s = r.seconds {
            let from = last.time.addingTimeInterval(-s)
            n = bars.count - (bars.firstIndex { $0.time >= from } ?? 0)
        } else {
            n = bars.count
        }
        visible = min(max(n, 20), max(bars.count, 20))
        scrollX = max(0, bars.count - visible)
    }

    // MARK: navigation

    /// Where the chart is looking now.
    var place: ChartPlace? {
        let bars = computed.bars, r = domainRange
        guard !bars.isEmpty, !r.isEmpty, !settings.style.timeless else { return nil }
        return ChartPlace(interval: settings.interval, style: settings.style, from: bars[r.lowerBound].time, to: bars[r.upperBound - 1].time)
    }

    /// Does `change` as a new step that Back undoes.
    func navigate(_ change: () -> Void) {
        if let p = place { history.leave(p) }
        change()
    }

    func go(_ p: ChartPlace) {
        let r = DateInterval(start: p.from, end: max(p.from, p.to))
        if p.interval != settings.interval || p.style != settings.style {
            pendingRange = r
            if p.style != settings.style { chart.wrappedValue.style = p.style }
            if p.interval != settings.interval { chart.wrappedValue.interval = p.interval }
        } else {
            showDates(r)
        }
    }

    func goBack() { if let to = history.goBack(from: place) { go(to) } }
    func goForward() { if let to = history.goForward(from: place) { go(to) } }

    func describe(_ p: ChartPlace?) -> String {
        guard let p else { return "" }
        let f: Date.FormatStyle = p.interval.isIntraday ? .dateTime.day().month(.abbreviated).hour().minute() : .dateTime.day().month(.abbreviated).year()
        return "\(p.interval.rawValue), \(p.from.formatted(f)) – \(p.to.formatted(f))"
    }

    /// Shows the bars between two dates.
    func showDates(_ r: DateInterval) {
        guard let w = ChartFocus.window(computed.bars.map(\.time), from: r.start, to: r.end) else { return }
        visible = w.visible
        scrollX = w.scroll
    }

    /// A past decline: the finest interval that holds it, zoomed to the drop and the recovery.
    func focus(_ d: Drawdown) {
        let period = ChartFocus.padded(d.peakDate, d.recoveryDate ?? computed.bars.last?.time ?? .now)
        let locked = model.lockedIntervals(for: instrument)
        let available = model.supportedIntervals(for: instrument).filter { !locked.contains($0) }
        guard let iv = ChartFocus.interval(for: period, now: .now, available: available) else { return }
        navigate {
            focusDecline = d
            let style = settings.style.timeless ? ChartStyle.candles : settings.style
            if iv != settings.interval || style != settings.style {
                pendingRange = period
                if style != settings.style { chart.wrappedValue.style = style }
                if iv != settings.interval { chart.wrappedValue.interval = iv }
            } else {
                showDates(period)
            }
        }
    }

    func setVisible(_ n: Int) {
        let count = computed.bars.count
        let right = scrollX + visible
        visible = min(max(n, 20), max(count, 20))
        scrollX = max(0, min(right - visible, count - visible))
    }

    // MARK: header

    @ViewBuilder var header: some View {
        let q = model.quotes[instrument.id]
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(instrument.symbol).font(.title2.bold()).lineLimit(1).fixedSize()
            if let q {
                Text(Fmt.price(q.price)).font(.title2).monospacedDigit()
                if let c = q.change, let p = q.changePercent {
                    Text("\(c >= 0 ? "+" : "")\(Fmt.price(c))  \(Fmt.percent(p))")
                        .foregroundStyle(Fmt.color(c)).monospacedDigit().lineLimit(1).fixedSize()
                }
                if q.delayed { Text("delayed").font(.caption).foregroundStyle(.secondary) }
                if let f = model.fxFactor(instrument.currency), f != 1 {
                    Text("≈ \(model.baseSign) \(Fmt.price(q.price * f))").foregroundStyle(.secondary).monospacedDigit()
                        .help("\(instrument.currency) converted at the ECB reference rate")
                }
            }
            Spacer()
            if let i = hover ?? (computed.bars.isEmpty ? nil : computed.bars.count - 1), computed.bars.indices.contains(i) {
                let b = computed.bars[i]
                OHLCBlock(bar: b, date: dateLabel(b.time), last: hover == nil)
            }
            // Where the chart's prices come from: the instrument's price route, else its own provider.
            let source = model.priceSource(instrument).providerID
            Text(model.config(source)?.name ?? source)
                .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    // MARK: toolbar

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .navigation) {
            ControlGroup {
                Button { goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(history.back.isEmpty)
                    .keyboardShortcut("[", modifiers: .command)
                    .help(history.back.last.map { "Back to " + describe($0) + " (⌘[)" } ?? "Back (⌘[): goes to the interval, style and dates shown before")
                Button { goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(history.forward.isEmpty)
                    .keyboardShortcut("]", modifiers: .command)
                    .help(history.forward.last.map { "Forward to " + describe($0) + " (⌘])" } ?? "Forward (⌘])")
            }
        }
        ToolbarItemGroup {
            let locked = model.lockedIntervals(for: instrument)
            let shown = Set(model.supportedIntervals(for: instrument)).union(locked)
            Picker("Interval", selection: Binding(get: { settings.interval },
                                                  set: { iv in
                                                      guard !locked.contains(iv), iv != settings.interval else { return }
                                                      // The same dates in the new interval (the latest bars on Renko and Kagi).
                                                      navigate { pendingRange = place.map { DateInterval(start: $0.from, end: $0.to) } }
                                                      chart.wrappedValue.interval = iv
                                                  })) {
                ForEach(BarInterval.allCases.filter { shown.contains($0) }) { iv in
                    if locked.contains(iv) {
                        Label(iv.rawValue, systemImage: "lock.fill").labelStyle(.titleAndIcon).tag(iv).disabled(true)
                    } else {
                        Text(iv.rawValue).tag(iv)
                    }
                }
            }
            .pickerStyle(.segmented)
            .help(locked.isEmpty ? "Intervals the provider does not serve are built from finer bars"
                  : (model.intradayLockNote(instrument) ?? "") + " Intraday intervals are greyed out.")

            Picker("Style", selection: Binding(get: { settings.style }, set: { st in
                guard st != settings.style else { return }
                navigate { chart.wrappedValue.style = st }
            })) {
                ForEach(ChartStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            .frame(width: 130)
            if settings.style == .renko {
                TextField("Box", value: Binding(get: { settings.renkoBox.flatMap { $0 > 0 ? $0 : nil } },
                                                set: { chart.wrappedValue.renkoBox = $0 }),
                          format: .number, prompt: Text(computed.box.map { "ATR \(Fmt.price($0))" } ?? "ATR"))
                    .frame(width: 90)
                    .help("Brick size in price. Empty: the 14-bar average true range")
            } else if settings.style == .kagi {
                TextField("Reversal %", value: chart.kagiPercent,
                          format: .number, prompt: Text("4 %"))
                    .frame(width: 70)
                    .help("The line turns when the close moves back this many percent from its extreme")
            }

            Menu {
                Toggle("Volume", isOn: chart.showVolume)
                Divider()
                ForEach(chart.wrappedValue.specs) { spec in Toggle(spec.label, isOn: chart.specs.element(spec.id, fallback: spec).visible) }
                Divider()
                Menu("Add") {
                    ForEach(IndicatorKind.allCases) { k in
                        Button(k.rawValue) {
                            chart.wrappedValue.specs.append(IndicatorSpec(kind: k))
                            inspectorTab = "indicators"
                            showContext = true
                        }
                    }
                }
                Button("Edit Indicators…") { inspectorTab = "indicators"; showContext = true }
                Button("Triggers…") { inspectorTab = "triggers"; showContext = true }
                Divider()
                Toggle("Own Setup for \(instrument.symbol)", isOn: Binding(get: { model.hasOwnSetup(instrument.id) },
                                                                          set: { model.setOwnSetup($0, for: instrument.id) }))
                    .help("Keep separate indicators, triggers and style for this symbol")
                Menu("Apply Setup") {
                    if model.data.chartSetups.isEmpty { Text("No saved setups yet") }
                    if model.hasOwnSetup(instrument.id) {
                        ForEach(model.data.chartSetups) { s in Button(s.name) { model.apply(s, to: instrument.id) } }
                    } else if !model.data.chartSetups.isEmpty {
                        // Without its own setup the symbol shows the general chart: say which one changes.
                        Section("To \(instrument.symbol) only (its own setup)") {
                            ForEach(model.data.chartSetups) { s in Button(s.name) { model.apply(s, to: instrument.id, ownSetup: true) } }
                        }
                        Section("To the general chart (every symbol without its own)") {
                            ForEach(model.data.chartSetups) { s in Button(s.name) { model.apply(s, to: instrument.id) } }
                        }
                    }
                    if !model.data.chartSetups.isEmpty {
                        Divider()
                        Menu("Rename Setup") {
                            ForEach(model.data.chartSetups) { s in Button(s.name) { renamingSetup = s } }
                        }
                        Menu("Delete Setup") {
                            ForEach(model.data.chartSetups) { s in Button(s.name, role: .destructive) { deletingSetup = s } }
                        }
                    }
                }
                Button("Save Setup As…") { setupName = ""; savingSetup = true }
            } label: { Label("Indicators", systemImage: "waveform.path.ecg") }

            Menu {
                ForEach(DrawTool.allCases) { t in
                    Button { drawTool = t; pending = [] } label: { Label(t.rawValue, systemImage: t.systemImage) }
                }
                Divider()
                Button("Drawings…") { inspectorTab = "drawings"; showContext = true }
                Button("Remove All Drawings on \(instrument.symbol)", role: .destructive) {
                    let left = DrawingLayers.removeAll(drawings, layers: drawingLayers)
                    model.data.drawings[instrument.id] = left.isEmpty ? nil : left
                }
                .disabled(drawings.allSatisfy { DrawingLayers.isLocked($0, in: drawingLayers) })
            } label: { Label("Draw", systemImage: "pencil.and.ruler") }
                .help("Trend lines, levels, rectangles and Fibonacci retracements, kept per symbol")

            Menu {
                ForEach(ChartRange.allCases) { r in Button(r.rawValue) { navigate { show(r) } } }
            } label: { Label("Range", systemImage: "calendar") }
                .help("Show the last 3 months … all history")

            Button { navigate { setVisible(visible * 2 / 3) } } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
            Button { navigate { setVisible(visible * 3 / 2) } } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
            Button { Task { await load() } } label: { Label("Reload", systemImage: "arrow.clockwise") }
            Button { model.costSheetFor = instrument } label: { Label("Order costs", systemImage: "eurosign.circle") }
                .help("What buying or selling this costs at each broker, with taxes")
            Button {
                let p = model.quotes[instrument.id]?.price ?? computed.bars.last?.close ?? 0
                model.editingAlert = AlertRule(instrument: instrument, condition: .priceBelow((p * 0.95).cents))
            } label: { Label("Add alert", systemImage: "bell.badge") }
                .help("Get a notification when a price or indicator condition is met")
            Button { inspectorTab = "context"; showContext.toggle() } label: { Label("Context", systemImage: "sidebar.right") }
                .help("52-week range, 200-day average and past drawdowns")
        }
    }

    // MARK: panes

    var domainRange: Range<Int> {
        let lo = max(0, min(scrollX, computed.bars.count - 1))
        return lo..<min(computed.bars.count, lo + visible)
    }

    @ViewBuilder var panes: some View {
        VStack(spacing: 0) {
            priceChart.frame(maxHeight: .infinity).layoutPriority(3)
            if settings.showVolume, computed.bars.contains(where: { $0.volume != nil }) {
                volumeChart.frame(height: 80)
            }
            ForEach(computed.panes) { o in indicatorPane(o).frame(height: 110) }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .background(ScrollWheelMonitor { dx, dy in
            // Horizontal scroll pans; vertical scroll zooms.
            let count = computed.bars.count
            if abs(dx) >= abs(dy) {
                let step = Int((-dx / 3).rounded())
                if step != 0 { scrollX = max(0, min(scrollX + step, count - visible)) }
            } else if abs(dy) > 0.5 {
                setVisible(Int(Double(visible) * (dy > 0 ? 0.92 : 1.08)))
            }
        })
    }

    var priceDomain: ClosedRange<Double> {
        let r = domainRange
        var lo = Double.infinity, hi = -Double.infinity
        let overlays = shownOverlays
        for i in r {
            let b = computed.bars[i]
            lo = min(lo, b.low); hi = max(hi, b.high)
            for o in overlays {
                for l in o.lines where l.values.indices.contains(i) {
                    if let v = l.values[i] { lo = min(lo, v); hi = max(hi, v) }
                }
            }
        }
        guard lo.isFinite, hi.isFinite else { return 0...1 }
        let pad = max((hi - lo) * 0.05, hi * 0.001)
        return (lo - pad)...(hi + pad)
    }

    var priceChart: some View {
        let bars = computed.bars
        let style = settings.style
        return Chart {
            ForEach(Array(domainRangeExtended), id: \.self) { i in
                barMarks(i)
            }
            if let d = focusDecline { declineBands(d) }
            ForEach(computed.triggers.filter(\.rule.background), id: \.rule.id) { t in triggerBands(t) }
            ForEach(computed.fills.filter { $0.pane == nil }) { f in fillMarks(f) }
            ForEach(computed.overlays.filter { $0.spec.kind == .volumeProfile }) { o in volumeProfile(o.spec) }
            ForEach(shownOverlays) { o in indicatorLines(o) }
            ForEach(computed.triggers, id: \.rule.id) { t in triggerMarkers(t) }
            ForEach(DrawingLayers.rendered(drawings, layers: drawingLayers).map(\.drawing)) { d in drawingMarks(d, preview: false) }
            if let p = previewDrawing { drawingMarks(p, preview: true) }
            if let h = hover { RuleMark(x: .value("Bar", h)).foregroundStyle(.secondary.opacity(0.5)) }
            if let last = bars.last {
                RuleMark(y: .value("Last", last.close))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartYScale(domain: priceDomain)
        .chartPlotStyle { $0.clipped() }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { priceHeight = $0 }
        .overlay(alignment: .topLeading) { legend(computed.overlays) }
        .modifier(SharedX(model: self, drawing: true))
    }

    /// The bar at or after a date (the last one when it is later than all).
    func barIndex(_ d: Date) -> Int? {
        let bars = computed.bars
        guard !bars.isEmpty else { return nil }
        return bars.firstIndex { $0.time >= d } ?? bars.count - 1
    }

    /// The picked decline: red from the peak to the trough, green from there to the recovery.
    @ChartContentBuilder
    func declineBands(_ d: Drawdown) -> some ChartContent {
        if let a = barIndex(d.peakDate), let b = barIndex(d.troughDate) {
            RectangleMark(xStart: .value("Bar", Double(a) - 0.5), xEnd: .value("Bar", Double(b) + 0.5))
                .foregroundStyle(Color.red.opacity(0.08))
            if let c = d.recoveryDate.flatMap(barIndex), c > b {
                RectangleMark(xStart: .value("Bar", Double(b) + 0.5), xEnd: .value("Bar", Double(c) + 0.5))
                    .foregroundStyle(Color.green.opacity(0.08))
            }
        }
    }

    @ChartContentBuilder
    func barMarks(_ i: Int) -> some ChartContent {
        let b = computed.bars[i]
        let up = b.close >= b.open
        switch settings.style {
        case .candles, .heikinAshi, .ohlc, .volumeCandles:
            styleMarks0(i, b, up)
        case .hollow:
            styleMarks1(i, b, up)
        case .renko:
            styleMarks2(i, b, up)
        case .kagi:
            styleMarks3(i, b, up)
        case .stepLine:
            styleMarks4(i, b, up)
        case .line:
            styleMarks5(i, b, up)
        case .area:
            styleMarks6(i, b, up)
        }
    }

    @ChartContentBuilder
    func styleMarks0(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        RuleMark(x: .value("Bar", i), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
            .foregroundStyle(up ? Color.green : Color.red).lineStyle(StrokeStyle(lineWidth: 1))
        RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close),
                      width: .fixed(style == .ohlc ? max(1, barWidth * 0.3) : style == .volumeCandles ? volumeWidth(b) : barWidth))
            .foregroundStyle(up ? Color.green : Color.red)
    }
    @ChartContentBuilder
    func styleMarks1(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        // Colour: close against the previous close. Hollow: the close is above the open.
        let color = i > 0 && b.close < bars[i - 1].close ? Color.red : Color.green
        RuleMark(x: .value("Bar", i), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
            .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1))
        RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close), width: .fixed(barWidth))
            .foregroundStyle(color)
        if b.close > b.open, barWidth > 3 {
            let inset = (priceDomain.upperBound - priceDomain.lowerBound) / Double(max(priceHeight, 1)) * 1.2
            if b.close - b.open > 2 * inset {
                RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open + inset), yEnd: .value("Close", b.close - inset),
                              width: .fixed(barWidth - 2.4))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            }
        }
    }
    @ChartContentBuilder
    func styleMarks2(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close),
                      width: .fixed(max(1, barWidth / 0.72 * 0.9)))
            .foregroundStyle(up ? Color.green : Color.red)
    }
    @ChartContentBuilder
    func styleMarks3(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        let thick = computed.yang.indices.contains(i) && computed.yang[i]
        RuleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close))
            .foregroundStyle(thick ? Color.green : Color.red).lineStyle(StrokeStyle(lineWidth: thick ? 3 : 1.2))
        if i > 0 {
            let prevThick = computed.yang.indices.contains(i - 1) && computed.yang[i - 1]
            RuleMark(xStart: .value("Bar", i - 1), xEnd: .value("Bar", i), y: .value("Turn", b.open))
                .foregroundStyle(prevThick ? Color.green : Color.red).lineStyle(StrokeStyle(lineWidth: prevThick ? 3 : 1.2))
        }
    }
    @ChartContentBuilder
    func styleMarks4(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
            .foregroundStyle(Color.accentColor).interpolationMethod(.stepEnd)
    }
    @ChartContentBuilder
    func styleMarks5(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
            .foregroundStyle(Color.accentColor)
    }
    @ChartContentBuilder
    func styleMarks6(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let bars = computed.bars
        let style = settings.style
        AreaMark(x: .value("Bar", i), yStart: .value("Min", priceDomain.lowerBound), yEnd: .value("Close", b.close))
            .foregroundStyle(LinearGradient(colors: [.accentColor.opacity(0.35), .accentColor.opacity(0.02)],
                                            startPoint: .top, endPoint: .bottom))
        LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
            .foregroundStyle(Color.accentColor)
    }

    /// Volume candles: the body is as wide as the bar's volume against the largest in view.
    func volumeWidth(_ b: Bar) -> CGFloat {
        let maxV = domainRange.compactMap { computed.bars[$0].volume }.max() ?? 0
        guard let v = b.volume, maxV > 0 else { return barWidth * 0.5 }
        return max(1, barWidth * (0.15 + 0.85 * CGFloat(v / maxV)))
    }

    /// One bar of margin either side so marks at the edges are not clipped mid-way.
    var domainRangeExtended: Range<Int> {
        let r = domainRange
        return max(0, r.lowerBound - 2)..<min(computed.bars.count, r.upperBound + 2)
    }

    @ChartContentBuilder
    func overlay(_ values: [Double?], _ series: String, _ color: Color, width: Double = 1.3, dashed: Bool = false) -> some ChartContent {
        ForEach(Array(domainRangeExtended.filter { values.indices.contains($0) && values[$0] != nil }), id: \.self) { i in
            LineMark(x: .value("Bar", i), y: .value("Value", values[i]!), series: .value("S", series))
                .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: width, dash: dashed ? [4, 3] : []))
        }
    }

    @ChartContentBuilder
    func indicatorLines(_ o: IndicatorOutput) -> some ChartContent {
        ForEach(Array(o.lines.enumerated()), id: \.offset) { k, l in
            let color = Color(hex: o.spec.color, shade: l.shade)
            switch l.style {
            case .histogram:
                ForEach(Array(domainRangeExtended.filter { l.values.indices.contains($0) && l.values[$0] != nil }), id: \.self) { i in
                    RectangleMark(x: .value("Bar", i), yStart: .value("Zero", 0.0), yEnd: .value("Value", l.values[i]!), width: .fixed(barWidth * 0.85))
                        .foregroundStyle((l.values[i]! >= 0 ? Color.green : Color.red).opacity(0.45))
                }
            case .faint:
                overlay(l.values, "\(o.id)-\(k)", color.opacity(0.6), width: o.spec.lineWidth, dashed: true)
            case .line:
                overlay(l.values, "\(o.id)-\(k)", color, width: o.spec.lineWidth)
            case .marker:
                ForEach(Array(domainRangeExtended.filter { l.values.indices.contains($0) && l.values[$0] != nil }), id: \.self) { i in
                    PointMark(x: .value("Bar", i), y: .value("Value", l.values[i]!))
                        .symbol {
                            Image(systemName: k == 1 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                                .font(.system(size: 9)).foregroundStyle(k == 1 ? Color.green : Color.red)
                        }
                }
            }
        }
    }

    /// Shading between a fill's two series, per bar: one colour where A is above B, another below.
    @ChartContentBuilder
    func fillMarks(_ f: Computed.FillData) -> some ChartContent {
        let fs = f.spec.fill ?? FillSpec(a: .price(.close), b: .price(.close))
        ForEach(Array(domainRangeExtended.filter { f.a.indices.contains($0) && f.b.indices.contains($0) && f.a[$0] != nil && f.b[$0] != nil }), id: \.self) { i in
            let a = f.a[i]!, b = f.b[i]!
            RectangleMark(x: .value("Bar", i), yStart: .value("A", a), yEnd: .value("B", b), width: .fixed(barWidth / 0.72 + 0.5))
                .foregroundStyle(Color(hex: a >= b ? fs.aboveColor : fs.belowColor).opacity(fs.opacity))
        }
    }

    /// Volume per price over the bars on screen, as bars from the right edge (the longest one,
    /// the point of control, a little stronger).
    @ChartContentBuilder
    func volumeProfile(_ spec: IndicatorSpec) -> some ChartContent {
        let r = domainRange
        let prof = Indicators.volumeProfile(Array(computed.bars[r]), rows: max(4, spec.length))
        if let prof, let maxV = prof.volume.max(), maxV > 0 {
            let span = Double(r.count) * 0.25
            let poc = prof.volume.firstIndex(of: maxV) ?? 0
            ForEach(Array(prof.volume.enumerated().filter { $0.element > 0 }), id: \.offset) { k, v in
                RectangleMark(xStart: .value("Bar", r.upperBound - max(1, Int((span * v / maxV).rounded()))), xEnd: .value("Bar", r.upperBound),
                              yStart: .value("Low", prof.low + Double(k) * prof.step), yEnd: .value("High", prof.low + Double(k + 1) * prof.step * 0.96))
                    .foregroundStyle(Color(hex: spec.color).opacity(k == poc ? 0.45 : 0.22))
            }
        }
    }

    @ChartContentBuilder
    func triggerBands(_ t: TriggerResult) -> some ChartContent {
        let d = priceDomain
        ForEach(Array(domainRangeExtended.filter { t.holds.indices.contains($0) && t.holds[$0] == true }), id: \.self) { i in
            RectangleMark(x: .value("Bar", i), yStart: .value("Low", d.lowerBound), yEnd: .value("High", d.upperBound),
                          width: .fixed(barWidth / 0.72 + 0.5))
                .foregroundStyle(Color(hex: t.rule.color).opacity(0.09))
        }
    }

    @ChartContentBuilder
    func triggerMarkers(_ t: TriggerResult) -> some ChartContent {
        let bars = computed.bars
        let pad = (priceDomain.upperBound - priceDomain.lowerBound) * 0.025
        ForEach(t.hits.filter { domainRangeExtended.contains($0) }, id: \.self) { i in
            let y = t.rule.marker == .arrowDown ? bars[i].high + pad : bars[i].low - pad
            PointMark(x: .value("Bar", i), y: .value("Signal", y))
                .symbol {
                    Image(systemName: t.rule.marker.systemImage)
                        .font(.system(size: 10)).foregroundStyle(Color(hex: t.rule.color))
                }
        }
    }

    func value(_ l: IndicatorLine) -> String {
        let i = hover ?? l.values.count - 1
        let v = l.values.indices.contains(i) ? l.values[i] : nil
        return v.map { Fmt.price($0) } ?? "—"
    }

    func legend(_ outs: [IndicatorOutput]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(outs) { o in
                HStack(spacing: 6) {
                    Text(o.spec.label).foregroundStyle(Color(hex: o.spec.color))
                    if o.spec.kind == .marketIndex {
                        Text(indexLegend(o)).foregroundStyle(.secondary)
                    } else {
                        Text(o.lines.filter { $0.style != .faint }.map(value).joined(separator: "  ")).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.caption.monospacedDigit()).padding(4)
        .allowsHitTesting(false)
    }

    /// A market index in the legend: its level, and its change and the instrument's over what is
    /// on screen; or why it has no prices.
    func indexLegend(_ o: IndicatorOutput) -> String {
        let levels = o.lines.first?.values ?? []
        let r = domainRange
        guard let ch = IndexAlign.change(levels, in: r) else {
            guard let key = o.spec.index else { return "" }
            if let e = indexNotes[key] { return "no prices: " + e }
            return indexBars[key] == nil ? "loading…" : "no prices for the bars on screen"
        }
        let i = hover ?? r.upperBound - 1
        let level = (levels.indices.contains(i) ? levels[i] : nil) ?? r.reversed().lazy.compactMap { levels.indices.contains($0) ? levels[$0] : nil }.first
        let own = IndexAlign.change(computed.bars.map { Optional($0.close) }, in: r)
        func pct(_ v: Double) -> String { (v >= 0 ? "+" : "") + v.formatted(.number.precision(.fractionLength(1))) + "%" }
        return [level.map { $0.formatted(.number.precision(.fractionLength(0...2))) }, pct(ch) + " on screen",
                own.map { "\(instrument.symbol) " + pct($0) },
                o.spec.index.flatMap { indexSources[$0] }.map { "(\($0))" }].compactMap { $0 }.joined(separator: "  ")
    }

    func indicatorPane(_ o: IndicatorOutput) -> some View {
        let vals = domainRange.flatMap { i in o.lines.compactMap { $0.values.indices.contains(i) ? $0.values[i] : nil } } + o.spec.levels
        let lo = vals.min() ?? 0, hi = vals.max() ?? 1
        let pad = max((hi - lo) * 0.08, abs(hi) * 0.01, 1e-6)
        let domain = o.fixedRange ?? ((lo - pad)...(hi + pad))
        return Chart {
            ForEach(computed.fills.filter { $0.pane == o.spec.id }) { f in fillMarks(f) }
            ForEach(o.spec.levels, id: \.self) { lv in
                RuleMark(y: .value("Level", lv)).foregroundStyle(.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            indicatorLines(o)
            if let h = hover { RuleMark(x: .value("Bar", h)).foregroundStyle(.secondary.opacity(0.5)) }
        }
        .chartYScale(domain: domain)
        .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                Text(o.spec.label).foregroundStyle(Color(hex: o.spec.color))
                ForEach(Array(o.lines.enumerated()), id: \.offset) { k, l in
                    Text(value(l)).foregroundStyle(l.style == .histogram ? Color.secondary : Color(hex: o.spec.color, shade: l.shade))
                }
            }
            .font(.caption.monospacedDigit()).padding(4)
        }
        .modifier(SharedX(model: self, labels: false))
    }

    var volumeChart: some View {
        let bars = computed.bars
        let maxV = domainRange.compactMap { bars[$0].volume }.max() ?? 1
        return Chart {
            ForEach(Array(domainRangeExtended.filter { bars[$0].volume != nil }), id: \.self) { i in
                RectangleMark(x: .value("Bar", i), yStart: .value("Low", 0.0), yEnd: .value("High", bars[i].volume!), width: .fixed(barWidth))
                    .foregroundStyle(bars[i].close >= bars[i].open ? Color.green.opacity(0.5) : Color.red.opacity(0.5))
            }
            if let h = hover { RuleMark(x: .value("Bar", h)).foregroundStyle(.secondary.opacity(0.5)) }
        }
        .chartYScale(domain: 0...maxV * 1.05)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) { v in
                AxisValueLabel(compact(v.as(Double.self)))
            }
        }
        .modifier(SharedX(model: self, labels: false))
    }

    func compact(_ v: Double?) -> String {
        guard let v else { return "" }
        return v.formatted(.number.notation(.compactName))
    }

    /// The date of a bar in full (the header while hovering).
    func dateLabel(_ d: Date) -> String {
        let iv = settings.interval
        if iv.isIntraday { return d.formatted(.dateTime.day().month().hour().minute()) }
        return d.formatted(iv == .mn1 ? .dateTime.month(.abbreviated).year() : .dateTime.day().month().year())
    }

    /// An axis mark's text: the clock on an intraday axis, the day when a new one starts, else
    /// the day, month or year the mark starts.
    func tickLabel(_ d: Date, _ kind: TimeAxis.Label) -> String {
        switch kind {
        case .time: d.formatted(.dateTime.hour().minute())
        case .day: settings.interval.isIntraday ? d.formatted(.dateTime.weekday(.abbreviated).day()) : d.formatted(.dateTime.day().month(.abbreviated))
        case .month: d.formatted(.dateTime.month(.abbreviated))
        case .year: d.formatted(.dateTime.year())
        }
    }

    // Shared x axis: same visible window, scroll position and hover across every pane.
    struct SharedX: ViewModifier {
        let model: ChartScreen
        var labels = true
        /// The price chart: tracks the price under the pointer and takes drawing clicks.
        var drawing = false

        func body(content: Content) -> some View {
            let bars = model.computed.bars
            // Marks on real time boundaries (round hours, new days, months, years); a new day or
            // year is drawn stronger.
            let ticks = TimeAxis.ticks(bars.map(\.time), visible: model.domainRange)
            let byIndex = Dictionary(ticks.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
            return content
                .chartXScale(domain: model.domainRange.lowerBound - 1 ... max(model.domainRange.upperBound, model.domainRange.lowerBound + 1))
                .chartXAxis {
                    AxisMarks(values: ticks.map(\.index)) { value in
                        let tick = value.as(Int.self).flatMap { byIndex[$0] }
                        if tick?.major == true {
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(.secondary.opacity(0.6))
                        } else {
                            AxisGridLine().foregroundStyle(.quaternary)
                        }
                        if labels, let tick, bars.indices.contains(tick.index) {
                            AxisValueLabel {
                                Text(model.tickLabel(bars[tick.index].time, tick.label))
                                    .fontWeight(tick.major ? .semibold : .regular)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let p):
                                    guard let frame = proxy.plotFrame else { return }
                                    let x = p.x - geo[frame].origin.x
                                    if let v: Double = proxy.value(atX: x) {
                                        let i = Int(v.rounded())
                                        model.hover = bars.indices.contains(i) ? i : nil
                                    }
                                    if drawing { model.hoverPrice = proxy.value(atY: p.y - geo[frame].origin.y) }
                                case .ended:
                                    model.hover = nil
                                    model.hoverPrice = nil
                                }
                            }
                            .onTapGesture(coordinateSpace: .local) { p in
                                guard drawing, model.drawTool != nil, let frame = proxy.plotFrame,
                                      let xv: Double = proxy.value(atX: p.x - geo[frame].origin.x),
                                      let price: Double = proxy.value(atY: p.y - geo[frame].origin.y),
                                      let t = ChartPosition.time(of: Int(xv.rounded()), in: bars, interval: model.settings.interval.seconds)
                                else { return }
                                model.place(DrawingAnchor(time: t, price: price))
                            }
                            .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                                // Drag right to see earlier bars.
                                guard let frame = proxy.plotFrame else { return }
                                let perBar = geo[frame].width / CGFloat(max(model.visible, 1))
                                let shift = Int((-g.translation.width / perBar).rounded())
                                if model.dragStart == nil { model.dragStart = model.scrollX }
                                model.scrollX = max(0, min((model.dragStart ?? 0) + shift, bars.count - model.visible))
                            }.onEnded { _ in model.dragStart = nil })
                    }
                }
        }
    }

    @State var dragStart: Int?

    /// Edit → Undo for chart changes: indicators, triggers, style, interval.
    func registerUndo(_ old: ChartSettings, _ new: ChartSettings) {
        guard old != new, let um = undoManager else { return }
        let id = instrument.id
        // An undo sets the old value back, which lands here again: that registration becomes the redo.
        let base = undoBase ?? UndoBase(general: model.data.chart, own: model.data.symbolCharts[id] == nil ? nil : old)
        um.registerUndo(withTarget: model) { m in
            m.data.chart = base.general
            m.data.symbolCharts[id] = base.own
        }
        um.setActionName("Chart Change")
    }

    // MARK: drawings

    var drawings: [Drawing] { model.data.drawings[instrument.id] ?? [] }
    var drawingLayers: [DrawingLayer] { DrawingLayers.resolve(model.data.drawingLayers[instrument.id]) }

    func place(_ a: DrawingAnchor) {
        guard let tool = drawTool else { return }
        pending.append(a)
        guard pending.count >= tool.points else { return }
        let palette = ["#007AFF", "#FF9500", "#AF52DE", "#34C759", "#FF2D55"]
        var layers = drawingLayers
        var target = DrawingLayers.target(model.drawingTarget[instrument.id], in: layers)
        if target == nil {
            // Every layer is locked: start a new one.
            let l = DrawingLayer(name: "Drawings \(layers.count + 1)")
            layers.append(l)
            model.data.drawingLayers[instrument.id] = layers
            target = l.id
        }
        model.data.drawings[instrument.id, default: []].append(
            Drawing(tool: tool, anchors: pending, color: tool == .fibonacci ? "#8E8E93" : palette[drawings.count % palette.count],
                    layer: target))
        cancelDrawing()
    }

    /// A drawing's colour with its layer's opacity (the preview at full strength).
    func ink(_ d: Drawing, shade: Int = 0) -> Color {
        let c = Color(hex: d.color, shade: shade)
        guard drawings.contains(where: { $0.id == d.id }) else { return c }
        return c.opacity(DrawingLayers.layer(of: d, in: drawingLayers).opacity)
    }

    func cancelDrawing() {
        drawTool = nil
        pending = []
    }

    /// The drawing being placed, ending at the pointer.
    var previewDrawing: Drawing? {
        guard let tool = drawTool, !pending.isEmpty, tool.points > 1, let h = hover, let p = hoverPrice,
              let t = ChartPosition.time(of: h, in: computed.bars, interval: settings.interval.seconds) else { return nil }
        return Drawing(tool: tool, anchors: pending + [DrawingAnchor(time: t, price: p)], color: "#8E8E93", dashed: true)
    }

    func x(_ a: DrawingAnchor) -> Int { ChartPosition.index(of: a.time, in: computed.bars, interval: settings.interval.seconds) }

    func stroke(_ d: Drawing) -> StrokeStyle { StrokeStyle(lineWidth: d.width, dash: d.dashed ? [5, 4] : []) }

    @ChartContentBuilder
    func drawingMarks(_ d: Drawing, preview: Bool) -> some ChartContent {
        switch d.tool {
        case .horizontal: levelMarks(d)
        case .vertical: verticalMarks(d)
        case .trendLine, .ray, .extended: lineMarks(d)
        case .rectangle: rectangleMarks(d)
        case .fibonacci: fibMarks(d)
        }
    }

    @ChartContentBuilder
    func levelMarks(_ d: Drawing) -> some ChartContent {
        if let a = d.anchors.first {
            RuleMark(y: .value("Level", a.price))
                .foregroundStyle(ink(d)).lineStyle(stroke(d))
                .annotation(position: .top, alignment: .trailing, spacing: 1) {
                    Text(d.note.isEmpty ? Fmt.price(a.price) : "\(d.note) \(Fmt.price(a.price))").font(.caption2).foregroundStyle(ink(d))
                }
        }
    }

    @ChartContentBuilder
    func verticalMarks(_ d: Drawing) -> some ChartContent {
        if let a = d.anchors.first {
            RuleMark(x: .value("Bar", x(a))).foregroundStyle(ink(d)).lineStyle(stroke(d))
        }
    }

    /// A trend line between its points; a ray continues to the right edge, an extended line both ways.
    func linePoints(_ d: Drawing) -> [(x: Int, y: Double)] {
        guard d.anchors.count == 2 else { return [] }
        let x1 = x(d.anchors[0]), x2 = x(d.anchors[1]), y1 = d.anchors[0].price, y2 = d.anchors[1].price
        let r = domainRange
        func at(_ v: Int) -> (x: Int, y: Double)? {
            Drawing.project(x: Double(v), x1: Double(x1), y1: y1, x2: Double(x2), y2: y2).map { (v, $0) }
        }
        switch d.tool {
        case .ray:
            let far = x2 >= x1 ? max(r.upperBound + 2, x2) : min(r.lowerBound - 2, x2)
            return [(x1, y1)] + [at(far)].compactMap { $0 }
        case .extended:
            return [at(min(r.lowerBound - 2, x1, x2)), at(max(r.upperBound + 2, x1, x2))].compactMap { $0 }
        default:
            return [(x1, y1), (x2, y2)]
        }
    }

    @ChartContentBuilder
    func lineMarks(_ d: Drawing) -> some ChartContent {
        ForEach(Array(linePoints(d).enumerated()), id: \.offset) { _, p in
            LineMark(x: .value("Bar", p.x), y: .value("Price", p.y), series: .value("S", "draw-\(d.id)"))
                .foregroundStyle(ink(d)).lineStyle(stroke(d))
        }
    }

    @ChartContentBuilder
    func rectangleMarks(_ d: Drawing) -> some ChartContent {
        if d.anchors.count == 2 {
            let xa = x(d.anchors[0]), xb = x(d.anchors[1])
            let lo = min(d.anchors[0].price, d.anchors[1].price), hi = max(d.anchors[0].price, d.anchors[1].price)
            let c = ink(d)
            RectangleMark(xStart: .value("Bar", min(xa, xb)), xEnd: .value("Bar", max(xa, xb)), yStart: .value("Low", lo), yEnd: .value("High", hi))
                .foregroundStyle(c.opacity(0.12))
            RuleMark(xStart: .value("Bar", min(xa, xb)), xEnd: .value("Bar", max(xa, xb)), y: .value("High", hi)).foregroundStyle(c).lineStyle(stroke(d))
            RuleMark(xStart: .value("Bar", min(xa, xb)), xEnd: .value("Bar", max(xa, xb)), y: .value("Low", lo)).foregroundStyle(c).lineStyle(stroke(d))
            RuleMark(x: .value("Bar", min(xa, xb)), yStart: .value("Low", lo), yEnd: .value("High", hi)).foregroundStyle(c).lineStyle(stroke(d))
            RuleMark(x: .value("Bar", max(xa, xb)), yStart: .value("Low", lo), yEnd: .value("High", hi)).foregroundStyle(c).lineStyle(stroke(d))
        }
    }

    @ChartContentBuilder
    func fibMarks(_ d: Drawing) -> some ChartContent {
        if d.anchors.count == 2 {
            let start = min(x(d.anchors[0]), x(d.anchors[1]))
            let end = max(domainRange.upperBound, x(d.anchors[0]), x(d.anchors[1]))
            ForEach(Array(d.fibPrices.enumerated()), id: \.offset) { k, f in
                RuleMark(xStart: .value("Bar", start), xEnd: .value("Bar", end), y: .value("Level", f.price))
                    .foregroundStyle(ink(d, shade: k == 0 || k == 6 ? 0 : k)).lineStyle(stroke(d))
                    .annotation(position: .top, alignment: .leading, spacing: 1) {
                        Text("\(f.level.formatted(.number.precision(.fractionLength(0...3))))  \(Fmt.price(f.price))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
    }
}

/// The chart setups an undo restores.
struct UndoBase: Equatable {
    var general: ChartSettings
    var own: ChartSettings?
    init(general: ChartSettings, own: ChartSettings?) { self.general = general; self.own = own }
    init(_ d: AppData, _ id: String) { general = d.chart; own = d.symbolCharts[id] }
}

struct DrawingState: Equatable {
    var drawings: [Drawing]
    var layers: [DrawingLayer]?
}

/// Save As (asks before replacing a setup of the same name), Rename and Delete for named setups.
struct SetupDialogs: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var saving: Bool
    @Binding var name: String
    var settings: ChartSettings
    @Binding var renaming: NamedChartSetup?
    @Binding var deleting: NamedChartSetup?
    @State private var replacing: String?
    @State private var newName = ""

    func body(content: Content) -> some View {
        content
            .alert("Save Setup", isPresented: $saving) {
                TextField("Name", text: $name)
                Button("Save") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    if model.data.chartSetups.contains(where: { $0.name == n }) {
                        // After the alert has gone: a dialog started from its action may not show.
                        DispatchQueue.main.async { replacing = n }
                    } else {
                        model.data.chartSetups.append(NamedChartSetup(name: n, chart: settings))
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Saves this chart's indicators, triggers and style, to apply to other symbols.") }
            .confirmationDialog("Replace the setup \u{201C}\(replacing ?? "")\u{201D}?",
                                isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } })) {
                Button("Replace", role: .destructive) {
                    if let n = replacing, let i = model.data.chartSetups.firstIndex(where: { $0.name == n }) {
                        model.data.chartSetups[i].chart = settings
                    }
                    replacing = nil
                }
            } message: { Text("A setup with this name exists: it gets this chart's indicators, triggers and style.") }
            .alert("Rename Setup", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Rename") {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    if let r = renaming, !n.isEmpty, !model.data.chartSetups.contains(where: { $0.name == n && $0.id != r.id }),
                       let i = model.data.chartSetups.firstIndex(where: { $0.id == r.id }) {
                        model.data.chartSetups[i].name = n
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            } message: { Text("A name no other setup has.") }
            .onChange(of: renaming) { newName = renaming?.name ?? "" }
            .confirmationDialog("Delete the setup \u{201C}\(deleting?.name ?? "")\u{201D}?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Delete", role: .destructive) {
                    if let d = deleting { model.data.chartSetups.removeAll { $0.id == d.id } }
                    deleting = nil
                }
            } message: { Text("Charts that use it keep their indicators; only the saved setup goes.") }
    }
}

/// The bar under the pointer (or the last one) in the header, always the same shape: the date
/// and volume, then open and high above low and close, each value in a column of its own width.
struct OHLCBlock: View {
    let bar: Bar
    let date: String
    /// No bar hovered: this is the latest bar.
    let last: Bool

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 1) {
            GridRow {
                Text(date)
                cell("O", bar.open)
                cell("H", bar.high)
            }
            GridRow {
                Text(bar.volume.map { "V " + $0.formatted(.number.notation(.compactName)) } ?? (last ? "last bar" : ""))
                    .help("Volume: how many shares changed hands in this bar")
                cell("L", bar.low)
                cell("C", bar.close)
            }
        }
        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        .lineLimit(1).fixedSize()
        .help(last ? "The latest bar; hover over the chart for another" : "The bar under the pointer")
    }

    /// A letter and its value, apart from the pair before it.
    func cell(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 3) {
            Text(label).fontWeight(.semibold)
            Text(Fmt.price(v)).foregroundStyle(.primary).frame(minWidth: 56, alignment: .leading)
        }
        .padding(.leading, 14)
    }
}
