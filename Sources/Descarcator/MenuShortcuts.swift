// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import SwiftUI

/// Değiştirilebilen menü kısayolları (madde 121): çekirdekteki `KeyboardShortcutData`'nın SwiftUI ve AppKit karşılıkları.
extension KeyboardShortcutData {
    /// Menü komutunun `KeyboardShortcut`'ı; tanınmayan tuşta nil (komut kısayolsuz kalır).
    var keyboardShortcut: KeyboardShortcut? {
        let equivalent: KeyEquivalent
        if let special {
            equivalent = switch special {
            case .delete: .delete
            case .forwardDelete: .deleteForward
            case .upArrow: .upArrow
            case .downArrow: .downArrow
            case .leftArrow: .leftArrow
            case .rightArrow: .rightArrow
            case .return: .return
            case .tab: .tab
            case .space: .space
            case .home: .home
            case .end: .end
            case .pageUp: .pageUp
            case .pageDown: .pageDown
            }
        } else {
            guard isKnownKey, let character = key.first else { return nil }
            equivalent = KeyEquivalent(character)
        }
        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: modifiers)
    }

    /// Kaydedicinin okuduğu tuş: özel tuşlar tuş koduyla, ötekiler hiçbir niteleyici uygulanmamış karakterle (⇧⌘. "."
    /// olarak okunur, ">" değil; menüdeki kısayol da böyle eşleşir). İşlev tuşları ve tanınmayan tuşlar nil.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command), shift = flags.contains(.shift)
        let option = flags.contains(.option), control = flags.contains(.control)
        if let special = SpecialKey(keyCode: event.keyCode) {
            self.init(special, command: command, shift: shift, option: option, control: control)
            return
        }
        guard let characters = event.characters(byApplyingModifiers: []), characters.count == 1,
              let scalar = characters.unicodeScalars.first, !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        self.init(characters, command: command, shift: shift, option: option, control: control)
        guard isKnownKey else { return nil }
    }
}

extension View {
    /// Menü komutunun kısayolu: kullanıcının seçtiği ya da varsayılanı (Ayarlar › Kısayollar); kısayolsuz bırakılan ya da
    /// varsayılanı olmayan komutta yok (madde 241).
    func keyboardShortcut(_ action: ShortcutAction, _ settings: AppSettings) -> some View {
        keyboardShortcut(settings.shortcutBindings.shortcut(for: action)?.keyboardShortcut)
    }
}
