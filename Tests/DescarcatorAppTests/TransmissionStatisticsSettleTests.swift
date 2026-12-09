// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 62, sahte bir `session-stats` kaynağıyla (motor yok): başlatmadan sonraki okuma başarısız olsa da durdurmadan önceki
/// okuma önceki oturumun kaydının üzerine yazmaz. Sayılar ne iki kez sayılır ne kaybolur: uygulamanın gösterdiği tüm
/// zamanlar toplamı (daemon'un toplamı + `transmissionUnwritten`) her oturumun baytının toplamıdır.
@Suite(.serialized)
@MainActor
struct Z601TransmissionStatisticsSettleTests {
    /// transmission-daemon 4.1.4'ün istatistikleri: açılışta `stats.json` okunur, oturum boyunca `cumulative` = dosya +
    /// `current`; dosya yalnızca düzgün bir kapanışta yazılır.
    @MainActor final class Z601FakeDaemon {
        var file = TransmissionSessionStats.Totals()
        var loaded = TransmissionSessionStats.Totals()
        var session = TransmissionSessionStats.Totals()
        var failingReads = 0

        func start() {
            loaded = file
            session = TransmissionSessionStats.Totals(sessionCount: 1)
        }

        func receive(_ bytes: Int64) { session.downloadedBytes += bytes }

        func stop(writesFile: Bool) {
            if writesFile { file = loaded + session }
        }

        func read() throws -> TransmissionSessionStats {
            if failingReads > 0 {
                failingReads -= 1
                throw RPCError.invalidResponse
            }
            return TransmissionSessionStats(current: session, cumulative: loaded + session)
        }
    }

    @MainActor final class Z601Harness {
        let store: TestDefaults
        let support: URL
        let model: AppModel
        let daemon = Z601FakeDaemon()

        init() throws {
            store = try TestDefaults("DescarcatorZ601Stats")
            support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
            model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
            let daemon = self.daemon
            model.transmissionStatsSource = { @MainActor in try daemon.read() }
        }

        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }

        /// `startEngine`'in Transmission adımları.
        func start(failingReads: Int = 0) async {
            daemon.start()
            daemon.failingReads = failingReads
            model.engineStates[.transmission] = .running(version: "4.1.4")
            await model.settleTransmissionStatisticsAfterStart()
        }

        /// `stopEngine`'in Transmission adımları.
        func stop(writesFile: Bool) async {
            await model.recordTransmissionStatisticsBeforeStop()
            daemon.stop(writesFile: writesFile)
            model.engineStates[.transmission] = .stopped
        }

        /// Uygulamanın gösterdiği tüm zamanlar indirilen bayt (İstatistikler penceresi).
        var shownDownloaded: Int64 {
            daemon.loaded.downloadedBytes + daemon.session.downloadedBytes + model.appStatistics.transmissionUnwritten.downloadedBytes
        }
    }

    @Test func z601AFailedReadAfterStartIsSettledByTheStopReadWhenTheDaemonDidNotWrite() async throws {
        let harness = try Z601Harness()
        defer { harness.cleanUp() }
        await harness.start()
        harness.daemon.receive(1_000)
        await harness.stop(writesFile: false)

        // Başlatmadan sonraki okuma başarısız: önceki oturumun kaydı kalır.
        await harness.start(failingReads: 1)
        #expect(harness.model.appStatistics.transmissionAtStop?.current.downloadedBytes == 1_000)
        #expect(harness.model.transmissionStatisticsUnsettled)
        harness.daemon.receive(500)
        // Durdurmadan önceki okuma önce önceki oturumu karara bağlar (yazılmamış 1 000 bayt), sonra kendini kaydeder.
        await harness.stop(writesFile: true)
        #expect(harness.model.appStatistics.transmissionUnwritten.downloadedBytes == 1_000)
        #expect(harness.model.appStatistics.transmissionAtStop?.current.downloadedBytes == 500)
        #expect(!harness.model.transmissionStatisticsUnsettled)

        await harness.start()
        #expect(harness.model.appStatistics.transmissionAtStop == nil)
        #expect(harness.model.appStatistics.transmissionUnwritten.downloadedBytes == 1_000, "yazılan oturum iki kez sayılmaz")
        #expect(harness.shownDownloaded == 1_500)
        // Kayıt dosyada da (bir sonraki açılış aynı toplamı okur).
        #expect(harness.model.statisticsStore.load().transmissionUnwritten.downloadedBytes == 1_000)
    }

    @Test func z601AFailedReadAfterStartNeverCountsAWrittenSessionTwice() async throws {
        let harness = try Z601Harness()
        defer { harness.cleanUp() }
        await harness.start()
        harness.daemon.receive(1_000)
        await harness.stop(writesFile: true)

        await harness.start(failingReads: 1)
        harness.daemon.receive(300)
        // İstatistikler penceresinin okuması da karara bağlar: yazılmış oturum eklenmez.
        await harness.model.refreshEngineStatistics()
        #expect(harness.model.appStatistics.transmissionAtStop == nil && !harness.model.transmissionStatisticsUnsettled)
        #expect(harness.model.engineStatistics?.transmission?.cumulative.downloadedBytes == 1_300)
        // Aynı daemon'da iki okuma (çıkış iptal edildi gibi, arada başlatma yok): ilk kayıt karara bağlanmaz, yenilenir.
        await harness.model.recordTransmissionStatisticsBeforeStop()
        harness.daemon.receive(200)
        await harness.stop(writesFile: false)
        #expect(harness.model.appStatistics.transmissionUnwritten.isZero, "\(harness.model.appStatistics.transmissionUnwritten)")

        await harness.start()
        #expect(harness.model.appStatistics.transmissionUnwritten.downloadedBytes == 500)
        #expect(harness.shownDownloaded == 1_500)
    }

    @Test func z601ReadsFailingAtBothEndsKeepTheOlderRecordForTheNextStart() async throws {
        let harness = try Z601Harness()
        defer { harness.cleanUp() }
        await harness.start()
        harness.daemon.receive(1_000)
        await harness.stop(writesFile: false)

        // Başlatmadan sonra ve durdurmadan önce okunamadı: önceki kayıt kalır, sonraki başlatma karara bağlar.
        await harness.start(failingReads: 2)
        await harness.stop(writesFile: false)
        #expect(harness.model.appStatistics.transmissionAtStop?.current.downloadedBytes == 1_000)

        await harness.start()
        #expect(harness.model.appStatistics.transmissionAtStop == nil)
        #expect(harness.model.appStatistics.transmissionUnwritten.downloadedBytes == 1_000)
        #expect(harness.shownDownloaded == 1_000)
    }

    /// Madde 529 (aria2 ve rclone sayacı, motor yok): yarım indirmenin diskteki baytı ikinci kez sayılmaz. Önceki açılışta
    /// eklenen indirme ve bu açılışta eklenip Yeniden Dene ile yeni kimlik alan indirme (aria2 `.aria2` dosyasıyla sürer,
    /// ilk bildirdiği bayt diskte zaten olandır) ilk görülüşlerindeki değerden sayılır; bu açılışta eklenen indirme baştan.
    @Test func z601PartialDownloadsCountOnlyTheBytesOfThisRun() throws {
        let harness = try Z601Harness()
        defer { harness.cleanUp() }
        let model = harness.model
        let megabyte: Int64 = 1_000_000
        func show(_ list: [(TransferID, TransferStatus, Int64)]) {
            model.injectForPreview(list.map { id, status, bytes in
                Transfer(id: id, name: "\(id.native).bin", status: status, totalBytes: 1_000 * megabyte, completedBytes: bytes)
            })
            model.countTransferBytes()
        }
        func downloaded() -> Int64 { model.sessionStatistics[.aria2]?.downloaded ?? 0 }

        // Önceki açılışta eklenen, 600 MB'ta kalmış indirme: yeniden açılışta aria2 600 MB bildirir.
        let earlier = TransferID(engine: .aria2, native: "5290000000000001")
        model.records[earlier] = TransferRecord(id: earlier, name: "eski.bin", status: .downloading, completedBytes: 600 * megabyte,
                                                addedAt: model.launchedAt.addingTimeInterval(-3600))
        show([(earlier, .downloading, 600 * megabyte)])
        #expect(downloaded() == 0)
        show([(earlier, .downloading, 650 * megabyte)])
        #expect(downloaded() == 50 * megabyte)

        // Bu açılışta eklenen indirme baştan sayılır (ilk görülüşünde zaten 5 MB inmişti).
        let fresh = TransferID(engine: .aria2, native: "5290000000000002")
        model.records[fresh] = TransferRecord(id: fresh, name: "yeni.bin", status: .downloading, addedAt: model.launchedAt)
        show([(earlier, .downloading, 650 * megabyte), (fresh, .downloading, 5 * megabyte)])
        #expect(downloaded() == 55 * megabyte)
        show([(earlier, .downloading, 650 * megabyte), (fresh, .downloading, 600 * megabyte)])
        #expect(downloaded() == 650 * megabyte)
        // Hata: aria2 hatalı indirmenin baytını 0 bildirir.
        show([(earlier, .downloading, 650 * megabyte), (fresh, .failed, 0)])
        #expect(downloaded() == 650 * megabyte)

        // Yeniden Dene (`retryAria2`'nin adımları): yeni GID, eklenme anı korunur; aria2 yarım dosyadan sürer.
        let retried = TransferID(engine: .aria2, native: "5290000000000003")
        let removed = model.records.removeValue(forKey: fresh)
        let old = try #require(removed)
        model.rekeyHistory(from: fresh, to: retried)
        model.insertRecord(TransferRecord(id: retried, name: old.name, status: .queued, completedBytes: old.completedBytes,
                                          addedAt: old.addedAt, sawIncomplete: true))
        show([(earlier, .downloading, 650 * megabyte), (retried, .downloading, 601 * megabyte)])
        #expect(downloaded() == 650 * megabyte, "diskteki 600 MB ikinci kez sayılmaz (ilk görülüş taban çizgisidir)")
        show([(earlier, .downloading, 650 * megabyte), (retried, .downloading, 700 * megabyte)])
        #expect(downloaded() == 749 * megabyte)
        #expect(model.appStatistics.total(.aria2).downloaded == 749 * megabyte)
    }
}
