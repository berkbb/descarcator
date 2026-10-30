// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import QuickLookUI
import SwiftUI

/// Görünüm › Hızlı Bakış (madde 66), kısayolu Boşluk (değiştiricisiz). Aktarım listesinde seçili biten indirmeleri,
/// tarayıcıda seçili dosyayı gösterir; açıksa kapatır.
struct QuickLookCommand: View {
    let model: AppModel
    let settings: AppSettings
    /// Öndeki tarayıcı penceresinin oturumu (madde 37); nil: ana pencere.
    var focused: BrowserSession?

    var body: some View {
        Button(settings.t(.menuQuickLook)) {
            // Pencereye verilen Boşluk'u kimse almadıysa AppKit menüyü yeniden dener (`NSWindow.keyDown`): yok sayılır.
            guard !QuickLookKeys.isDeliveringToWindow else { return }
            model.toggleQuickLook(focused: focused)
        }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!model.canToggleQuickLook(focused: focused))
            .accessibilityIdentifier("descarcator.menu.quickLook")
    }
}

/// Boşluk'un menü kısayolu yalnızca ana pencerenin listelerinde çalışır.
///
/// AppKit tuşu ilk yanıtlayıcıya göndermeden önce menü kısayollarına bakar; değiştiricisiz bir kısayol böylece her
/// pencerede Boşluk'u alabilir. 2026-10-27'de macOS 27'de denendi: odaktaki düğme (Tam Klavye Erişimi) ve başka
/// pencerelerin tabloları tuşu menüye kaptırır; odaktaki metin alanı (arama, ad değiştirme; alan düzenleyicisi
/// `NSTextView`) yalnızca penceresi anahtar pencereyken menüden önce alır, anahtar olmayan pencerede menü çalar. Yerel
/// olay izleyicisi bu yüzden Boşluk'u, ana pencerede sayfa açık değilken bir tablo (aktarım listesi, tarayıcı, kenar
/// çubuğu) odakta olmadıkça doğrudan pencereye verir: `NSWindow.sendEvent` tuşu ilk yanıtlayıcının `keyDown`'una
/// iletir (metin alanında giriş yöntemleri dahil, menü kısayolu aranmadan sonra AppKit'in de izlediği yol). Hızlı Bakış
/// paneline (`QLPreviewPanel`) basılan Boşluk paneli kapatır: menüden ya da panelin temsilcisinden
/// (`QuickLookPanelController`, madde 89).
enum QuickLookKeys {
    @MainActor private static var monitor: Any?
    /// Boşluk şu anda doğrudan pencereye veriliyor. İlk yanıtlayıcı tuşu almazsa `NSWindow.keyDown` menü kısayollarını
    /// yeniden dener (2026-10-27'de denendi); Hızlı Bakış komutu bu sırada bir şey yapmaz.
    @MainActor private(set) static var isDeliveringToWindow = false

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard bypassesMenus(event), let window = event.window else { return event }
            isDeliveringToWindow = true
            defer { isDeliveringToWindow = false }
            window.sendEvent(event)
            return nil
        }
    }

    static func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Değiştiricisiz Boşluk.
    static func isPlainSpace(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 49
            && event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty
    }

    /// true: Boşluk menü kısayollarını atlayıp doğrudan penceresine (ilk yanıtlayıcısına) gider.
    static func bypassesMenus(_ event: NSEvent) -> Bool {
        guard isPlainSpace(event), let window = event.window else { return false }
        if window is QLPreviewPanel { return false }
        let isMainWindow = window.identifier?.rawValue == WindowID.main
        return !(isMainWindow && window.attachedSheet == nil && window.firstResponder is NSTableView)
    }
}
