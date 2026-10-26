// SPDX-License-Identifier: GPL-3.0-or-later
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
        do {
            let port = try await client.peerPort() ?? activePeerPort ?? settings.peerPort
            activePeerPort = port
            portCheck = try await client.portTest() ? .open(port) : .closed(port)
        } catch {
            portCheck = .failed(settings.engineError(error))
        }
    }
}
