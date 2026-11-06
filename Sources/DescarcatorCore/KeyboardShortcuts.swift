// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Bir menü kısayolu (madde 121): tuş ve niteleyiciler. Arhivar ve Copiator'daki `KeyboardShortcutData`'nın karşılığı;
/// AppKit ve SwiftUI'den bağımsızdır (uygulama `KeyEquivalent`'e çevirir).
///
/// `key` tek bir karakterdir ("n", ".", "[") ya da `SpecialKey`'in adıdır ("delete", "upArrow"). Kayıtlı değer eksik
/// alanlarla da okunur (eksik niteleyici kapalı sayılır); tanınmayan bir tuş okunmaz.
public struct KeyboardShortcutData: Codable, Hashable, Sendable {
    /// Karakter üretmeyen ya da görünmeyen tuşlar.
    public enum SpecialKey: String, CaseIterable, Sendable {
        case delete, forwardDelete, upArrow, downArrow, leftArrow, rightArrow, `return`, tab, space, home, end, pageUp, pageDown

        /// Menülerdeki simge.
        public var symbol: String {
            switch self {
            case .delete: "⌫"
            case .forwardDelete: "⌦"
            case .upArrow: "↑"
            case .downArrow: "↓"
            case .leftArrow: "←"
            case .rightArrow: "→"
            case .return: "↩"
            case .tab: "⇥"
            case .space: "␣"
            case .home: "↖"
            case .end: "↘"
            case .pageUp: "⇞"
            case .pageDown: "⇟"
            }
        }

        /// macOS sanal tuş kodu (`NSEvent.keyCode`), kaydedicinin okuduğu.
        public var keyCode: UInt16 {
            switch self {
            case .delete: 51
            case .forwardDelete: 117
            case .upArrow: 126
            case .downArrow: 125
            case .leftArrow: 123
            case .rightArrow: 124
            case .return: 36
            case .tab: 48
            case .space: 49
            case .home: 115
            case .end: 119
            case .pageUp: 116
            case .pageDown: 121
            }
        }

        public init?(keyCode: UInt16) {
            guard let key = Self.allCases.first(where: { $0.keyCode == keyCode }) else { return nil }
            self = key
        }
    }

    public var key: String
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(_ key: String, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key.count == 1 ? key.lowercased() : key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public init(_ special: SpecialKey, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.init(special.rawValue, command: command, shift: shift, option: option, control: control)
    }

    private enum CodingKeys: String, CodingKey { case key, command, shift, option, control }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try container.decode(String.self, forKey: .key),
                  command: try container.decodeIfPresent(Bool.self, forKey: .command) ?? false,
                  shift: try container.decodeIfPresent(Bool.self, forKey: .shift) ?? false,
                  option: try container.decodeIfPresent(Bool.self, forKey: .option) ?? false,
                  control: try container.decodeIfPresent(Bool.self, forKey: .control) ?? false)
        guard isKnownKey else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "unknown key")
        }
    }

    /// Özel tuş, değilse nil (karakter tuşu).
    public var special: SpecialKey? { SpecialKey(rawValue: key) }

    /// Tek bir görünür karakter ya da bilinen bir özel tuş.
    public var isKnownKey: Bool {
        if special != nil { return true }
        guard key.count == 1, let scalar = key.unicodeScalars.first else { return false }
        return !CharacterSet.whitespacesAndNewlines.contains(scalar) && !CharacterSet.controlCharacters.contains(scalar)
    }

    /// Menü kısayolu ⌘, ⌥ ya da ⌃ ister: niteleyicisiz (ya da yalnızca ⇧'li) bir tuş yazı yazarken menüyü tetiklerdi.
    public var hasRequiredModifier: Bool { command || option || control }

    /// macOS menülerindeki sırayla: ⌃⌥⇧⌘ ve tuş.
    public var displayString: String {
        var text = ""
        if control { text += "⌃" }
        if option { text += "⌥" }
        if shift { text += "⇧" }
        if command { text += "⌘" }
        return text + (special?.symbol ?? key.uppercased())
    }
}

/// Ayarlar › Kısayollar'da değiştirilebilen menü komutları (madde 121). Varsayılanlar bugünkü kısayollardır; hiçbiri
/// değiştirilmedi (Arhivar ile ⌘Y ve Uygulama Günlüğü farkı kullanıcının kararıdır, roadmap).
public enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case addLinks, openTorrent, newBrowserWindow, newConnection, editConnection, disconnect
    case resume, pause, resumeAll, pauseAll, remove, removeAndTrash, reveal
    case back, forward, enclosingFolder, openSelection
    case messageLog, appLog, transferHistory
    case inspector, showHiddenFiles

    public var id: String { rawValue }

    /// Menüdeki adıyla aynı metin.
    public var titleKey: LKey {
        switch self {
        case .addLinks: .menuAddLinks
        case .openTorrent: .menuOpenTorrent
        case .newBrowserWindow: .menuNewBrowserWindow
        case .newConnection: .menuNewConnection
        case .editConnection: .menuEditConnection
        case .disconnect: .browserDisconnect
        case .resume: .menuResume
        case .pause: .menuPause
        case .resumeAll: .menuResumeAll
        case .pauseAll: .menuPauseAll
        case .remove: .menuRemove
        case .removeAndTrash: .menuRemoveAndTrash
        case .reveal: .menuReveal
        case .back: .browserBack
        case .forward: .browserForward
        case .enclosingFolder: .browserUp
        case .openSelection: .browserOpen
        case .messageLog: .menuMessageLog
        case .appLog: .menuAppLog
        case .transferHistory: .menuTransferHistory
        case .inspector: .menuInspector
        case .showHiddenFiles: .browserShowHidden
        }
    }

    public var defaultShortcut: KeyboardShortcutData {
        switch self {
        case .addLinks: KeyboardShortcutData("n")
        case .openTorrent: KeyboardShortcutData("o")
        case .newBrowserWindow: KeyboardShortcutData("n", shift: true)
        case .newConnection: KeyboardShortcutData("k")
        case .editConnection: KeyboardShortcutData("e")
        case .disconnect: KeyboardShortcutData("y")
        case .resume: KeyboardShortcutData("r")
        case .pause: KeyboardShortcutData(".")
        case .resumeAll: KeyboardShortcutData("r", option: true)
        case .pauseAll: KeyboardShortcutData(".", option: true)
        case .remove: KeyboardShortcutData(.delete)
        case .removeAndTrash: KeyboardShortcutData(.delete, option: true)
        // Madde 122: Finder ve Arhivar'daki gibi ⇧⌘R ve ⌘↓.
        case .reveal: KeyboardShortcutData("r", shift: true)
        case .back: KeyboardShortcutData("[")
        case .forward: KeyboardShortcutData("]")
        case .enclosingFolder: KeyboardShortcutData(.upArrow)
        case .openSelection: KeyboardShortcutData(.downArrow)
        case .messageLog: KeyboardShortcutData("l", option: true)
        case .appLog: KeyboardShortcutData("l", shift: true, option: true)
        case .transferHistory: KeyboardShortcutData("h", shift: true)
        case .inspector: KeyboardShortcutData("i")
        case .showHiddenFiles: KeyboardShortcutData(".", shift: true)
        }
    }
}

/// Değiştirilemeyen kısayollar: uygulamanın değiştiricisiz Boşluk'u (Hızlı Bakış, `QuickLookKeys` buna dayanır) ve
/// macOS'in uygulama, pencere ve düzen komutları. Ayarlar listeler; kaydedici bunlarla çakışmayı adıyla reddeder.
public enum FixedShortcut: String, CaseIterable, Identifiable, Sendable {
    case quickLook, settings, hide, hideOthers, quit, closeWindow, minimize, fullScreen
    case undo, redo, cut, copy, paste, selectAll

    public var id: String { rawValue }

    /// macOS'in komutu (Descarcator'ın kendi komutu değil).
    public var isSystem: Bool { self != .quickLook }

    public var titleKey: LKey {
        switch self {
        case .quickLook: .menuQuickLook
        case .settings: .shortcutFixedSettings
        case .hide: .shortcutFixedHide
        case .hideOthers: .shortcutFixedHideOthers
        case .quit: .shortcutFixedQuit
        case .closeWindow: .shortcutFixedCloseWindow
        case .minimize: .shortcutFixedMinimize
        case .fullScreen: .shortcutFixedFullScreen
        case .undo: .shortcutFixedUndo
        case .redo: .shortcutFixedRedo
        case .cut: .shortcutFixedCut
        case .copy: .shortcutFixedCopy
        case .paste: .shortcutFixedPaste
        case .selectAll: .shortcutFixedSelectAll
        }
    }

    public var shortcut: KeyboardShortcutData {
        switch self {
        case .quickLook: KeyboardShortcutData(.space, command: false)
        case .settings: KeyboardShortcutData(",")
        case .hide: KeyboardShortcutData("h")
        case .hideOthers: KeyboardShortcutData("h", option: true)
        case .quit: KeyboardShortcutData("q")
        case .closeWindow: KeyboardShortcutData("w")
        case .minimize: KeyboardShortcutData("m")
        case .fullScreen: KeyboardShortcutData("f", control: true)
        case .undo: KeyboardShortcutData("z")
        case .redo: KeyboardShortcutData("z", shift: true)
        case .cut: KeyboardShortcutData("x")
        case .copy: KeyboardShortcutData("c")
        case .paste: KeyboardShortcutData("v")
        case .selectAll: KeyboardShortcutData("a")
        }
    }
}

/// Bir kısayolun sahibi: değiştirilebilen bir komut ya da sabit bir kısayol.
public enum ShortcutOwner: Hashable, Sendable {
    case action(ShortcutAction)
    case fixed(FixedShortcut)

    public var titleKey: LKey {
        switch self {
        case .action(let action): action.titleKey
        case .fixed(let fixed): fixed.titleKey
        }
    }
}

/// Kaydedilen bir kısayolun denetimi.
public enum ShortcutCheck: Equatable, Sendable {
    case accepted
    /// ⌘, ⌥ ya da ⌃ yok.
    case needsModifier
    /// Başka bir komut ya da sabit kısayol kullanıyor.
    case clashes(ShortcutOwner)
}

/// Kullanıcının değiştirdiği kısayollar (madde 121): yalnızca varsayılandan farklı olanlar saklanır.
///
/// Anahtarlar `ShortcutAction` ham değerleridir. Tanınmayan bir anahtar (daha yeni bir sürümün komutu) korunur ama
/// kullanılmaz; okunamayan ya da niteleyicisiz bir değer atılır ve komut varsayılanına döner. Okunamayan veri boş sayılır.
public struct ShortcutBindings: Equatable, Sendable {
    public private(set) var overrides: [String: KeyboardShortcutData]

    public init(overrides: [String: KeyboardShortcutData] = [:]) {
        self.overrides = overrides.filter { name, shortcut in
            shortcut.isKnownKey && shortcut.hasRequiredModifier && ShortcutAction(rawValue: name)?.defaultShortcut != shortcut
        }
    }

    public func shortcut(for action: ShortcutAction) -> KeyboardShortcutData {
        overrides[action.rawValue] ?? action.defaultShortcut
    }

    public func isDefault(_ action: ShortcutAction) -> Bool { overrides[action.rawValue] == nil }

    public var isAllDefault: Bool { ShortcutAction.allCases.allSatisfy(isDefault) }

    /// Varsayılana eşit bir kısayol kaydı siler.
    public mutating func set(_ shortcut: KeyboardShortcutData, for action: ShortcutAction) {
        overrides[action.rawValue] = shortcut == action.defaultShortcut ? nil : shortcut
    }

    public mutating func reset(_ action: ShortcutAction) { overrides[action.rawValue] = nil }

    /// Bilinen bütün komutları varsayılana döndürür.
    public mutating func resetAll() {
        for action in ShortcutAction.allCases { overrides[action.rawValue] = nil }
    }

    /// Kısayolu kullanan başka bir komut ya da sabit kısayol.
    public func owner(of shortcut: KeyboardShortcutData, except action: ShortcutAction) -> ShortcutOwner? {
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self.shortcut(for: $0) == shortcut }) {
            return .action(other)
        }
        return FixedShortcut.allCases.first { $0.shortcut == shortcut }.map(ShortcutOwner.fixed)
    }

    public func check(_ shortcut: KeyboardShortcutData, for action: ShortcutAction) -> ShortcutCheck {
        guard shortcut.isKnownKey, shortcut.hasRequiredModifier else { return .needsModifier }
        return owner(of: shortcut, except: action).map(ShortcutCheck.clashes) ?? .accepted
    }

    // MARK: - Saklama

    private struct Lossy: Decodable {
        let value: KeyboardShortcutData?
        init(from decoder: any Decoder) throws { value = try? KeyboardShortcutData(from: decoder) }
    }

    public static func decode(_ data: Data?) -> ShortcutBindings {
        guard let data, let stored = try? JSONDecoder().decode([String: Lossy].self, from: data) else { return ShortcutBindings() }
        return ShortcutBindings(overrides: stored.compactMapValues(\.value))
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(overrides)
    }
}
