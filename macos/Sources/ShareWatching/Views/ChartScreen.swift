// SPDX-License-Identifier: Apache-2.0
// Price chart with overlays and sub-panes (volume, RSI, MACD), built on Swift Charts.
// The x axis is the bar index, so nights, weekends and holidays leave no gaps.
import Charts
import ShareWatchingCore
import SwiftUI

struct Computed {
    var bars: [Bar] = []
    var sma: [Double?] = []
    var ema: [Double?] = []
    var bands: Indicators.Bands?
    var vwap: [Double?] = []
    var rsi: [Double?] = []
    var macd: Indicators.MACD?

    init() {}

    init(raw: [Bar], settings s: ChartSettings) {
        bars = s.style == .heikinAshi ? BarAggregator.heikinAshi(raw) : raw
        let close = raw.map(\.close)
        if let n = s.sma { sma = Indicators.sma(close, n) }
        if let n = s.ema { ema = Indicators.ema(close, n) }
        if s.bollinger { bands = Indicators.bollinger(close) }
        if s.vwap { vwap = Indicators.vwap(raw, anchorDaily: s.interval.isIntraday) }
        if s.rsi { rsi = Indicators.rsi(close) }
        if s.macd { macd = Indicators.macd(close) }
    }
}

struct ChartScreen: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument

    @State private var raw: [Bar] = []
    @State private var computed = Computed()
    @State private var loading = false
    @State private var error: String?
    @State private var hover: Int?
    @AppStorage("showContext") private var showContext = false
    @State private var scrollX = 0
    @State private var visible = 150
    @State private var zoomBase: Int?
    @State private var paneWidth: CGFloat = 800

    /// Swift Charts only draws fixed-width marks on a numeric axis, so bar width follows the zoom.
    var barWidth: CGFloat { max(1, (paneWidth - 60) / CGFloat(visible + 2) * 0.72) }

    private var settings: ChartSettings { model.data.chart }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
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
            ContextPanel(instrument: instrument).inspectorColumnWidth(min: 260, ideal: 300, max: 400)
        }
        .toolbar { toolbar }
        .task(id: LoadKey(instrument: instrument.id, interval: settings.interval)) { await load() }
        .onChange(of: settings) { computed = Computed(raw: raw, settings: settings) }
        .navigationTitle(instrument.symbol)
        .navigationSubtitle(instrument.name)
    }

    struct LoadKey: Equatable { var instrument: String; var interval: BarInterval }

    func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let b = try await model.bars(for: instrument, interval: settings.interval)
            raw = b
            computed = Computed(raw: b, settings: settings)
            scrollX = max(0, b.count - visible)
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
                        .foregroundStyle(Fmt.color(c)).monospacedDigit()
                }
                if q.delayed { Text("delayed").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if let i = hover ?? (computed.bars.isEmpty ? nil : computed.bars.count - 1), computed.bars.indices.contains(i) {
                let b = computed.bars[i]
                Group {
                    Text(dateLabel(b.time, long: true))
                    Text("O \(Fmt.price(b.open))  H \(Fmt.price(b.high))  L \(Fmt.price(b.low))  C \(Fmt.price(b.close))")
                    if let v = b.volume { Text("V \(v.formatted(.number.notation(.compactName)))") }
                }
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(model.config(instrument.providerID)?.name ?? instrument.providerID)
                .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    // MARK: toolbar

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup {
            Picker("Interval", selection: $model.data.chart.interval) {
                ForEach(model.supportedIntervals(for: instrument)) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Intervals the provider does not serve are built from finer bars")

            Picker("Style", selection: $model.data.chart.style) {
                ForEach(ChartStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            .frame(width: 120)

            Menu {
                Toggle("Volume", isOn: $model.data.chart.showVolume)
                Divider()
                Toggle("SMA 50", isOn: Binding(get: { settings.sma != nil }, set: { model.data.chart.sma = $0 ? 50 : nil }))
                Toggle("EMA 20", isOn: Binding(get: { settings.ema != nil }, set: { model.data.chart.ema = $0 ? 20 : nil }))
                Toggle("Bollinger Bands (20, 2)", isOn: $model.data.chart.bollinger)
                Toggle("VWAP", isOn: $model.data.chart.vwap)
                Divider()
                Toggle("RSI (14)", isOn: $model.data.chart.rsi)
                Toggle("MACD (12, 26, 9)", isOn: $model.data.chart.macd)
            } label: { Label("Indicators", systemImage: "waveform.path.ecg") }

            Menu {
                ForEach(ChartRange.allCases) { r in Button(r.rawValue) { show(r) } }
            } label: { Label("Range", systemImage: "calendar") }
                .help("Show the last 3 months … all history")

            Button { setVisible(visible * 2 / 3) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
            Button { setVisible(visible * 3 / 2) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
            Button { Task { await load() } } label: { Label("Reload", systemImage: "arrow.clockwise") }
            Button { model.costSheetFor = instrument } label: { Label("Order costs", systemImage: "eurosign.circle") }
                .help("What buying or selling this costs at each broker, with taxes")
            Button {
                let p = model.quotes[instrument.id]?.price ?? computed.bars.last?.close ?? 0
                model.editingAlert = AlertRule(instrument: instrument, condition: .priceBelow((p * 0.95).rounded()))
            } label: { Label("Add alert", systemImage: "bell.badge") }
                .help("Get a notification when a price or indicator condition is met")
            Button { showContext.toggle() } label: { Label("Context", systemImage: "sidebar.right") }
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
            if settings.rsi { rsiChart.frame(height: 110) }
            if settings.macd, let m = computed.macd { macdChart(m).frame(height: 120) }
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
        for i in r {
            let b = computed.bars[i]
            lo = min(lo, b.low); hi = max(hi, b.high)
            if let u = computed.bands?.upper[i] { hi = max(hi, u) }
            if let l = computed.bands?.lower[i] { lo = min(lo, l) }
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
                let b = bars[i]
                let up = b.close >= b.open
                switch style {
                case .candles, .heikinAshi, .ohlc:
                    RuleMark(x: .value("Bar", i), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                        .foregroundStyle(up ? Color.green : Color.red).lineStyle(StrokeStyle(lineWidth: 1))
                    RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close),
                                  width: .fixed(style == .ohlc ? max(1, barWidth * 0.3) : barWidth))
                        .foregroundStyle(up ? Color.green : Color.red)
                case .line:
                    LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
                        .foregroundStyle(Color.accentColor)
                case .area:
                    AreaMark(x: .value("Bar", i), yStart: .value("Min", priceDomain.lowerBound), yEnd: .value("Close", b.close))
                        .foregroundStyle(LinearGradient(colors: [.accentColor.opacity(0.35), .accentColor.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
                        .foregroundStyle(Color.accentColor)
                }
            }
            overlay(computed.sma, "SMA", .orange)
            overlay(computed.ema, "EMA", .purple)
            overlay(computed.vwap, "VWAP", .teal)
            if let bb = computed.bands {
                overlay(bb.upper, "BB upper", .gray)
                overlay(bb.middle, "BB mid", .gray.opacity(0.6))
                overlay(bb.lower, "BB lower", .gray)
            }
            if let h = hover { RuleMark(x: .value("Bar", h)).foregroundStyle(.secondary.opacity(0.5)) }
            if let last = bars.last {
                RuleMark(y: .value("Last", last.close))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartYScale(domain: priceDomain)
        .modifier(SharedX(model: self))
    }

    /// One bar of margin either side so marks at the edges are not clipped mid-way.
    var domainRangeExtended: Range<Int> {
        let r = domainRange
        return max(0, r.lowerBound - 2)..<min(computed.bars.count, r.upperBound + 2)
    }

    @ChartContentBuilder
    func overlay(_ values: [Double?], _ name: String, _ color: Color) -> some ChartContent {
        ForEach(Array(domainRangeExtended.filter { values.indices.contains($0) && values[$0] != nil }), id: \.self) { i in
            LineMark(x: .value("Bar", i), y: .value(name, values[i]!), series: .value("S", name))
                .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.3))
        }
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

    var rsiChart: some View {
        Chart {
            RuleMark(y: .value("70", 70)).foregroundStyle(.red.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            RuleMark(y: .value("30", 30)).foregroundStyle(.green.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            overlay(computed.rsi, "RSI", .indigo)
            if let h = hover { RuleMark(x: .value("Bar", h)).foregroundStyle(.secondary.opacity(0.5)) }
        }
        .chartYScale(domain: 0...100)
        .chartYAxis { AxisMarks(position: .trailing, values: [30, 50, 70]) }
        .overlay(alignment: .topLeading) { paneLabel("RSI 14", computed.rsi) }
        .modifier(SharedX(model: self, labels: false))
    }

    func macdChart(_ m: Indicators.MACD) -> some View {
        let vals = domainRange.flatMap { [m.macd[$0], m.signal[$0], m.histogram[$0]] }.compactMap { $0 }
        let a = max(vals.map(abs).max() ?? 1, 1e-9) * 1.1
        return Chart {
            ForEach(Array(domainRangeExtended.filter { m.histogram[$0] != nil }), id: \.self) { i in
                RectangleMark(x: .value("Bar", i), yStart: .value("Zero", 0.0), yEnd: .value("Hist", m.histogram[i]!), width: .fixed(barWidth * 0.85))
                    .foregroundStyle((m.histogram[i]! >= 0 ? Color.green : Color.red).opacity(0.45))
            }
            overlay(m.macd, "MACD", .blue)
            overlay(m.signal, "Signal", .orange)
            if let h = hover { RuleMark(x: .value("Bar", h)).foregroundStyle(.secondary.opacity(0.5)) }
        }
        .chartYScale(domain: -a...a)
        .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
        .overlay(alignment: .topLeading) { paneLabel("MACD 12 26 9", m.macd) }
        .modifier(SharedX(model: self, labels: false))
    }

    func compact(_ v: Double?) -> String {
        guard let v else { return "" }
        return v.formatted(.number.notation(.compactName))
    }

    func paneLabel(_ name: String, _ values: [Double?]) -> some View {
        let i = hover ?? values.count - 1
        let v = values.indices.contains(i) ? values[i] : nil
        return Text("\(name)  \(v.map { $0.formatted(.number.precision(.fractionLength(2))) } ?? "—")")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(4)
    }

    func dateLabel(_ d: Date, long: Bool = false) -> String {
        let iv = settings.interval
        if iv.isIntraday { return d.formatted(long ? .dateTime.day().month().hour().minute() : .dateTime.hour().minute()) }
        if iv == .mn1 { return d.formatted(.dateTime.month(.abbreviated).year()) }
        return d.formatted(long ? .dateTime.day().month().year() : .dateTime.day().month(.abbreviated))
    }

    // Shared x axis: same visible window, scroll position and hover across every pane.
    struct SharedX: ViewModifier {
        let model: ChartScreen
        var labels = true

        func body(content: Content) -> some View {
            let bars = model.computed.bars
            return content
                .chartXScale(domain: model.domainRange.lowerBound - 1 ... max(model.domainRange.upperBound, model.domainRange.lowerBound + 1))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 7)) { value in
                        AxisGridLine().foregroundStyle(.quaternary)
                        if labels, let i = value.as(Int.self), bars.indices.contains(i) {
                            AxisValueLabel(model.dateLabel(bars[i].time))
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
                                case .ended:
                                    model.hover = nil
                                }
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
}
