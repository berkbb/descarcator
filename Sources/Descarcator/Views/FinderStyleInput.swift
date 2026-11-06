// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Yol çubuğundaki bir klasöre bırakma (madde 131, Arhivar'ın yol çubuğu hedefleri): Finder öğeleri o klasöre, tarayıcıya
/// bırakılanlar gibi `AppModel.uploadDropped` ile yüklenir (onay ayarı, korunan klasör ve aynı ad denetimleri). Hedef
/// üzerindeyken vurgulanır.
struct PathBarDropTarget: ViewModifier {
    let model: AppModel
    let session: BrowserSession
    let folder: String
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 4).fill(targeted ? Color.accentColor.opacity(0.25) : Color.clear))
            .dropDestination(for: URL.self) { urls, _ in
                model.uploadDropped(urls, in: session, folder: folder)
            } isTargeted: { targeted = $0 }
    }
}

/// Kenar çubuğunda imlecin üzerinde durduğu Son satırını ⌫ ile kaldırır (madde 134, Arhivar'ın `RecentRemovalKey`'i).
///
/// Odak listede ya da başka bir yerdeyken de çalışmalı (satırın üzerine gelip ⌫), bu yüzden SwiftUI'ın odak tabanlı tuş
/// işleyicileri yerine pencereye gelen tuş olayları yoklanır. Yazı yazılırken (metin alanı düzenlenirken), bir sayfa ya da
/// başka bir pencere öndeyken ve imleç bir satırın üzerinde değilken olaya dokunulmaz.
@MainActor
final class RecentRemovalKey {
    var hovered: ConnectionHistory.Entry?
    private var monitor: Any?

    func install(_ remove: @escaping @MainActor (ConnectionHistory.Entry) -> Void) {
        uninstall()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Yerel olay izleyicisi ana iş parçacığında çağrılır; olay yalnızca tüketilip tüketilmediği söylenerek döner.
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let entry = self.hovered, let window = event.window,
                      Self.accepts(keyCode: event.keyCode, modifiers: event.modifierFlags, isKeyWindow: window.isKeyWindow,
                                   hasSheet: window.attachedSheet != nil, editingText: window.firstResponder is NSText) else { return false }
                remove(entry)
                self.hovered = nil
                return true
            }
            return consumed ? nil : event
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Niteleyicisiz ⌫, öndeki pencerede, sayfa yokken ve metin düzenlenmiyorken.
    static func accepts(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isKeyWindow: Bool, hasSheet: Bool, editingText: Bool) -> Bool {
        let held = modifiers.intersection([.command, .option, .control, .shift])
        return keyCode == KeyboardShortcutData.SpecialKey.delete.keyCode && held.isEmpty && isKeyWindow && !hasSheet && !editingText
    }
}
