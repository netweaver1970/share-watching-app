// SPDX-License-Identifier: Apache-2.0
// Extra chart windows: one symbol each, or linked to whatever the main window shows. The app
// remembers which are open and reopens them at the next launch.
import ShareWatchingCore
import SwiftUI

struct ChartWindow: View {
    /// Shown in a window that follows the main window's selection.
    static let follow = "@follow"
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var instrumentID: String? { target == Self.follow ? model.selectedInstrumentID : target }

    var body: some View {
        NavigationStack {
            if let id = instrumentID, let inst = model.instrument(id) {
                ChartScreen(instrument: inst).id(inst.id)
            } else {
                ContentUnavailableView(target == Self.follow ? "Pick a symbol in the main window" : "Pick a symbol",
                                       systemImage: "chart.xyaxis.line",
                                       description: Text("Choose one with the symbol menu in this window's toolbar."))
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button { target = Self.follow } label: { Label("Follow the Main Window", systemImage: "link") }
                    Divider()
                    ForEach(model.knownInstruments) { i in
                        Button { target = i.id } label: { Text("\(i.symbol)  \(i.name)") }
                    }
                } label: {
                    Label(target == Self.follow ? "Linked to the main window" : "Symbol",
                          systemImage: target == Self.follow ? "link" : "list.bullet")
                }
                .help(target == Self.follow ? "Shows what the main window shows" : "Choose the symbol, or link this window to the main window")
            }
        }
        .frame(minWidth: 700, minHeight: 460)
        .onAppear { if let t = target, !model.data.chartWindows.contains(t) { model.data.chartWindows.append(t) } }
        .onChange(of: target) { old, new in
            model.data.chartWindows.removeAll { $0 == old }
            if let new, !model.data.chartWindows.contains(new) { model.data.chartWindows.append(new) }
        }
        .onDisappear {
            guard !AppDelegate.terminating else { return }
            model.data.chartWindows.removeAll { $0 == target }
        }
    }
}

/// File → New Chart Window: commands can't read the environment directly.
struct NewChartWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppModel.self) private var model
    var body: some View {
        Button("New Chart Window") { openWindow(id: "chart", value: model.selectedInstrumentID ?? ChartWindow.follow) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        Button("New Linked Chart Window") { openWindow(id: "chart", value: ChartWindow.follow) }
    }
}
