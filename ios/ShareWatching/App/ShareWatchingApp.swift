// SPDX-License-Identifier: Apache-2.0
// SharesWatch for iPhone and iPad: a companion to the Mac app that shares its data through the
// encrypted data file, the way KeePassXC's mobile apps share a password database.
import ShareWatchingCore
import SwiftUI
import UIKit

@main
struct ShareWatchingApp: App {
    @State private var model = PhoneModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .environment(model.sync)
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active:
                model.sync.syncSoon(after: 0.3)
                Task { await model.refreshQuotes() }
            case .background:
                // A change made just before leaving goes out now, in the time iOS gives to finish.
                model.saveNow()
                model.quality.saveNow()
                let task = UIApplication.shared.beginBackgroundTask(withName: "sync")
                Task {
                    await model.sync.syncNow()
                    UIApplication.shared.endBackgroundTask(task)
                }
            default: break
            }
        }
    }
}
