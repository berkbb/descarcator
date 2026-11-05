// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// macOS uygulama güvenlik duvarının eş kapısını etkileyen durumu (madde 452). Yalnızca okuma alt komutları çalışır:
/// `--getglobalstate`, `--getblockall`, `--getstealthmode` ve `--getappblocked <yol>` (ölçüldü, macOS 27.0.1: dördü de
/// yönetici yetkisi olmadan 0 ile çıkar). Hiçbir `--set*`, `--add`, `--blockapp` ya da `--unblockapp` çalıştırılmaz;
/// engeli kaldıran komut kullanıcıya yalnızca kopyalanır. Okunamayan, zaman aşımına uğrayan ya da tanınmayan yanıt
/// bilinmiyordur.
public enum ApplicationFirewall {
    public static let socketfilterfw = URL(fileURLWithPath: "/usr/libexec/ApplicationFirewall/socketfilterfw")
    /// Her sorgunun yanıt süresi sınırı.
    public static let timeout: TimeInterval = 3

    public enum Switch: String, Sendable, Equatable, CaseIterable { case on, off, unknown }
    public enum AppState: String, Sendable, Equatable, CaseIterable { case blocked, permitted, unknown }

    /// Kapalı kapının güvenlik duvarıyla ilgili nedeni.
    public enum Cause: String, Sendable, Equatable, CaseIterable {
        /// Güvenlik duvarı kapalı: neden başka yerdedir (yönlendirici, NAT).
        case none
        /// "Gelen tüm bağlantıları engelle" açık: uygulama izni işe yaramaz.
        case blocksAll
        /// Güvenlik duvarı transmission-daemon'u açıkça engelliyor.
        case blocksApp
        /// Güvenlik duvarı açık ya da durumu okunamadı. `--getappblocked` listede olmayan her yol için de "permitted"
        /// der (ölçüldü: var olmayan bir yol dahil), ad-hoc imzalı daemon güncellemeden sonra yeniden sorulabilir:
        /// izin yanıtı kanıt sayılmaz.
        case unknown
    }

    public struct Snapshot: Sendable, Equatable {
        public var enabled: Switch
        public var blockAll: Switch
        public var stealth: Switch
        public var app: AppState

        public init(enabled: Switch, blockAll: Switch, stealth: Switch, app: AppState) {
            self.enabled = enabled
            self.blockAll = blockAll
            self.stealth = stealth
            self.app = app
        }

        public static let unknown = Snapshot(enabled: .unknown, blockAll: .unknown, stealth: .unknown, app: .unknown)

        /// Gizli mod (`stealth`) izin verilen bir uygulamanın dinlediği kapıyı kapatmaz; yalnızca günlüğe yazılır.
        public var cause: Cause {
            switch (enabled, blockAll, app) {
            case (.off, _, _): .none
            case (.on, .on, _): .blocksAll
            case (.on, _, .blocked): .blocksApp
            default: .unknown
            }
        }
    }

    private static func lines(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    /// İki ifadeden yalnızca biri geçerse onun değeri; ikisi birden ya da hiçbiri bilinmiyordur.
    private static func decide(on: Bool, off: Bool) -> Switch {
        switch (on, off) {
        case (true, false): .on
        case (false, true): .off
        default: .unknown
        }
    }

    /// "Firewall is enabled. (State = 1)" ya da "Firewall is disabled. (State = 0)".
    public static func parseGlobalState(_ output: String) -> Switch {
        let lines = lines(output)
        return decide(on: lines.contains { $0.hasPrefix("firewall is enabled.") },
                      off: lines.contains { $0.hasPrefix("firewall is disabled.") })
    }

    /// "Firewall has block all state set to disabled." ya da "Firewall is blocking all non-essential incoming
    /// connections" (eski sürümlerde "is set to block all non-essential incoming connections").
    public static func parseBlockAll(_ output: String) -> Switch {
        let lines = lines(output)
        let on = lines.contains { line in
            line.hasPrefix("firewall") && (line.contains("is blocking all non-essential incoming connections")
                || line.contains("is set to block all non-essential incoming connections")
                || line.contains("block all state set to enabled"))
        }
        return decide(on: on, off: lines.contains { $0.hasPrefix("firewall") && $0.contains("block all state set to disabled") })
    }

    /// "Firewall stealth mode is on" ya da "… is off".
    public static func parseStealthMode(_ output: String) -> Switch {
        let lines = lines(output).map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        return decide(on: lines.contains("firewall stealth mode is on"), off: lines.contains("firewall stealth mode is off"))
    }

    /// "Incoming connection to <yol> is blocked." ya da "… is permitted.": yalnızca sorulan yolun satırı sayılır.
    public static func parseAppBlocked(_ output: String, path: String) -> AppState {
        let prefix = "incoming connection to \(path) is ".lowercased()
        var blocked = false
        var permitted = false
        for line in lines(output) where line.hasPrefix(prefix) {
            var rest = line.dropFirst(prefix.count)
            if rest.hasSuffix(".") { rest = rest.dropLast() }
            switch rest {
            case "blocked": blocked = true
            case "permitted": permitted = true
            default: break
            }
        }
        switch (blocked, permitted) {
        case (true, false): return .blocked
        case (false, true): return .permitted
        default: return .unknown
        }
    }

    /// Kullanıcının Terminal'e yapıştıracağı tek satır: `sudo …/socketfilterfw --unblockapp "<yol>"`. Yol çift tırnak
    /// içindedir; kabuğun çift tırnakta yorumladığı bir karakter (`"`, `$`, `` ` ``, `\`, `!`) varsa tek tırnak içinde.
    /// Göreli, boş ya da satır sonu içeren yol için komut yoktur. Uygulama bu komutu hiçbir zaman kendisi çalıştırmaz.
    public static func unblockCommand(for path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        let quoted = path.contains(where: { "\"$`\\!".contains($0) })
            ? "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            : "\"" + path + "\""
        return "sudo \(socketfilterfw.path) --unblockapp \(quoted)"
    }

    /// Durumu ana aktörün dışında, sınırlı yardımcı süreçle (`OneShot`) okur. Güvenlik duvarı kapalıysa başka sorgu
    /// çalışmaz. Çıkış kodu kullanılmaz.
    /// - Parameters:
    ///   - app: Eş kapısını dinleyen transmission-daemon'un yolu.
    ///   - executable: Testler sahte bir yürütülebilir verir; bağımsız değişkenler her zaman yalnızca okuma sorgularıdır.
    @concurrent
    public static func read(app: URL, executable: URL = socketfilterfw, timeout: TimeInterval = timeout) async -> Snapshot {
        func output(_ arguments: [String]) async -> String {
            (try? await OneShot.run(executable, arguments: arguments, timeout: timeout))?.text ?? ""
        }
        let enabled = parseGlobalState(await output(["--getglobalstate"]))
        guard enabled != .off else { return Snapshot(enabled: .off, blockAll: .unknown, stealth: .unknown, app: .unknown) }
        return Snapshot(enabled: enabled,
                        blockAll: parseBlockAll(await output(["--getblockall"])),
                        stealth: parseStealthMode(await output(["--getstealthmode"])),
                        app: parseAppBlocked(await output(["--getappblocked", app.path]), path: app.path))
    }
}
