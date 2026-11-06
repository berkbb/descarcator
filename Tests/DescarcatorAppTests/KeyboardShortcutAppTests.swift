// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 121: değiştirilen kısayollar ayarlarda saklanır ve menü komutları onları kullanır (gerçek bir `NSMenu`'de, tuş
/// olayı gönderilmeden); Ayarlar › Kısayollar üç dilde Ayarlar penceresinin genişliğinde düzenlenir.
@Suite struct KeyboardShortcutAppTests {
    /// Ayarlar yeniden açılınca değişiklik kalır, Tüm Ayarları Sıfırla siler; `AppCommands` her komutu kendi eylemiyle
    /// bağlar ve yazılı bir kısayol kalmamıştır.
    @MainActor @Test func overridesPersistAndEveryMenuCommandUsesItsAction() throws {
        let store = try TestDefaults("DescarcatorShortcuts")
        defer { store.remove() }
        let bundle = Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main
        let settings = AppSettings(defaults: store.defaults, bundle: bundle)
        #expect(settings.shortcutBindings.isAllDefault)
        settings.shortcutBindings.set(KeyboardShortcutData("j", option: true), for: .disconnect)
        let reopened = AppSettings(defaults: store.defaults, bundle: bundle)
        #expect(reopened.shortcutBindings.shortcut(for: .disconnect)?.displayString == "⌥⌘J")
        #expect(reopened.shortcutBindings.shortcut(for: .disconnect)?.keyboardShortcut == KeyboardShortcut("j", modifiers: [.command, .option]))
        #expect(ShortcutAction.remove.defaultShortcut?.keyboardShortcut == KeyboardShortcut(.delete, modifiers: .command))
        #expect(ShortcutAction.enclosingFolder.defaultShortcut?.keyboardShortcut == KeyboardShortcut(.upArrow, modifiers: .command))
        // Madde 241: kısayolsuz bırakılan komut ayarlar yeniden açılınca da kısayolsuzdur.
        reopened.shortcutBindings.set(nil, for: .reveal)
        #expect(AppSettings(defaults: store.defaults, bundle: bundle).shortcutBindings.shortcut(for: .reveal) == nil)
        reopened.resetAll()
        #expect(AppSettings(defaults: store.defaults, bundle: bundle).shortcutBindings.isAllDefault)

        let source = try String(contentsOf: packageRoot.appendingPathComponent("Sources/Descarcator/DescarcatorApp.swift"), encoding: .utf8)
        for action in ShortcutAction.allCases {
            #expect(source.components(separatedBy: ".keyboardShortcut(.\(action.rawValue), settings)").count == 2, "\(action)")
        }
        #expect(!source.contains(".keyboardShortcut(\""))
        #expect(!source.contains("modifiers: ["))
        #expect(!source.contains("modifiers: .command"))
    }

    /// `keyboardShortcut(_:_:)` gerçek bir menüde: varsayılan, değiştirilen ve ⌫'li kısayol menü öğesinin tuşu olur.
    @Test func menuItemsTakeTheEffectiveShortcut() async {
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runShortcutMenu() }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    @Test(arguments: ["tr", "en", "ro"])
    func shortcutSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(90)
            let code = await MainActor.run { WindowLayoutHarness.runShortcutSettings(language: language, widths: [520, 600]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

/// Menüde üç komut: Bağlantı Ekle, Listeden Kaldır ve (madde 241) varsayılan kısayolu olmayan, `ClearListButton` gibi bir
/// görünümün içindeki İstatistikler; uygulamanın menüsündeki gibi bağlanmış.
private struct ShortcutMenuCommands: View {
    let settings: AppSettings

    var body: some View {
        Button(settings.t(.menuAddLinks)) {}
            .keyboardShortcut(.addLinks, settings)
        Button(settings.t(.menuRemove)) {}
            .keyboardShortcut(.remove, settings)
        WrappedMenuButton(title: settings.t(.menuStatistics))
            .keyboardShortcut(.statistics, settings)
    }
}

private struct WrappedMenuButton: View {
    let title: String

    var body: some View {
        Button(title) {}
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 2 ayarlar açılamadı; 40 varsayılan; 41 değiştirilen; 42 sıfırlanan kısayol menüde değil; 43 kaldırılan
    /// kısayol menüde.
    static func runShortcutMenu() -> Int32 {
        withLogModel(language: "en") { _, settings in
            func items() -> [NSMenuItem] {
                let menu = NSHostingMenu(rootView: ShortcutMenuCommands(settings: settings))
                menu.update()
                return menu.items
            }
            func describe(_ items: [NSMenuItem]) -> String {
                items.map { "\($0.title) '\($0.keyEquivalent)' \($0.keyEquivalentModifierMask.rawValue)" }.joined(separator: ", ")
            }
            // SwiftUI'nin `.delete`'i menüde U+0008 (AppKit'in NSBackspaceCharacter'ı) ya da U+007F olabilir.
            let backspace: Set<String> = [String(UnicodeScalar(8)), String(UnicodeScalar(127))]
            var menu = items()
            guard menu.count == 3, menu[0].keyEquivalent == "n", menu[0].keyEquivalentModifierMask == [.command],
                  backspace.contains(menu[1].keyEquivalent), menu[1].keyEquivalentModifierMask == [.command],
                  menu[2].keyEquivalent.isEmpty else {
                FileHandle.standardError.write(Data("default: \(describe(menu))\n".utf8))
                return 40
            }
            settings.shortcutBindings.set(KeyboardShortcutData("j", option: true), for: .addLinks)
            settings.shortcutBindings.set(KeyboardShortcutData(.delete, shift: true), for: .remove)
            settings.shortcutBindings.set(KeyboardShortcutData("t", option: true), for: .statistics)
            menu = items()
            guard menu.count == 3, menu[0].keyEquivalent == "j", menu[0].keyEquivalentModifierMask == [.command, .option],
                  backspace.contains(menu[1].keyEquivalent), menu[1].keyEquivalentModifierMask == [.command, .shift],
                  menu[2].keyEquivalent == "t", menu[2].keyEquivalentModifierMask == [.command, .option] else {
                FileHandle.standardError.write(Data("override: \(describe(menu))\n".utf8))
                return 41
            }
            // Madde 241: kısayolsuz bırakılan komutun menüde tuşu yoktur.
            settings.shortcutBindings.set(nil, for: .addLinks)
            menu = items()
            guard menu.count == 3, menu[0].keyEquivalent.isEmpty else {
                FileHandle.standardError.write(Data("none: \(describe(menu))\n".utf8))
                return 43
            }
            settings.shortcutBindings.resetAll()
            menu = items()
            guard menu.first?.keyEquivalent == "n", menu.first?.keyEquivalentModifierMask == [.command] else {
                FileHandle.standardError.write(Data("reset: \(describe(menu))\n".utf8))
                return 42
            }
            return 0
        }
    }

    /// Ayarlar › Kısayollar varsayılanlarla, değiştirilmiş kısayollar ve kayıttaki bir komutla (çakışma uyarısı en uzun
    /// adlarla). - Returns: 0 başarı; 6 genişliği aştı ya da boş.
    static func runShortcutSettings(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { model, settings in
            for state in ["defaults", "changed"] {
                var view = AnyView(ShortcutSettings().environment(model).environment(settings))
                if state == "changed" {
                    settings.shortcutBindings.set(KeyboardShortcutData("l", shift: true, option: true, control: true), for: .removeAndTrash)
                    settings.shortcutBindings.set(KeyboardShortcutData(.pageDown, control: true), for: .enclosingFolder)
                    // Madde 241: kısayolsuz bir komut ve sonradan kısayol alan bir komut.
                    settings.shortcutBindings.set(nil, for: .reveal)
                    settings.shortcutBindings.set(KeyboardShortcutData("t", shift: true, option: true, control: true), for: .diagnosticReport)
                    let warning = settings.t(.shortcutsClash, KeyboardShortcutData("q").displayString, settings.t(.shortcutFixedQuit))
                    view = AnyView(ShortcutSettings(recording: .removeAndTrash, warning: warning).environment(model).environment(settings))
                }
                for width in widths {
                    let code = fitsWidth(view, width: width, height: 2_400, minimumHeight: 200,
                                         name: "\(language)-settings-shortcuts-\(state)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}
