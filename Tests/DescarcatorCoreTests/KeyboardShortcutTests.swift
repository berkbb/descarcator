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

    /// Madde 241'de eklenen, varsayılan kısayolu olmayan menü komutları (Sunucuyla Yeniden Doğrula madde 500'de).
    static let withoutDefault: Set<ShortcutAction> = [
        .createTorrent, .duplicateConnection, .mount, .unmount, .resumeNow, .holdQueue, .pauseLater, .itemSpeedLimit,
        .alternativeSpeed, .sleepWhenDone, .copySource, .moveData, .saveTorrentFile, .shareTorrentFile, .verifyAgain,
        .removeCompleted, .clearList, .statistics, .help, .diagnosticReport,
    ]

    @Test func defaultsAreTheMenusShortcutsBeforeItem121() {
        #expect(Set(Self.previousMenu.keys).union(Self.withoutDefault) == Set(ShortcutAction.allCases))
        #expect(Set(Self.previousMenu.keys).isDisjoint(with: Self.withoutDefault))
        for action in ShortcutAction.allCases {
            #expect(action.defaultShortcut?.displayString == Self.previousMenu[action], "\(action)")
            if let shortcut = action.defaultShortcut {
                #expect(shortcut.hasRequiredModifier && shortcut.isKnownKey, "\(action)")
            }
        }
        // Varsayılanlar birbiriyle ve sabit kısayollarla çakışmaz; her komutun menüdeki adı ayrıdır.
        let bindings = ShortcutBindings()
        for action in ShortcutAction.allCases {
            if let shortcut = action.defaultShortcut { #expect(bindings.owner(of: shortcut, except: action) == nil, "\(action)") }
        }
        #expect(Set(ShortcutAction.allCases.map(\.titleKey)).count == ShortcutAction.allCases.count)
        #expect(bindings.isAllDefault)
    }

    /// Madde 241: kısayolu olmayan bir komut kısayol alır, bir komut kısayolsuz bırakılır (⇧⌘R boşalır); kısayolsuzluk
    /// `null` olarak saklanır ve gidip gelir, varsayılanı olmayan bir komut için saklanmaz; sıfırlamak varsayılanı getirir.
    @Test func commandsCanTakeAShortcutOrBeLeftWithoutOne() throws {
        var bindings = ShortcutBindings()
        #expect(bindings.shortcut(for: .createTorrent) == nil && bindings.isDefault(.createTorrent))
        let create = KeyboardShortcutData("t", option: true)
        #expect(bindings.check(create, for: .createTorrent) == .accepted)
        bindings.set(create, for: .createTorrent)
        #expect(bindings.shortcut(for: .createTorrent) == create && !bindings.isDefault(.createTorrent))
        #expect(bindings.check(create, for: .statistics) == .clashes(.action(.createTorrent)))

        bindings.set(nil, for: .reveal)
        #expect(bindings.shortcut(for: .reveal) == nil && !bindings.isDefault(.reveal) && !bindings.isAllDefault)
        let reveal = try #require(ShortcutAction.reveal.defaultShortcut)
        #expect(bindings.check(reveal, for: .statistics) == .accepted, "kaldırılan kısayol boşalır")
        bindings.set(nil, for: .statistics)  // varsayılanı yok: saklanmaz
        #expect(bindings.isDefault(.statistics) && bindings.cleared == ["reveal"])

        let data = try #require(bindings.encoded())
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""reveal":null"#), "\(text)")
        let decoded = ShortcutBindings.decode(data)
        #expect(decoded == bindings && decoded.shortcut(for: .reveal) == nil && decoded.shortcut(for: .createTorrent) == create)
        // Kısayolsuzluk ile aynı komutun kısayolu birlikte gelirse kısayol kazanır; varsayılanı olmayan komutun null'u atılır.
        let mixed = ShortcutBindings(overrides: ["pause": KeyboardShortcutData("p", option: true)], cleared: ["pause", "help", "zoomIn"])
        #expect(mixed.shortcut(for: .pause) == KeyboardShortcutData("p", option: true) && mixed.cleared == ["zoomIn"])

        var reset = decoded
        reset.reset(.reveal)
        #expect(reset.shortcut(for: .reveal) == reveal && reset.isDefault(.reveal))
        reset.resetAll()
        #expect(reset.isAllDefault && reset.cleared.isEmpty && reset.overrides.isEmpty)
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
        #expect(decoded.shortcut(for: .disconnect)?.displayString == "⌥⌘J")
        #expect(decoded.shortcut(for: .enclosingFolder)?.displayString == "⌃⌘↓")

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
