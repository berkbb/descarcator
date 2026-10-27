// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Vekil sunucu parolasının durumu (Ayarlar › Ağ).
enum ProxyPasswordState: Equatable {
    /// Vekil sunucu parola istemiyor (ya da kapalı).
    case notNeeded
    case found
    /// "Parola gerektirir" seçili ama anahtar zincirinde bulunamadı (ya da okunamadı).
    case missing
}

/// Bir motorun başlatıldığı ağ ayarları (madde 48, 49). Değişen ayarlar motora yeniden başlatılarak verilir; motor yalnızca
/// boştayken yeniden başlatılır (kum havuzu izinleriyle aynı kural, `engineIsIdle`).
struct EngineNetworkConfiguration: Equatable {
    /// aria2: sunucular, istisnalar ve parola (yapılandırma dosyasıyla).
    var proxy: EngineProxy?
    /// aria2: zaman aşımları ve yeniden denemeler (yapılandırma dosyasıyla; madde 49).
    var aria2Timeouts: Aria2Timeouts?
    /// Transmission: parolasız vekil sunucunun ortam değişkenleri.
    var environment: [String: String] = [:]
    /// rclone rcd: ortam değişkenleri ya da parolalı `HTTPProxy`.
    var rclone: RcloneNetwork?
    /// Ayrıntılı günlük (madde 51; her motor). Ağ ayarı değildir ama aynı kuralla uygulanır: motor boşalınca yeniden
    /// başlatılır.
    var verboseLog = false
}

// MARK: - Sistem vekil sunucusu (madde 48)

/// macOS'in vekil sunucu ayarları her `proxyCheckInterval` saniyede bir okunur (`SCDynamicStoreCopyProxies`, configd'ye
/// ucuz bir sorgu). Değişince motorların istenen ağ ayarları değişir ve her motor boşalınca yeniden başlatılır; Finder
/// birimleri yeni ayarı bir sonraki bağlamada alır. Parola yalnızca gerektiğinde ve sunucu ya da kullanıcı adı değişince
/// anahtar zincirinden okunur, yalnızca bellekte tutulur.
extension AppModel {
    /// Sistem ayarlarını okur ve motorlara verilecek vekil sunucuyu hesaplar.
    /// - Parameter force: Ayarlar değişmemiş olsa da yeniden hesaplanır (anahtar Ayarlar'da değişti).
    func refreshSystemProxy(force: Bool = false) async {
        proxyCheckedAt = Date()
        let system = readSystemProxy()
        if systemProxy != system { systemProxy = system }
        let enabled = settings.useSystemProxy
        if !force, let resolved = resolvedProxy, resolved.system == system, resolved.enabled == enabled { return }
        resolvedProxy = (system, enabled)
        guard enabled, !system.isEmpty else {
            engineProxy = nil
            proxyPassword = .notNeeded
            return
        }
        var passwords: [String: String] = [:]
        for (server, secure) in [(system.http, false), (system.https, true)] {
            guard let server, server.user != nil else { continue }
            if let password = await proxyKeychain.password(for: server, secure: secure) { passwords["\(secure)"] = password }
        }
        // Bu arada ayarlar yeniden okunduysa eski sonuç yazılmaz.
        guard resolvedProxy?.system == system, resolvedProxy?.enabled == enabled else { return }
        engineProxy = EngineProxy(system: system) { _, secure in passwords["\(secure)"] }
        proxyPassword = !system.needsPassword ? .notNeeded : (engineProxy?.hasPassword == true ? .found : .missing)
        // Parolalar uygulama günlüğünden de silinir; vekil sunucunun adresi yalnızca (gizli) ayrıntıdadır.
        appLog.addSecrets(Array(passwords.values))
        appLog.log(proxyPassword == .missing ? .warning : .info, .network,
                   "System proxy in use (password \(proxyPassword == .notNeeded ? "not needed" : proxyPassword == .found ? "found" : "missing"))",
                   detail: String(describing: system))
    }

    /// Yenilemede: zamanı geldiyse sistem ayarlarını okur, sonra ağ ayarı değişen motorları boşalınca yeniden başlatır.
    func refreshNetworkSettings() async {
        if Date().timeIntervalSince(proxyCheckedAt) >= Self.proxyCheckInterval { await refreshSystemProxy() }
        await restartEnginesForNetworkChanges()
    }

    /// Ayarlar › Ağ'daki zaman aşımları değişti: motorlar boşalınca yeni değerlerle yeniden başlatılır (madde 49).
    func timeoutsChanged() {
        Task { await restartEnginesForNetworkChanges() }
    }

    /// Ayarlar › Ağ'daki anahtar değişti.
    func systemProxySettingChanged() {
        Task {
            await refreshSystemProxy(force: true)
            await restartEnginesForNetworkChanges()
        }
    }

    /// Motorun şu an istenen ağ ayarları.
    func networkConfiguration(for kind: EngineKind) -> EngineNetworkConfiguration {
        var configuration = switch kind {
        case .aria2: EngineNetworkConfiguration(proxy: engineProxy, aria2Timeouts: settings.aria2Timeouts.clamped)
        case .transmission: EngineNetworkConfiguration(environment: engineProxy?.environment ?? [:])
        case .rclone: EngineNetworkConfiguration(rclone: RcloneNetwork(proxy: engineProxy, timeouts: settings.rcloneTimeouts.clamped))
        }
        configuration.verboseLog = settings.verboseEngineLogs
        return configuration
    }

    /// Finder birimlerinin ortam değişkenleri (parolasız vekil sunucu).
    var mountEnvironment: [String: String] { engineProxy?.environment ?? [:] }

    /// Ağ ayarları başlatıldığından farklı olan çalışan motorlar boştaysa yeniden başlatılır; meşgulse bekler (süren
    /// aktarımlar hiçbir zaman kesilmez).
    func restartEnginesForNetworkChanges() async {
        guard !isTerminating else { return }
        var pending = Set<EngineKind>()
        for kind in EngineKind.allCases where engineStates[kind]?.isRunning == true {
            guard let applied = appliedNetwork[kind], applied != networkConfiguration(for: kind) else { continue }
            if !sandboxRestarts.contains(kind), await engineIsIdle(kind) {
                let reason = applied.verboseLog != networkConfiguration(for: kind).verboseLog
                    ? "the verbose engine log setting changed" : "network settings changed"
                await restartForSandbox(kind, reason: reason)
            }
            if engineStates[kind]?.isRunning == true, appliedNetwork[kind] != networkConfiguration(for: kind) { pending.insert(kind) }
        }
        if networkRestartsPending != pending { networkRestartsPending = pending }
    }
}
