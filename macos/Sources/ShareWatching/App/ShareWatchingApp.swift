// SPDX-License-Identifier: Apache-2.0
import AppKit
import ShareWatchingCore
import SwiftUI

@main
struct ShareWatchingApp: App {
    @State private var model = AppModel(store: AppDataStore(directory: ShareWatchingApp.dataDirectory),
                                            cache: BarCache(directory: ShareWatchingApp.dataDirectory?.appendingPathComponent("bars", isDirectory: true)))

    /// `--data-dir <folder>`: keep the settings, watchlists and portfolio there instead of in
    /// Application Support (for testing, or a second set of data).
    static var dataDirectory: URL? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--data-dir"), a.indices.contains(i + 1) else { return nil }
        return URL(fileURLWithPath: (a[i + 1] as NSString).expandingTildeInPath, isDirectory: true)
    }
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("showContext") private var showContext = false
    @AppStorage("inspectorTab") private var inspectorTab = "context"

    var body: some Scene {
        Window("Share Watching", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Symbol…") { model.showSearch = true }
                    .keyboardShortcut("k", modifiers: .command)
                NewChartWindowButton().environment(model)
            }
            CommandGroup(after: .sidebar) {
                Button(showContext && inspectorTab == "context" ? "Hide Context" : "Show Context") {
                    let open = !(showContext && inspectorTab == "context")
                    inspectorTab = "context"
                    showContext = open
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                Button("Edit Indicators") {
                    inspectorTab = "indicators"
                    showContext = true
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                Button("Edit Triggers") {
                    inspectorTab = "triggers"
                    showContext = true
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
                Picker("Chart Style", selection: model.chartBinding(model.selectedInstrumentID).style) {
                    ForEach(Array(ChartStyle.allCases.enumerated()), id: \.element) { k, st in
                        if k < 9 {
                            Text(st.rawValue).tag(st).keyboardShortcut(KeyEquivalent(Character("\(k + 1)")), modifiers: [.command, .control])
                        } else {
                            Text(st.rawValue).tag(st)
                        }
                    }
                }
            }
            CommandMenu("Draw") {
                ForEach(DrawTool.allCases) { t in
                    Button(t.rawValue) { model.drawTool = t }
                }
                Divider()
                Button("Cancel Drawing") { model.drawTool = nil }.disabled(model.drawTool == nil)
                Button("Drawings…") {
                    inspectorTab = "drawings"
                    showContext = true
                }
            }
            CommandMenu("Market") {
                Button("Refresh Quotes") { Task { await model.refreshQuotes(force: true) } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Show Portfolio") { model.selection = .portfolio }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Trade…") { model.selection = .trade }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                DataBrowserButton()
            }
        }

        Window("Data Browser", id: "data-browser") {
            DataBrowser().environment(model)
        }
        .defaultSize(width: 900, height: 640)

        WindowGroup("Chart", id: "chart", for: String.self) { $target in
            ChartWindow(target: $target)
                .environment(model)
        }
        .defaultSize(width: 1000, height: 680)

        MenuBarExtra(isInserted: Binding(get: { model.needsBackground },
                                         set: { on in
            // SwiftUI writes this back while drawing the scene; only a real removal (the user
            // dragging the item off the menu bar) should change anything, or the write loops.
            if !on && model.needsBackground {
                model.data.keepRunningForAlerts = false
                model.alertsChanged()
            }
        })) {
            MenuBarContent().environment(model)
        } label: {
            Image(systemName: model.data.alertEvents.first.map { Date.now.timeIntervalSince($0.date) < 3_600 } == true
                  ? "bell.badge" : "chart.line.uptrend.xyaxis")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .frame(width: 860, height: 620)
        }
    }
}

/// A SwiftPM executable starts as a background process; make it a regular foreground app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by the model: true while enabled alerts should keep being checked with no window open.
    nonisolated(unsafe) static var keepRunning = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Set while quitting: windows closing then are still part of the layout to restore.
    nonisolated(unsafe) static var terminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.terminating = true
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Self.keepRunning }
}

struct DataBrowserButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Data Browser…") { openWindow(id: "data-browser") }
            .keyboardShortcut("d", modifiers: [.command, .option])
    }
}
