// SPDX-License-Identifier: Apache-2.0
// SwiftUI has no scroll-wheel event on macOS: watch them with a local monitor, only while the
// pointer is over this view, without swallowing anything.
import AppKit
import SwiftUI

struct ScrollWheelMonitor: NSViewRepresentable {
    var onScroll: (CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let v = MonitorView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ v: MonitorView, context: Context) { v.onScroll = onScroll }

    final class MonitorView: NSView {
        var onScroll: ((CGFloat, CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, e.window == self.window,
                      self.bounds.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
                self.onScroll?(e.scrollingDeltaX, e.scrollingDeltaY)
                return e
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
