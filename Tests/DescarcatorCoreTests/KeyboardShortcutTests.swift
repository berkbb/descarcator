// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 121: değiştirilebilen menü kısayolları. Varsayılanlar madde 121'den önceki menülerle birebir aynıdır (bir
/// varsayılan yanlışlıkla değişirse tablo yakalar); çakışma diğer komutu ya da sabit kısayolu adıyla bulur; saklanan
/// değerler gidip gelir, eski ya da yeni sürümlerin değerleri güvenle okunur.
@Suite struct KeyboardShortcutTests {
    /// Madde 121'den önce `AppCommands`'ta yazılı olan kısayollar (⌃⌥⇧⌘ sırasıyla); Finder'da Göster ve Aç madde 122'de
    /// eklendi.
    static let previousMenu: [ShortcutAction: String] = [
        .addLinks: "⌘N", .openTorrent: "⌘O", .newBrowserWindow: "⇧⌘N", .newConnection: "⌘K", .editConnection: "⌘E",
        .disconnect: "⌘Y", .resume: "⌘R", .pause: "⌘.", .resumeAll: "⌥⌘R", .pauseAll: "⌥⌘.", .remove: "⌘⌫",
        .removeAndTrash: "⌥⌘⌫", .back: "⌘[", .forward: "⌘]", .enclosingFolder: "⌘↑", .messageLog: "⌥⌘L",
        .appLog: "⌥⇧⌘L", .transferHistory: "⇧⌘H", .inspector: "⌘I", .showHiddenFiles: "⇧⌘.",
        .reveal: "⇧⌘R", .openSelection: "⌘↓",
    ]

    @Test func defaultsAreTheMenusShortcutsBeforeItem121() {
        #expect(Set(Self.previousMenu.keys) == Set(ShortcutAction.allCases))
        for action in ShortcutAction.allCases {
            #expect(action.defaultShortcut.displayString == Self.previousMenu[action], "\(action)")
            #expect(action.defaultShortcut.hasRequiredModifier && action.defaultShortcut.isKnownKey, "\(action)")
        }
        // Varsayılanlar birbiriyle ve sabit kısayollarla çakışmaz.
        let bindings = ShortcutBindings()
        for action in ShortcutAction.allCases {
            #expect(bindings.owner(of: action.defaultShortcut, except: action) == nil, "\(action)")
        }
        #expect(bindings.isAllDefault)
    }

    @Test func clashesNameTheOtherCommandAndAModifierIsRequired() {
        var bindings = ShortcutBindings()
        // Başka bir komutun varsayılanı, sabit macOS kısayolu ve Hızlı Bakış'ın Boşluk'u adıyla.
        #expect(bindings.check(KeyboardShortcutData("n"), for: .openTorrent) == .clashes(.action(.addLinks)))
        #expect(bindings.check(KeyboardShortcutData("q"), for: .disconnect) == .clashes(.fixed(.quit)))
        #expect(bindings.check(KeyboardShortcutData(","), for: .disconnect) == .clashes(.fixed(.settings)))
        #expect(bindings.check(KeyboardShortcutData("w"), for: .disconnect) == .clashes(.fixed(.closeWindow)))
        #expect(bindings.check(KeyboardShortcutData("h", option: true), for: .transferHistory) == .clashes(.fixed(.hideOthers)))
        #expect(ShortcutOwner.fixed(.quit).titleKey == .shortcutFixedQuit)
        #expect(ShortcutOwner.action(.addLinks).titleKey == .menuAddLinks)
        // Niteleyicisiz ya da yalnızca ⇧'li tuş ve tanınmayan tuş reddedilir (Boşluk da: Hızlı Bakış'ınki sabittir).
        #expect(bindings.check(KeyboardShortcutData("j", command: false), for: .disconnect) == .needsModifier)
        #expect(bindings.check(KeyboardShortcutData("j", command: false, shift: true), for: .disconnect) == .needsModifier)
        #expect(bindings.check(KeyboardShortcutData(.space, command: false), for: .disconnect) == .needsModifier)
        #expect(bindings.check(KeyboardShortcutData("ab"), for: .disconnect) == .needsModifier)
        // Kendi kısayolu ve boş bir bileşim kabul edilir; ⌥ ya da ⌃ de yeter.
        #expect(bindings.check(KeyboardShortcutData("y"), for: .disconnect) == .accepted)
        #expect(bindings.check(KeyboardShortcutData("j", command: false, control: true), for: .disconnect) == .accepted)
        // Değişen kısayol eskisini boşaltır, yenisi çakışır.
        bindings.set(KeyboardShortcutData("j", option: true), for: .disconnect)
        #expect(bindings.check(KeyboardShortcutData("y"), for: .appLog) == .accepted)
        #expect(bindings.check(KeyboardShortcutData("j", option: true), for: .appLog) == .clashes(.action(.disconnect)))
    }

    @Test func overridesRoundTripAndUnknownValuesDecodeSafely() throws {
        var bindings = ShortcutBindings()
        bindings.set(KeyboardShortcutData("j", option: true), for: .disconnect)
        bindings.set(KeyboardShortcutData(.downArrow, control: true), for: .enclosingFolder)
        bindings.set(KeyboardShortcutData("N"), for: .addLinks)  // varsayılanın kendisi: saklanmaz
        #expect(bindings.overrides.count == 2)
        #expect(bindings.isDefault(.addLinks) && !bindings.isDefault(.disconnect))
        let decoded = ShortcutBindings.decode(bindings.encoded())
        #expect(decoded == bindings)
        #expect(decoded.shortcut(for: .disconnect).displayString == "⌥⌘J")
        #expect(decoded.shortcut(for: .enclosingFolder).displayString == "⌃⌘↓")

        // Daha yeni bir sürümün komutu korunur ama kullanılmaz; eksik niteleyiciler kapalı sayılır; tanınmayan tuş,
        // niteleyicisiz değer, yanlış türde değer ve varsayılanın aynısı atılır.
        let stored = #"""
        {"zoomIn": {"key": "=", "command": true},
         "pause": {"key": "p", "control": true},
         "resume": {"key": "F13", "command": true},
         "inspector": {"key": "i"},
         "messageLog": "⌥⌘L",
         "remove": {"key": "delete", "command": true},
         "appLog": {"key": "l", "command": true, "shift": true, "option": true, "control": true, "future": 1}}
        """#
        let read = ShortcutBindings.decode(Data(stored.utf8))
        #expect(read.overrides.keys.sorted() == ["appLog", "pause", "zoomIn"])
        #expect(read.shortcut(for: .pause) == KeyboardShortcutData("p", command: false, control: true))
        #expect(read.shortcut(for: .resume) == ShortcutAction.resume.defaultShortcut)
        #expect(read.shortcut(for: .inspector) == ShortcutAction.inspector.defaultShortcut)
        #expect(read.shortcut(for: .appLog) == KeyboardShortcutData("l", shift: true, option: true, control: true))
        // Tümünü sıfırlamak bilinen komutları siler, daha yeni sürümünkini korur.
        var reset = read
        reset.resetAll()
        #expect(reset.isAllDefault && reset.overrides.keys.sorted() == ["zoomIn"])
        // Bozuk ya da başka biçimde veri boş sayılır.
        #expect(ShortcutBindings.decode(Data("[1, 2]".utf8)) == ShortcutBindings())
        #expect(ShortcutBindings.decode(Data("not json".utf8)) == ShortcutBindings())
        #expect(ShortcutBindings.decode(nil) == ShortcutBindings())
    }
}
