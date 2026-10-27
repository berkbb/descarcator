// SPDX-License-Identifier: GPL-3.0-or-later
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
        let added = byteCounter.count(transfers) { [records] id in records[id].map { $0.addedAt >= launchedAt } ?? false }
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

    /// İstatistikler penceresi: motorların kendi sayıları. Çalışmayan motorun satırı boş kalır.
    func refreshEngineStatistics() async {
        var snapshot = EngineStatisticsSnapshot(updatedAt: Date())
        if engineStates[.transmission]?.isRunning == true, let client = await transmission.client {
            snapshot.transmission = try? await client.sessionStats()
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
