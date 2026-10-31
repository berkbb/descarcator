// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - Eklenen torrentin gerçekten başladığının denetimi (madde 146)

/// "Var olan veriyi kullan" ile eklenen torrent tam süren test koşularında ara sıra verisi tam, durmuş kaldı (Transmission
/// durumu 0) ve hiç göndermedi; nedeni bulunamadı (izlenen koşularda yeniden üretilemedi). Ad denetimi torrenti başlattıktan
/// sonra bu denetim torrente pencerenin sonuna dek bakar: Transmission denetimini bitirmiş, torrent durmuşsa ve onu kullanıcı
/// durdurmadıysa, disk beklemiyorsa, gönderim sınırına ulaşmadıysa (`isFinished`; madde 16'nın "Gönderim bitince listeden
/// kaldır" yolu) ve yerel bir hatası yoksa yeniden başlatır (veri doğrulaması yarıda kaldıysa önce doğrular). Çalışır görülen
/// torrent sonradan durdurulursa da yakalanır. Sınırlıdır: `startConfirmationDelays` kadar bakış, sonra son başlatmadan
/// `startConfirmationCap` sonrasına dek her `startConfirmationInterval`'da bir bakış (bakış başına bir `torrent-get`), en çok
/// `maxStartRetries` yeniden başlatma; uygulama günlüğüne ad, yol ya da özet yazılmaz.
extension AppModel {
    /// Başlatmadan sonraki sabit bakışların arası (toplam ~17,5 sn). İlk bakış, ertelenen bir `torrent-stop`'un
    /// (`stop_soon`, 500 ms'lik turda uygulanır) uygulanmasına yetecek kadar geç.
    static let startConfirmationDelays: [Duration] = [.milliseconds(1_500), .seconds(3), .seconds(5), .seconds(8)]
    /// Sabit bakışlardan sonra, pencerenin sonuna dek bakışların arası.
    static let startConfirmationInterval: Duration = .seconds(3)
    /// Denetimin penceresi: son başlatmadan (ad denetiminin ya da bu denetimin) bu kadar sonra son bir bakış yapılır ve denetim
    /// biter. Torrent çalışır görülse de pencere boyunca bakılır: sonradan gelen bir durdurma da geri alınır (madde 146; tam
    /// test koşularında ana aktör ~60 sn durabildiğinden, madde 156, durdurma geç gelebilir).
    static let startConfirmationCap: Duration = .seconds(60)
    /// En çok kaç kez yeniden başlatılır.
    static let maxStartRetries = 3

    /// Ad denetiminin başlattığı torrent için başlama denetimini kurar (öncekini iptal eder).
    /// - Parameter verifiedData: Ad denetimi veriyi doğrulattı ("var olan veriyi kullan" ya da hazırlık verisi): durmuş
    ///   torrentin doğrulaması yarıda kaldıysa yeniden başlatmadan önce doğrulanır.
    func confirmTorrentStart(_ id: TransferID, verifiedData: Bool) {
        startConfirmations.removeValue(forKey: id)?.cancel()
        let task = Task { [weak self] () -> Void in
            await self?.runStartConfirmation(id, verifiedData: verifiedData)
        }
        startConfirmations[id] = task
    }

    /// Kullanıcı duraklattı, durdurdu ya da kaldırdı: denetim bir daha başlatmaz.
    func cancelStartConfirmations(_ ids: some Sequence<TransferID>) {
        for id in ids { startConfirmations.removeValue(forKey: id)?.cancel() }
    }

    func cancelAllStartConfirmations() {
        for task in startConfirmations.values { task.cancel() }
        startConfirmations = [:]
    }

    /// Torrent hâlâ uygulamanın başlatmak istediği durumda mı (kullanıcı ya da disk onu durdurmadı).
    private func wantsTorrentRunning(_ id: TransferID) -> Bool {
        guard !isTerminating, !removedTransfers.contains(id), let record = records[id] else { return false }
        return record.nameCheck == nil && record.diskWait == nil && record.status != .stopped && record.status != .waitingForDisk
            && record.note != .waitingForFolderAccess && record.note != .pausedWhileWaitingForDisk
    }

    private func runStartConfirmation(_ id: TransferID, verifiedData: Bool) async {
        defer { if !Task.isCancelled { startConfirmations[id] = nil } }
        let clock = ContinuousClock()
        // Her başlatmadan (ad denetiminin ya da bu denetimin) sonra pencere yeniden `startConfirmationCap` sürer.
        var deadline = clock.now + Self.startConfirmationCap
        var retries = 0
        var looks = 0
        // Sabit bakışlar her zaman yapılır (geç gelen ertelenmiş bir durdurma için); sonra pencerenin sonuna dek, torrent
        // çalışır görülse de, her `startConfirmationInterval`'da bir bakılır. Bakış uykudan sonradır: ana aktör durup uyku
        // uzasa da pencere bir bakışla biter, bu bakış durmuş bir torrenti yeniden başlatabilir.
        while true {
            let fixed = looks < Self.startConfirmationDelays.count
            try? await Task.sleep(for: fixed ? Self.startConfirmationDelays[looks] : Self.startConfirmationInterval)
            looks += 1
            let look = await lookAtStartedTorrent(id)
            startLookObserver?(id, look.isRunning)
            switch look {
            case .done: return
            // 1–2: Transmission denetliyor, bitince başlatır; 3–6: çalışıyor ya da sırada. Okunamadı (motor yeniden başlıyor,
            // RPC yükte zaman aşımına uğradı): bir sonraki bakışta yeniden.
            case .running, .unknown: break
            case .stopped(let torrent):
                guard retries < Self.maxStartRetries else {
                    appLog.warning(.torrent, "A torrent the app started stayed stopped after \(retries) more starts")
                    return
                }
                guard let client = await transmission.client else { break }
                retries += 1
                appLog.info(.torrent, "A torrent the app started was stopped without a user action; starting it again (\(retries) of \(Self.maxStartRetries))")
                if verifiedData, (torrent["percentDone"]?.double ?? 0) < 1 { try? await client.verify([id.native]) }
                try? await client.start([id.native])
                deadline = clock.now + Self.startConfirmationCap
            }
            if looks >= Self.startConfirmationDelays.count, clock.now >= deadline { return }
        }
    }

    private enum StartLook {
        /// Denetim biter: kullanıcı durdurdu ya da kaldırdı, torrent yok, gönderim sınırına ulaştı ya da yerel bir hatası var.
        case done
        /// Çalışıyor, sırada ya da denetleniyor.
        case running
        /// Okunamadı (motor yok ya da RPC hatası).
        case unknown
        /// Durmuş; yeniden başlatılmalı.
        case stopped(JSONValue)

        var isRunning: Bool { if case .running = self { true } else { false } }
    }

    private func lookAtStartedTorrent(_ id: TransferID) async -> StartLook {
        guard !Task.isCancelled, wantsTorrentRunning(id) else { return .done }
        guard let client = await transmission.client,
              let torrents = try? await client.torrents(fields: ["hashString", "status", "error", "isFinished", "percentDone"],
                                                        hashes: [id.native])
        else { return .unknown }
        guard !Task.isCancelled, wantsTorrentRunning(id), let torrent = torrents.first else { return .done }
        guard (torrent["status"]?.int ?? 0) == 0 else { return .running }
        // Gönderim sınırına ulaştı (madde 16) ya da yerel bir hata var (veri yok, disk): Transmission'ın kararıdır.
        if torrent["isFinished"]?.bool == true || (torrent["error"]?.int ?? 0) != 0 { return .done }
        return .stopped(torrent)
    }
}
