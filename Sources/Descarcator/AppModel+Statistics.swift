// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Motorların bildirdiği istatistikler (madde 25): her motor yalnızca kendi verdiğini gösterir.
struct EngineStatisticsSnapshot: Equatable {
    /// `session-stats`: bu oturum ve Transmission'ın kendi tüm zamanlar toplamı.
    var transmission: TransmissionSessionStats?
    /// `aria2.getGlobalStat`: hızlar ve sayılar (bayt toplamı yok).
    var aria2: Aria2GlobalStat?
    /// `core/stats`: rcd başladığından beri.
    var rclone: RcloneCoreStats?
    var updatedAt: Date
}

// MARK: - İstatistikler (madde 25)

/// Transmission tüm zamanlar toplamını kendisi tutar (`stats.json`). aria2 ve rclone tutmaz: uygulama onların aktarım
/// ilerlemesinden indirilen ve gönderilen baytı kendisi sayar (`TransferByteCounter`), bu açılış için bellekte, tüm zamanlar
/// için `<destek>/statistics.json`'da (0600, motorların kum havuzunda okunamaz). Dosya ilerleme gibi en çok
/// `statisticsSaveInterval`'da bir ve çıkarken yazılır.
extension AppModel {
    static let statisticsSaveInterval: TimeInterval = 10
    /// İstatistikler penceresi açıkken motorların sorulma aralığı.
    static let statisticsPollInterval: Duration = .seconds(2)

    var statisticsStore: AppStatisticsStore { AppStatisticsStore(url: supportDirectory.appendingPathComponent("statistics.json")) }

    /// Açılışta: kayıtlı toplamlar okunur (dosya yoksa sayım şimdi başlar).
    func loadStatistics() {
        launchedAt = Date()
        appStatistics = statisticsStore.load()
    }

    /// Yenilemede: aria2 ve rclone aktarımlarının artışı bu açılışa ve tüm zamanlara eklenir.
    func countTransferBytes() {
        let launchedAt = self.launchedAt
        let added = byteCounter.count(transfers) { [records, bytesCarriedOver] id in
            records[id].map { $0.addedAt >= launchedAt } == true && !bytesCarriedOver.contains(id)
        }
        guard !added.isEmpty else { return }
        for (engine, value) in added { sessionStatistics[engine] = (sessionStatistics[engine] ?? ByteTotals()) + value }
        appStatistics.add(added)
        statisticsDirty = true
    }

    func saveStatistics(force: Bool = false) {
        guard statisticsDirty, force || Date().timeIntervalSince(statisticsSavedAt) >= Self.statisticsSaveInterval else { return }
        do {
            try statisticsStore.save(appStatistics)
            statisticsDirty = false
            statisticsSavedAt = Date()
        } catch {
            // Toplamlar bellekte kalır; bir sonraki yenilemede yeniden denenir.
        }
    }

    /// Madde 62: Transmission durdurulmadan hemen önce (çıkış, yeniden başlatma) `session-stats` bir kez okunur ve
    /// `statistics.json`'a yazılır. Daemon "stopped" duyurusunu `announceWait`'ten uzun beklerse ikinci SIGTERM onu
    /// `stats.json`'ı yazmadan bitirir; oturumun sayıları böylece uygulamada kalır. Okunamazsa eski kayıt korunur.
    /// Başlatmadan sonraki okuma başarısız olduysa önceki durdurmanın kaydı önce bu okumayla karara bağlanır: üzerine
    /// yazılsaydı o oturumun daemon'un yazmadığı baytı kaybolurdu. Aynı daemon'da ikinci okuma (başlatma olmadan) yalnızca
    /// kaydı yeniler.
    func recordTransmissionStatisticsBeforeStop() async {
        guard engineStates[.transmission]?.isRunning == true, let stats = await readTransmissionSessionStats(timeout: 3) else { return }
        if transmissionStatisticsUnsettled { settleTransmissionStatistics(with: stats) }
        appStatistics.transmissionAtStop = stats
        statisticsDirty = true
        saveStatistics(force: true)
    }

    /// Madde 62: Transmission başlayınca (her başlatmada, önce) durdurmadan önceki okuma daemon'un açılışta okuduğu
    /// `stats.json` ile karşılaştırılır (`TransmissionSessionStats.unwritten`): yazılmadıysa eksik kısım uygulamanın
    /// toplamına eklenir, yazıldıysa hiçbir şey (iki kez sayılmaz). Okunamazsa kayıt kalır ve bu daemon'un sıradaki
    /// başarılı okumasıyla karara bağlanır (`transmissionStatisticsUnsettled`): daemon'un açılışta okuduğu dosya oturum
    /// boyunca `cumulative - current`'tır, yani durdurmadan önceki okuma da İstatistikler penceresininki de aynı kararı verir.
    func settleTransmissionStatisticsAfterStart() async {
        guard appStatistics.transmissionAtStop != nil else {
            transmissionStatisticsUnsettled = false
            return
        }
        guard let next = await readTransmissionSessionStats(timeout: 3) else {
            transmissionStatisticsUnsettled = true
            appLog.info(.engine, "Transmission's statistics could not be read after the start; the previous session is settled at the next read")
            return
        }
        settleTransmissionStatistics(with: next)
    }

    /// Çalışan daemon'un `session-stats`'ı (testlerde `transmissionStatsSource`); okunamazsa nil.
    func readTransmissionSessionStats(timeout: TimeInterval) async -> TransmissionSessionStats? {
        if let source = transmissionStatsSource { return try? await source() }
        guard let client = await transmission.client else { return nil }
        return try? await client.sessionStats(timeout: timeout)
    }

    /// Kayıtlı durdurma, durdurmadan sonra başlayan daemon'un bir okumasıyla (`next`) karara bağlanır; kayıt silinir.
    private func settleTransmissionStatistics(with next: TransmissionSessionStats) {
        transmissionStatisticsUnsettled = false
        guard let stop = appStatistics.transmissionAtStop else { return }
        let unwritten = TransmissionSessionStats.unwritten(stop: stop, next: next)
        appStatistics.transmissionAtStop = nil
        appStatistics.transmissionUnwritten = appStatistics.transmissionUnwritten + unwritten
        statisticsDirty = true
        saveStatistics(force: true)
        if unwritten.isZero {
            appLog.info(.engine, "Transmission wrote its statistics for the previous session")
        } else {
            appLog.info(.engine, "Transmission had not written its statistics for the previous session; the app keeps them "
                        + "(\(unwritten.downloadedBytes) bytes down, \(unwritten.uploadedBytes) up, \(unwritten.secondsActive) s active)")
        }
    }

    /// İstatistikler penceresi: motorların kendi sayıları. Çalışmayan motorun satırı boş kalır.
    func refreshEngineStatistics() async {
        var snapshot = EngineStatisticsSnapshot(updatedAt: Date())
        if engineStates[.transmission]?.isRunning == true, var stats = await readTransmissionSessionStats(timeout: 15) {
            // Madde 62: başlatmadan sonra okunamayan önceki durdurma burada karara bağlanır; Transmission'ın yazamadığı
            // oturumlar tüm zamanlar toplamına eklenir.
            if transmissionStatisticsUnsettled { settleTransmissionStatistics(with: stats) }
            stats.cumulative = stats.cumulative + appStatistics.transmissionUnwritten
            snapshot.transmission = stats
        }
        if engineStates[.aria2]?.isRunning == true, let client = await aria2.client {
            snapshot.aria2 = try? await client.globalStat()
        }
        if engineStates[.rclone]?.isRunning == true, !sandboxRestarts.contains(.rclone), let client = await rclone.client {
            snapshot.rclone = try? await client.coreStats()
        }
        engineStatistics = snapshot
    }
}
