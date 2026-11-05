// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Görünümün penceresinin ekranda görünüp görünmediğini bildirir (madde 459, `NSWindow.occlusionState`): pencere kapanınca,
/// küçültülünce, uygulama gizlenince, başka bir masaüstüne geçilince ya da tümüyle örtülünce `false`, yeniden görününce
/// `true`. Yalnızca değişiklikler bildirilir.
struct WindowVisibilityReader: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []
        private var reported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            guard let window else {
                report(false)
                return
            }
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report(false) }
                },
            ]
            update()
        }

        private func update() {
            report(window?.occlusionState.contains(.visible) == true)
        }

        private func report(_ visible: Bool) {
            guard reported != visible else { return }
            reported = visible
            onChange(visible)
        }
    }
}
