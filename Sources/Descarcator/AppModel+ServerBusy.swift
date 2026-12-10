// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 532 ve 533: adres başına bağlantıyı sınırlayan sunucularda aria2 indirmeleri (`ServerBusy`).
extension AppModel {
    /// Sunucunun ortak sayacındaki kimlik (`ServerConnectionQueue.tryBeginExternal`).
    private static func counterID(_ id: TransferID) -> String { "aria2:" + id.native }

    /// Yenilemenin birleştirmeden önceki adımı; üç iş yapar.
    ///
    /// 1. **Ortak sayaç (madde 533).** aria2'nin `ftp://` indirmeleri, rclone'un aynı sunucudaki işleriyle tek sayacı
    ///    paylaşır (`rclone.queue`): süren ya da aria2'nin sırasındaki her indirme `ServerBusy.ftpConnectionsPerDownload`
    ///    bağlantıyla yazılır. Sayaçta yer yoksa (aktarımların payı dolu ya da sunucuyu bir dosya işi bekliyor) indirme
    ///    duraklatılır ve `TransferNote.waitingForServer` ile bekler; yer açılınca listedeki sırayla sürdürülür. Hangi yoldan
    ///    başladığı fark etmez (yeni eklenen, sürdürülen, oturumdan gelen): hepsi bir yenileme içinde buradan geçer.
    /// 2. **Reddedilen indirme (madde 532).** Sunucusunun bağlantısını reddettiği indirme, aynı sunucuyu uygulamanın başka
    ///    bir aktarımı kullanıyorsa hata vermez: aynı bağlantıyla duraklatılmış olarak yeniden eklenir (`retryAria2`; yarım
    ///    dosyası varsa kaldığı yerden sürer) ve bekler. Sunucuyu uygulamanın hiçbir aktarımı kullanmıyorken reddedilen
    ///    indirme her zamanki gibi hata verir (neden başka bir istemci ya da sunucunun kendisidir; beklemek onu çözmez).
    /// 3. **Sürdürme.** Reddedildiği için bekleyenler, sunucuyu kullanan başka aktarım kalmayınca (aynı sunucudan süren ya da
    ///    sıradaki indirmeler; sayaçtaki bağlantılar) yenileme başına sunucu başına bir tane sürdürülür: sayaçta yer olması
    ///    yetmez, çünkü sunucunun gerçek sınırı sayaçtakinden düşük olabilir ve indirme her yenilemede yeniden reddedilirdi.
    ///
    /// Kullanıcının sürdürdüğü bekleyen indirme hemen dener (not, kayıt duraklatılmış olmaktan çıkınca kalkar); yer yoksa ya
    /// da yine reddedilirse yeniden bekler. Kuyruk bekletilirken ve pil kritikken hiçbiri sürdürülmez.
    /// - Returns: aria2'de bir şey değişti (durumlar yeniden okunmalı).
    func holdAria2DownloadsRefusedByBusyServers(_ statuses: [MappedAria2Status], client: Aria2Client) async -> Bool {
        guard !isTerminating else { return false }
        func source(_ transfer: Transfer) -> String? { records[transfer.id]?.source ?? transfer.source }
        func server(_ transfer: Transfer) -> String? { ServerBusy.server(of: source(transfer)) }
        func inOrder(_ transfers: [Transfer]) -> [Transfer] {
            transfers.sorted { (records[$0.id]?.queueKey ?? 0, $0.id) < (records[$1.id]?.queueKey ?? 0, $1.id) }
        }
        let transfers = statuses.map(\.transfer)
        var changed = false

        // 1. Ortak sayaç: süren ve sıradaki `ftp://` indirmeleri.
        let counted = inOrder(transfers.filter { $0.status.isActive && ServerBusy.isFTP(source($0)) && server($0) != nil })
        await rclone.queue.retainExternal(Set(counted.map { Self.counterID($0.id) }))
        for transfer in counted {
            guard let host = server(transfer) else { continue }
            if await rclone.queue.tryBeginExternal(Self.counterID(transfer.id), server: host,
                                                   connections: ServerBusy.ftpConnectionsPerDownload) { continue }
            guard records[transfer.id] != nil, !removedTransfers.contains(transfer.id),
                  (try? await client.pause(transfer.id.native)) != nil else { continue }
            records[transfer.id]?.note = .waitingForServer
            recordsDirty = true
            changed = true
        }

        let refused = statuses.filter { status, transfer in
            transfer.status == .failed
                && ServerBusy.isRefusal(errorCode: status["errorCode"]?.string ?? "", message: status["errorMessage"]?.string)
        }
        let waiting = inOrder(transfers.filter { $0.status == .paused && records[$0.id]?.note == .waitingForServer })
        // Artık beklemeyen (sürdürülen, kaldırılan) indirme "reddedilmiş" sayılmaz.
        aria2RefusedByServer.formIntersection(waiting.map(\.id))
        guard !refused.isEmpty || !waiting.isEmpty else { return changed }

        // Sunucuları kullanan indirmeler (süren ve aria2'nin sırasındakiler) ve sayaçtaki bağlantılar.
        var busy = Set(transfers.filter { $0.status.isActive }.compactMap(server))
        func inUse(_ host: String) async -> Bool {
            if busy.contains(host) { return true }
            return await rclone.queue.total(host) > 0
        }

        // 3. Sürdürme.
        if !batteryHold, !settings.queueHeld {
            for transfer in waiting where !removedTransfers.contains(transfer.id) {
                guard let host = server(transfer) else { continue }
                if aria2RefusedByServer.contains(transfer.id) || !ServerBusy.isFTP(source(transfer)) {
                    guard !(await inUse(host)) else { continue }
                    busy.insert(host)
                } else {
                    guard await rclone.queue.tryBeginExternal(Self.counterID(transfer.id), server: host,
                                                              connections: ServerBusy.ftpConnectionsPerDownload) else { continue }
                }
                guard (try? await client.unpause(transfer.id.native)) != nil else { continue }
                aria2RefusedByServer.remove(transfer.id)
                records[transfer.id]?.note = nil
                recordsDirty = true
                changed = true
            }
        }

        // 2. Reddedilen indirme.
        for (status, transfer) in refused {
            // Kayıt hatayı daha önce gördüyse (beklemeden hata vermiş ya da yeniden eklenememiş) bir daha denenmez.
            guard (status["following"]?.string ?? "").isEmpty, let record = records[transfer.id],
                  record.status != .failed, record.status != .stopped, !removedTransfers.contains(transfer.id),
                  let host = server(transfer), await inUse(host) else { continue }
            guard let held = try? await retryAria2(transfer, waitingForServer: true) else { continue }
            aria2RefusedByServer.insert(held)
            changed = true
        }
        return changed
    }
}
