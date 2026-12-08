// SPDX-License-Identifier: Apache-2.0
// The chart on the phone: the Mac's chart setup for this symbol (its style, indicators, triggers
// and drawings, synced in the data file), worked out by Core's ChartComputation and drawn with
// Swift Charts. The x axis is the bar index, so nights and weekends leave no gaps, like the Mac.
// What is picked here (interval, style, span, what to show) stays on this device.
import Charts
import ShareWatchingCore
import SwiftUI

struct PriceChart: View {
    @Environment(PhoneModel.self) private var model
    let instrument: Instrument

    enum Span: String, CaseIterable, Identifiable {
        case m1 = "1M", m3 = "3M", m6 = "6M", y1 = "1Y", y5 = "5Y", max = "Max"
        var id: String { rawValue }
        var seconds: TimeInterval? {
            switch self {
            case .m1: 31 * 86_400
            case .m3: 92 * 86_400
            case .m6: 183 * 86_400
            case .y1: 366 * 86_400
            case .y5: 5 * 366 * 86_400
            case .max: nil
            }
        }
    }

    @State private var interval: BarInterval?
    @State private var style: ChartStyle?
    @AppStorage("phoneChartSpan") private var span: Span = .y1
    @AppStorage("phoneChartIndicators") private var showIndicators = true
    @AppStorage("phoneChartDrawings") private var showDrawings = true
    @AppStorage("phoneChartTriggers") private var showTriggers = true
    @State private var raw: [Bar] = []
    @State private var computed = ChartComputation()
    @State private var loading = true
    @State private var error: String?
    @State private var selected: Int?

    /// The Mac's setup for this symbol, with what was picked on this device.
    var settings: ChartSettings {
        var s = model.data.chart(for: instrument.id)
        s.interval = interval ?? model.chartIntervals(instrument).first { $0 == s.interval } ?? .d1
        s.style = style ?? s.style
        if !showIndicators { s.indicators = [] }
        if !showTriggers { s.triggers = [] }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if loading && raw.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 260)
            } else if let error, raw.isEmpty {
                ContentUnavailableView("No price history", systemImage: "chart.xyaxis.line", description: Text(error))
                    .frame(minHeight: 260)
            } else if computed.bars.isEmpty {
                ContentUnavailableView("No bars", systemImage: "chart.xyaxis.line").frame(minHeight: 260)
            } else {
                priceChart.frame(height: 260)
                if settings.showVolume, computed.bars.contains(where: { $0.volume != nil }) {
                    volumeChart.frame(height: 56)
                }
                ForEach(computed.panes) { o in indicatorPane(o).frame(height: 84) }
            }
            controls
        }
        .task(id: LoadKey(id: instrument.id, interval: settings.interval)) { await load() }
        .onChange(of: settings) { computed = ChartComputation(raw: raw, settings: settings) }
    }

    struct LoadKey: Equatable { var id: String; var interval: BarInterval }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            raw = try await model.bars(for: instrument, interval: settings.interval).filter(\.isValid)
            error = nil
        } catch is CancellationError {
            return
        } catch {
            raw = []
            self.error = PhoneModel.explain(error, model.config(model.priceSource(instrument).providerID))
        }
        computed = ChartComputation(raw: raw, settings: settings)
        selected = nil
    }

    // MARK: header and controls

    /// The bar touched (or the last one): date, open, high, low, close.
    var header: some View {
        let bars = computed.bars
        let i = selected.flatMap { bars.indices.contains($0) ? $0 : nil } ?? (bars.isEmpty ? nil : bars.count - 1)
        return HStack(spacing: 10) {
            if let i {
                let b = bars[i]
                Text(dateLabel(b.time)).foregroundStyle(.secondary)
                Group {
                    Text("O ").foregroundStyle(.secondary) + Text(Fmt.price(b.open))
                    Text("H ").foregroundStyle(.secondary) + Text(Fmt.price(b.high))
                    Text("L ").foregroundStyle(.secondary) + Text(Fmt.price(b.low))
                    Text("C ").foregroundStyle(.secondary) + Text(Fmt.price(b.close)).foregroundStyle(b.close >= b.open ? .green : .red)
                }
            }
        }
        .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
    }

    var controls: some View {
        VStack(spacing: 8) {
            if !settings.style.timeless {
                Picker("Span", selection: $span) {
                    ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            HStack {
                Menu {
                    Picker("Interval", selection: Binding(get: { settings.interval }, set: { interval = $0 })) {
                        ForEach(model.chartIntervals(instrument), id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: { Label(settings.interval.rawValue, systemImage: "clock") }
                Spacer()
                Menu {
                    Picker("Style", selection: Binding(get: { settings.style }, set: { style = $0 })) {
                        ForEach(ChartStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: { Label(settings.style.rawValue, systemImage: "chart.bar.xaxis") }
                Spacer()
                Menu {
                    Toggle("Indicators", isOn: $showIndicators)
                    Toggle("Triggers", isOn: $showTriggers)
                    Toggle("Drawings", isOn: $showDrawings)
                    if interval != nil || style != nil {
                        Divider()
                        Button("Back to the Mac's Setup") { interval = nil; style = nil }
                    }
                } label: { Label("Show", systemImage: "slider.horizontal.3") }
            }
            .font(.callout)
            if showIndicators, !computed.overlays.isEmpty || !computed.panes.isEmpty {
                legend
            }
        }
    }

    var legend: some View {
        let outs = computed.overlays.filter { $0.spec.kind != .marketIndex }
        return FlowText(items: outs.map { ($0.spec.label, Color(hex: $0.spec.color)) })
    }

    // MARK: window

    /// The bars shown: the span's (Renko and Kagi, which have no time axis: the latest 150).
    var window: Range<Int> {
        let bars = computed.bars
        guard let last = bars.last else { return 0..<0 }
        if settings.style.timeless { return max(0, bars.count - 150)..<bars.count }
        guard let s = span.seconds else { return 0..<bars.count }
        let from = last.time.addingTimeInterval(-s)
        let lo = bars.firstIndex { $0.time >= from } ?? 0
        return min(lo, max(0, bars.count - 10))..<bars.count
    }

    var priceDomain: ClosedRange<Double> {
        var lo = Double.infinity, hi = -Double.infinity
        for i in window {
            let b = computed.bars[i]
            lo = min(lo, b.low); hi = max(hi, b.high)
            for o in computed.overlays where o.spec.kind != .marketIndex && o.spec.kind != .volumeProfile {
                for l in o.lines where l.values.indices.contains(i) {
                    if let v = l.values[i] { lo = min(lo, v); hi = max(hi, v) }
                }
            }
        }
        guard lo.isFinite, hi.isFinite else { return 0...1 }
        let pad = max((hi - lo) * 0.05, hi * 0.001)
        return (lo - pad)...(hi + pad)
    }

    /// Bar width from the width of the window (the chart is about 340 points wide on a phone).
    var barWidth: CGFloat { max(1, 320 / CGFloat(window.count + 2) * 0.72) }

    func indices<T>(_ values: [T?]) -> [Int] {
        window.filter { values.indices.contains($0) && values[$0] != nil }
    }

    // MARK: price pane

    var priceChart: some View {
        let bars = computed.bars
        return Chart {
            ForEach(Array(window), id: \.self) { i in barMarks(i) }
            ForEach(computed.triggers.filter(\.rule.background), id: \.rule.id) { t in triggerBands(t) }
            ForEach(computed.fills.filter { $0.pane == nil }) { f in fillMarks(f) }
            ForEach(computed.overlays.filter { $0.spec.kind != .marketIndex && $0.spec.kind != .volumeProfile }) { o in indicatorLines(o) }
            ForEach(computed.triggers, id: \.rule.id) { t in triggerMarkers(t) }
            if showDrawings {
                ForEach(DrawingLayers.rendered(drawings, layers: drawingLayers), id: \.drawing.id) { r in
                    drawingMarks(r.drawing, opacity: r.opacity)
                }
            }
            if let last = bars.last {
                RuleMark(y: .value("Last", last.close))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if let s = selected { RuleMark(x: .value("Bar", s)).foregroundStyle(.secondary.opacity(0.6)) }
        }
        .chartYScale(domain: priceDomain)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine()
                AxisValueLabel { Self.axisLabel(v.as(Double.self).map { Fmt.price($0) }) }
            }
        }
        .modifier(SharedX(chart: self, labels: true))
    }

    @ChartContentBuilder
    func barMarks(_ i: Int) -> some ChartContent {
        let b = computed.bars[i]
        let up = b.close >= b.open
        switch settings.style {
        case .candles, .heikinAshi, .ohlc, .volumeCandles: candleMarks(i, b, up)
        case .hollow: hollowMarks(i, b)
        case .renko: renkoMarks(i, b, up)
        case .kagi: kagiMarks(i, b)
        case .line, .stepLine: closeLine(i, b)
        case .area: areaMarks(i, b)
        }
    }

    @ChartContentBuilder
    func candleMarks(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        let st = settings.style
        RuleMark(x: .value("Bar", i), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
            .foregroundStyle(up ? Color.green : Color.red).lineStyle(StrokeStyle(lineWidth: 1))
        RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close),
                      width: .fixed(st == .ohlc ? max(1, barWidth * 0.3) : st == .volumeCandles ? volumeWidth(b) : barWidth))
            .foregroundStyle(up ? Color.green : Color.red)
    }

    @ChartContentBuilder
    func hollowMarks(_ i: Int, _ b: Bar) -> some ChartContent {
        let bars = computed.bars
        // Colour: close against the previous close. Hollow: the close is above the open.
        let color = i > 0 && b.close < bars[i - 1].close ? Color.red : Color.green
        RuleMark(x: .value("Bar", i), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
            .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1))
        RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close), width: .fixed(barWidth))
            .foregroundStyle(color)
        if b.close > b.open, barWidth > 3 {
            let inset = (priceDomain.upperBound - priceDomain.lowerBound) / 260 * 1.2
            if b.close - b.open > 2 * inset {
                RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open + inset), yEnd: .value("Close", b.close - inset),
                              width: .fixed(barWidth - 2.4))
                    .foregroundStyle(Color(uiColor: .systemBackground))
            }
        }
    }

    @ChartContentBuilder
    func renkoMarks(_ i: Int, _ b: Bar, _ up: Bool) -> some ChartContent {
        RectangleMark(x: .value("Bar", i), yStart: .value("Open", b.open), yEnd: .value("Close", b.close),
                      width: .fixed(max(1, barWidth / 0.72 * 0.9)))
            .foregroundStyle(up ? Color.green : Color.red)
    }

    @ChartContentBuilder
    func kagiMarks(_ i: Int, _ b: Bar) -> some ChartContent {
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
    func closeLine(_ i: Int, _ b: Bar) -> some ChartContent {
        LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
            .foregroundStyle(Color.accentColor)
            .interpolationMethod(settings.style == .stepLine ? .stepEnd : .linear)
    }

    @ChartContentBuilder
    func areaMarks(_ i: Int, _ b: Bar) -> some ChartContent {
        AreaMark(x: .value("Bar", i), yStart: .value("Min", priceDomain.lowerBound), yEnd: .value("Close", b.close))
            .foregroundStyle(LinearGradient(colors: [.accentColor.opacity(0.35), .accentColor.opacity(0.02)],
                                            startPoint: .top, endPoint: .bottom))
        LineMark(x: .value("Bar", i), y: .value("Close", b.close), series: .value("S", "Close"))
            .foregroundStyle(Color.accentColor)
    }

    /// Volume candles: the body is as wide as the bar's volume against the largest in view.
    func volumeWidth(_ b: Bar) -> CGFloat {
        let maxV = window.compactMap { computed.bars[$0].volume }.max() ?? 0
        guard let v = b.volume, maxV > 0 else { return barWidth * 0.5 }
        return max(1, barWidth * (0.15 + 0.85 * CGFloat(v / maxV)))
    }

    // MARK: indicators, fills and triggers

    @ChartContentBuilder
    func line(_ values: [Double?], _ series: String, _ color: Color, width: Double, dashed: Bool = false) -> some ChartContent {
        ForEach(indices(values), id: \.self) { i in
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
                ForEach(indices(l.values), id: \.self) { i in
                    RectangleMark(x: .value("Bar", i), yStart: .value("Zero", 0.0), yEnd: .value("Value", l.values[i]!), width: .fixed(barWidth * 0.85))
                        .foregroundStyle((l.values[i]! >= 0 ? Color.green : Color.red).opacity(0.45))
                }
            case .faint:
                line(l.values, "\(o.id)-\(k)", color.opacity(0.6), width: o.spec.lineWidth, dashed: true)
            case .line:
                line(l.values, "\(o.id)-\(k)", color, width: o.spec.lineWidth)
            case .marker:
                ForEach(indices(l.values), id: \.self) { i in
                    PointMark(x: .value("Bar", i), y: .value("Value", l.values[i]!))
                        .symbol {
                            Image(systemName: k == 1 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                                .font(.system(size: 8)).foregroundStyle(k == 1 ? Color.green : Color.red)
                        }
                }
            }
        }
    }

    @ChartContentBuilder
    func fillMarks(_ f: ChartComputation.FillData) -> some ChartContent {
        let fs = f.spec.fill ?? FillSpec(a: .price(.close), b: .price(.close))
        ForEach(window.filter { f.a.indices.contains($0) && f.b.indices.contains($0) && f.a[$0] != nil && f.b[$0] != nil }, id: \.self) { i in
            let a = f.a[i]!, b = f.b[i]!
            RectangleMark(x: .value("Bar", i), yStart: .value("A", a), yEnd: .value("B", b), width: .fixed(barWidth / 0.72 + 0.5))
                .foregroundStyle(Color(hex: a >= b ? fs.aboveColor : fs.belowColor).opacity(fs.opacity))
        }
    }

    @ChartContentBuilder
    func triggerBands(_ t: TriggerResult) -> some ChartContent {
        let d = priceDomain
        ForEach(window.filter { t.holds.indices.contains($0) && t.holds[$0] == true }, id: \.self) { i in
            RectangleMark(x: .value("Bar", i), yStart: .value("Low", d.lowerBound), yEnd: .value("High", d.upperBound),
                          width: .fixed(barWidth / 0.72 + 0.5))
                .foregroundStyle(Color(hex: t.rule.color).opacity(0.09))
        }
    }

    @ChartContentBuilder
    func triggerMarkers(_ t: TriggerResult) -> some ChartContent {
        let bars = computed.bars
        let pad = (priceDomain.upperBound - priceDomain.lowerBound) * 0.025
        ForEach(t.hits.filter { window.contains($0) }, id: \.self) { i in
            PointMark(x: .value("Bar", i), y: .value("Signal", t.rule.marker == .arrowDown ? bars[i].high + pad : bars[i].low - pad))
                .symbol {
                    Image(systemName: t.rule.marker.systemImage)
                        .font(.system(size: 9)).foregroundStyle(Color(hex: t.rule.color))
                }
        }
    }

    // MARK: drawings (the Mac's, read only)

    var drawings: [Drawing] { model.data.drawings[instrument.id] ?? [] }
    var drawingLayers: [DrawingLayer] { DrawingLayers.resolve(model.data.drawingLayers[instrument.id]) }

    func x(_ a: DrawingAnchor) -> Int { ChartPosition.index(of: a.time, in: computed.bars, interval: settings.interval.seconds) }

    func stroke(_ d: Drawing) -> StrokeStyle { StrokeStyle(lineWidth: d.width, dash: d.dashed ? [5, 4] : []) }

    @ChartContentBuilder
    func drawingMarks(_ d: Drawing, opacity: Double) -> some ChartContent {
        let c = Color(hex: d.color).opacity(opacity)
        switch d.tool {
        case .horizontal:
            if let a = d.anchors.first {
                RuleMark(y: .value("Level", a.price)).foregroundStyle(c).lineStyle(stroke(d))
            }
        case .vertical:
            if let a = d.anchors.first {
                RuleMark(x: .value("Bar", x(a))).foregroundStyle(c).lineStyle(stroke(d))
            }
        case .trendLine, .ray, .extended:
            ForEach(Array(linePoints(d).enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("Bar", p.x), y: .value("Price", p.y), series: .value("S", "draw-\(d.id)"))
                    .foregroundStyle(c).lineStyle(stroke(d))
            }
        case .rectangle:
            if d.anchors.count == 2 {
                let xa = x(d.anchors[0]), xb = x(d.anchors[1])
                RectangleMark(xStart: .value("Bar", min(xa, xb)), xEnd: .value("Bar", max(xa, xb)),
                              yStart: .value("Low", min(d.anchors[0].price, d.anchors[1].price)),
                              yEnd: .value("High", max(d.anchors[0].price, d.anchors[1].price)))
                    .foregroundStyle(c.opacity(0.15))
            }
        case .fibonacci:
            if d.anchors.count == 2 {
                let start = min(x(d.anchors[0]), x(d.anchors[1]))
                let end = max(window.upperBound, x(d.anchors[0]), x(d.anchors[1]))
                ForEach(Array(d.fibPrices.enumerated()), id: \.offset) { k, f in
                    RuleMark(xStart: .value("Bar", start), xEnd: .value("Bar", end), y: .value("Level", f.price))
                        .foregroundStyle(Color(hex: d.color, shade: k == 0 || k == 6 ? 0 : k).opacity(opacity)).lineStyle(stroke(d))
                }
            }
        }
    }

    /// A trend line between its points; a ray continues to the right edge, an extended line both ways.
    func linePoints(_ d: Drawing) -> [(x: Int, y: Double)] {
        guard d.anchors.count == 2 else { return [] }
        let x1 = x(d.anchors[0]), x2 = x(d.anchors[1]), y1 = d.anchors[0].price, y2 = d.anchors[1].price
        let r = window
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

    // MARK: lower panes

    var volumeChart: some View {
        let bars = computed.bars
        let maxV = window.compactMap { bars[$0].volume }.max() ?? 1
        return Chart {
            ForEach(window.filter { bars[$0].volume != nil }, id: \.self) { i in
                RectangleMark(x: .value("Bar", i), yStart: .value("Low", 0.0), yEnd: .value("High", bars[i].volume!), width: .fixed(barWidth))
                    .foregroundStyle(bars[i].close >= bars[i].open ? Color.green.opacity(0.5) : Color.red.opacity(0.5))
            }
            if let s = selected { RuleMark(x: .value("Bar", s)).foregroundStyle(.secondary.opacity(0.6)) }
        }
        .chartYScale(domain: 0...max(maxV, 1) * 1.05)
        .chartYAxis {
            // Only the top value: a 0 here would sit on the next pane's highest label.
            AxisMarks(position: .trailing, values: [maxV]) { v in
                AxisGridLine()
                AxisValueLabel { Self.axisLabel(v.as(Double.self).map { $0.formatted(.number.notation(.compactName)) }) }
            }
        }
        .modifier(SharedX(chart: self, labels: false))
    }

    func indicatorPane(_ o: IndicatorOutput) -> some View {
        let vals = window.flatMap { i in o.lines.compactMap { $0.values.indices.contains(i) ? $0.values[i] : nil } } + o.spec.levels
        let lo = vals.min() ?? 0, hi = vals.max() ?? 1
        let pad = max((hi - lo) * 0.08, abs(hi) * 0.01, 1e-6)
        return Chart {
            ForEach(computed.fills.filter { $0.pane == o.spec.id }) { f in fillMarks(f) }
            ForEach(o.spec.levels, id: \.self) { lv in
                RuleMark(y: .value("Level", lv)).foregroundStyle(.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            indicatorLines(o)
            if let s = selected { RuleMark(x: .value("Bar", s)).foregroundStyle(.secondary.opacity(0.6)) }
        }
        .chartYScale(domain: o.fixedRange ?? ((lo - pad)...(hi + pad)))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine()
                AxisValueLabel { Self.axisLabel(v.as(Double.self).map { $0.formatted(.number.precision(.fractionLength(0...1))) }) }
            }
        }
        .overlay(alignment: .topLeading) {
            Text(o.spec.label).font(.caption2).foregroundStyle(Color(hex: o.spec.color)).padding(2)
        }
        .modifier(SharedX(chart: self, labels: false))
    }

    // MARK: axes

    /// Every pane's y labels take the same width, so the plots line up bar for bar.
    static func axisLabel(_ text: String?) -> some View {
        Text(text ?? "").font(.caption2).lineLimit(1).minimumScaleFactor(0.6).frame(width: 40, alignment: .leading)
    }

    // MARK: x axis

    func dateLabel(_ d: Date) -> String {
        let iv = settings.interval
        if iv.isIntraday { return d.formatted(.dateTime.day().month().hour().minute()) }
        return d.formatted(iv == .mn1 ? .dateTime.month(.abbreviated).year() : .dateTime.day().month().year())
    }

    func tickLabel(_ d: Date, _ kind: TimeAxis.Label) -> String {
        switch kind {
        case .time: d.formatted(.dateTime.hour().minute())
        case .day: settings.interval.isIntraday ? d.formatted(.dateTime.weekday(.abbreviated).day()) : d.formatted(.dateTime.day().month(.abbreviated))
        case .month: d.formatted(.dateTime.month(.abbreviated))
        case .year: d.formatted(.dateTime.year())
        }
    }

    /// The same window, axis and touched bar in every pane.
    struct SharedX: ViewModifier {
        let chart: PriceChart
        var labels: Bool

        func body(content: Content) -> some View {
            let bars = chart.computed.bars
            let w = chart.window
            let ticks = chart.settings.style.timeless ? [] : TimeAxis.ticks(bars.map(\.time), visible: w, target: 4)
            content
                .chartXScale(domain: (Double(w.lowerBound) - 0.8)...(Double(max(w.upperBound, w.lowerBound + 1)) - 0.2))
                .chartXAxis {
                    AxisMarks(values: ticks.map(\.index)) { v in
                        AxisGridLine()
                        if labels, let i = v.as(Int.self), let t = ticks.first(where: { $0.index == i }), bars.indices.contains(i) {
                            AxisValueLabel(chart.tickLabel(bars[i].time, t.label))
                        }
                    }
                }
                .chartPlotStyle { $0.clipped() }
                .chartXSelection(value: Binding(get: { chart.selected }, set: { chart.selectedChanged($0) }))
        }
    }

    func selectedChanged(_ i: Int?) {
        selected = i.map { min(max($0, window.lowerBound), max(window.upperBound - 1, 0)) }
    }
}

/// Labels in their colours, wrapped over as many lines as they need.
struct FlowText: View {
    var items: [(String, Color)]
    var body: some View {
        items.reduce(Text("")) { acc, it in
            acc + Text(it.0).foregroundStyle(it.1) + Text("   ")
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Color {
    /// "#RRGGBB" (the Mac's colours); `shade` > 0 turns the hue for a spec's second line.
    init(hex: String, shade: Int = 0) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        let c = UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                        blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        guard shade > 0 else { self.init(uiColor: c); return }
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        self.init(hue: (h + 0.12 * Double(shade) + 0.05).truncatingRemainder(dividingBy: 1), saturation: max(sat, 0.6), brightness: max(b, 0.75))
    }
}
