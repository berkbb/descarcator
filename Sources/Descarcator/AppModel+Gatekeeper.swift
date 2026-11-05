// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Gatekeeper değerlendirmeleri kapalıyken uyarı (madde 446): Ayarlar › Aktarımlar'da turuncu bir not ve "İndirince aç"ta
/// ya da bildirimdeki Aç'ta kod çalıştırabilen öğenin kısa bildirimi. Yalnızca bilgi verilir; sistem ayarı değiştirilmez,
/// önerilmez. Durum gerektiğinde (Ayarlar açılınca, riskli bir öğe açılacakken) okunur ve birkaç dakika saklanır.
extension AppModel {
    /// Okunan durumun saklandığı süre.
    static let gatekeeperCacheLifetime: TimeInterval = 300

    /// Ayarlar › Aktarımlar'daki not: yalnızca değerlendirmeler kapalı okunduysa (bilinmiyor kapalı sayılmaz).
    var gatekeeperOff: Bool { gatekeeperStatus == .disabled }

    /// Saklanan durum tazeyse onu, değilse spctl'den okunanı döndürür; aynı anda tek okuma yapılır. İlk okuma ve sonradan
    /// değişen durum Uygulama Günlüğü'ne bir bilgi satırı yazar (yol yok).
    @discardableResult
    func refreshGatekeeperStatus(now: Date = Date()) async -> GatekeeperStatus {
        if let readAt = gatekeeperReadAt, now.timeIntervalSince(readAt) < Self.gatekeeperCacheLifetime, now >= readAt {
            return gatekeeperStatus
        }
        if let pending = gatekeeperRead { return await pending.value }
        let reader = readGatekeeperStatus
        let task = Task { await reader() }
        gatekeeperRead = task
        let status = await task.value
        gatekeeperRead = nil
        if gatekeeperReadAt == nil || status != gatekeeperStatus {
            appLog.info(.app, Self.gatekeeperLogLine(status))
        }
        gatekeeperReadAt = now
        if gatekeeperStatus != status { gatekeeperStatus = status }
        return status
    }

    static func gatekeeperLogLine(_ status: GatekeeperStatus) -> String {
        switch status {
        case .enabled: "Gatekeeper: assessments enabled"
        case .disabled: "Gatekeeper: assessments disabled; downloaded apps and scripts are not checked by macOS"
        case .unknown: "Gatekeeper: assessment state unknown (spctl gave no clear answer)"
        }
    }
}
