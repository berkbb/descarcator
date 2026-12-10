// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 532: adres başına bağlantıyı sınırlayan sunucularda aria2 indirmeleri (`ServerBusy`).
extension AppModel {
    /// Sunucusunun bağlantısını reddettiği aria2 indirmesi, aynı sunucuyu uygulamanın başka bir aktarımı kullanıyorsa hata
    /// vermez: aynı bağlantıyla duraklatılmış olarak yeniden eklenir (`retryAria2`; yarım dosyası varsa kaldığı yerden sürer)
    /// ve `TransferNote.waitingForServer` ile bekler. Sunucuyu kullanan başka aktarım kalmayınca (aynı sunucudan süren ya da
    /// aria2'nin sırasındaki indirmeler; FTP sunucusunda rclone'un sayılan bağlantıları) bekleyenler listedeki sırayla,
    /// yenileme başına sunucu başına bir tane sürdürülür: sürdürülen indirme sunucuyu yeniden meşgul eder, sonraki onu
    /// bekler. Sunucuyu uygulamanın hiçbir aktarımı kullanmıyorken reddedilen indirme her zamanki gibi hata verir (neden
    /// başka bir istemci ya da sunucunun kendisidir; beklemek onu çözmez).
    ///
    /// Kullanıcının sürdürdüğü bekleyen indirme hemen dener (not, kayıt duraklatılmış olmaktan çıkınca kalkar); yine
    /// reddedilirse yeniden bekler. Kuyruk bekletilirken ve pil kritikken hiçbiri sürdürülmez.
    /// - Returns: aria2'de bir şey değişti (durumlar yeniden okunmalı).
    func holdAria2DownloadsRefusedByBusyServers(_ statuses: [MappedAria2Status], client: Aria2Client) async -> Bool {
        guard !isTerminating else { return false }
        func server(_ transfer: Transfer) -> String? { ServerBusy.server(of: records[transfer.id]?.source ?? transfer.source) }
        let refused = statuses.filter { status, transfer in
            transfer.status == .failed
                && ServerBusy.isRefusal(errorCode: status["errorCode"]?.string ?? "", message: status["errorMessage"]?.string)
        }
        let waiting = statuses.map(\.transfer).filter { $0.status == .paused && records[$0.id]?.note == .waitingForServer }
        guard !refused.isEmpty || !waiting.isEmpty else { return false }

        // Sunucuları kullanan indirmeler: süren ve aria2'nin sırasındakiler.
        var busy = Set(statuses.map(\.transfer).filter { $0.status.isActive }.compactMap(server))
        func inUse(_ host: String) async -> Bool {
            if busy.contains(host) { return true }
            return await rclone.queue.total(host) > 0
        }
        var changed = false

        if !batteryHold, !settings.queueHeld {
            let ordered = waiting.sorted { (records[$0.id]?.queueKey ?? 0, $0.id) < (records[$1.id]?.queueKey ?? 0, $1.id) }
            for transfer in ordered where !removedTransfers.contains(transfer.id) {
                guard let host = server(transfer), !(await inUse(host)) else { continue }
                busy.insert(host)
                guard (try? await client.unpause(transfer.id.native)) != nil else { continue }
                records[transfer.id]?.note = nil
                recordsDirty = true
                changed = true
            }
        }

        for (status, transfer) in refused {
            // Kayıt hatayı daha önce gördüyse (beklemeden hata vermiş ya da yeniden eklenememiş) bir daha denenmez.
            guard (status["following"]?.string ?? "").isEmpty, let record = records[transfer.id],
                  record.status != .failed, record.status != .stopped, !removedTransfers.contains(transfer.id),
                  let host = server(transfer), await inUse(host) else { continue }
            guard (try? await retryAria2(transfer, waitingForServer: true)) != nil else { continue }
            changed = true
        }
        return changed
    }
}
