// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Eş kapısı sınamasının durumu (madde 17).
enum PortCheckState: Equatable {
    case idle
    case checking
    /// Kapı dışarıdan ulaşılabilir (kapı numarasıyla).
    case open(Int)
    case closed(Int)
    /// Sınama yapılamadı (hizmete ulaşılamadı, motor çalışmıyor…).
    case failed(String)
}

/// Eş engelleme listesinin güncellenmesi (madde 20).
enum BlocklistState: Equatable {
    case idle
    case updating
    case failed(String)
}

// MARK: - Eş engelleme listesi (madde 20)

extension AppModel {
    /// Listeyi şimdi günceller: adres https değilse hiçbir yere bağlanılmaz. İndirmeyi Transmission yapar.
    func updateBlocklist() async {
        guard blocklistState != .updating else { return }
        blocklistLastAttempt = Date()
        guard settings.blocklistEnabled, let url = Blocklist.validatedURL(settings.blocklistURL) else {
            blocklistState = .failed(settings.t(.settingsBlocklistInvalid))
            return
        }
        guard engineStates[.transmission]?.isRunning == true, let client = await transmission.client else {
            blocklistState = .failed(settings.t(.engineStopped, EngineKind.transmission.displayName))
            return
        }
        blocklistState = .updating
        do {
            // Ayar az önce değiştiyse daemon'un adresi henüz eski olabilir.
            try await client.setSession(["blocklist-enabled": true, "blocklist-url": .string(url.absoluteString)])
            blocklistRules = try await client.updateBlocklist()
            settings.blocklistLastUpdate = Date()
            blocklistState = .idle
        } catch {
            blocklistState = .failed(settings.engineError(error))
        }
    }

    /// Her yenilemede: liste açık, haftalık güncelleme seçili ve son güncellemeden bu yana bir hafta geçtiyse günceller
    /// (başarısız denemeden sonra en erken bir saat sonra).
    func updateBlocklistIfDue(now: Date = Date()) {
        guard settings.blocklistEnabled, settings.blocklistWeekly, blocklistState != .updating,
              Blocklist.validatedURL(settings.blocklistURL) != nil, engineStates[.transmission]?.isRunning == true,
              Blocklist.isDue(lastUpdate: settings.blocklistLastUpdate, now: now),
              blocklistLastAttempt.map({ now.timeIntervalSince($0) >= 3_600 }) ?? true else { return }
        blocklistLastAttempt = now
        Task { await updateBlocklist() }
    }
}

// MARK: - Eş kapısı ve bağlantılar (madde 17)

extension AppModel {
    /// Eş kapısının dışarıdan açık olup olmadığını sorar. Transmission bunun için kendi sınama hizmetine
    /// (portcheck.transmissionbt.com) bağlanır ve hizmet kapıya bağlanmayı dener: yalnızca kullanıcı Ayarlar'da
    /// "Kapıyı Sına"ya tıklayınca çalışır, açılışta ya da kendiliğinden hiç.
    func checkPeerPort() async {
        guard portCheck != .checking else { return }
        guard engineStates[.transmission]?.isRunning == true, let client = await transmission.client else {
            portCheck = .failed(settings.t(.engineStopped, EngineKind.transmission.displayName))
            return
        }
        portCheck = .checking
        portFirewallCause = nil
        do {
            let port = try await client.peerPort() ?? activePeerPort ?? settings.peerPort
            activePeerPort = port
            portCheck = try await client.portTest() ? .open(port) : .closed(port)
        } catch {
            portCheck = .failed(settings.engineError(error))
        }
        // Madde 452: kapalı kapıda macOS güvenlik duvarının durumu okunur (yalnızca okuma sorguları).
        if case .closed(let port) = portCheck { await readPortFirewallCause(port: port) }
    }
}
