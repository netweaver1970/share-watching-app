// SPDX-License-Identifier: Apache-2.0
import AppKit
import ShareWatchingCore
import SwiftUI

@main
struct ShareWatchingApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Share Watching") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Symbol…") { model.showSearch = true }
                    .keyboardShortcut("k", modifiers: .command)
            }
            CommandMenu("Market") {
                Button("Refresh Quotes") { Task { await model.refreshQuotes() } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Show Portfolio") { model.selection = .portfolio }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .frame(width: 860, height: 620)
        }
    }
}

/// A SwiftPM executable starts as a background process; make it a regular foreground app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
