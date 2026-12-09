// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Kuyruğu beklet (madde 105), sonra duraklat (madde 106) ve aktarım başına hız sınırı (madde 112): sahte saat ve motor
/// çağrıları yerine kaydedilen eylemlerle (`queueEngineAction`, `aria2ItemOptions`); gerçek pil ya da bildirim yok.
@MainActor @Suite struct QueueControlTests {
    typealias Harness = PowerModelTests.Harness

    @MainActor final class Calls {
        var paused: [Set<TransferID>] = []
        var resumed: [Set<TransferID>] = []
    }

    private static func id(_ engine: EngineKind, _ native: String) -> TransferID { TransferID(engine: engine, native: native) }

    private func make() throws -> (Harness, Calls, NotificationBox) {
        let harness = try Harness()
        let calls = Calls()
        harness.model.queueEngineAction = { pause, ids in
            if pause { calls.paused.append(ids) } else { calls.resumed.append(ids) }
        }
        let box = NotificationBox()
        harness.settings.notifyOnFinish = true
        harness.model.notificationSink = { box.items.append($0) }
        return (harness, calls, box)
    }

    private func show(_ harness: Harness, _ list: [(TransferID, TransferStatus)]) async {
        harness.model.injectForPreview(list.map { id, status in
            Transfer(id: id, name: "\(id.native).bin", status: status, direction: .download, totalBytes: 1_000, completedBytes: 10)
        })
        harness.model.updateActivity()
        await harness.model.queueTask?.value
    }

    @Test func queueHoldPausesOnlyQueuedTransfersAndReleasesThem() async throws {
        let (harness, calls, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        let running = Self.id(.aria2, "a1"), waiting = Self.id(.aria2, "a2"), userPaused = Self.id(.aria2, "a3")
        let torrent = Self.id(.transmission, "t1"), upload = Self.id(.rclone, "r1"), later = Self.id(.aria2, "a4")
        model.setQueueHeld(true)
        #expect(AppSettings(defaults: harness.defaults, bundle: .main).queueHeld, "kalıcı")
        #expect(model.shownToasts.last == harness.settings.t(.queueHeldNotice))
        await show(harness, [(running, .downloading), (waiting, .queued), (userPaused, .paused), (torrent, .queued), (upload, .queued)])
        #expect(calls.paused == [[waiting, torrent]], "sürenler, duraklatılmışlar ve rclone sırası dışarıda")
        #expect(model.pausedForQueueHold == [waiting, torrent])

        // Bekletme sürerken: duraklatılanlar yeniden duraklatılmaz; sıraya yeni düşen duraklatılır; elle sürdürülen aşar.
        await show(harness, [(running, .downloading), (waiting, .paused), (torrent, .paused), (later, .queued)])
        #expect(calls.paused == [[waiting, torrent], [later]])
        model.queueHoldResumedByUser([torrent])
        await show(harness, [(running, .downloading), (waiting, .paused), (torrent, .queued), (later, .paused)])
        #expect(calls.paused.count == 2, "elle sürdürülen yeniden duraklatılmaz")
        await model.pauseTransfers([later])
        #expect(model.pausedForQueueHold == [waiting], "elle duraklatılan kuyrukla sürmez")
        await show(harness, [(running, .downloading), (waiting, .paused), (torrent, .downloading), (later, .paused)])

        model.setQueueHeld(false)
        await model.queueTask?.value
        #expect(calls.resumed == [[waiting]])
        #expect(model.pausedForQueueHold.isEmpty && !harness.settings.queueHeld)

        // Pil beklemesiyle birlikte (madde 445): kuyruk sürünce bunlar güç gelince sürer.
        model.setQueueHeld(true)
        await show(harness, [(running, .downloading), (waiting, .queued)])
        model.batteryHold = true
        model.setQueueHeld(false)
        await model.queueTask?.value
        #expect(calls.resumed.count == 1 && model.pausedForBattery == [waiting])
        model.batteryHold = false
    }

    @Test func scheduledPauseFiresOnceAndCanBeCancelled() async throws {
        let (harness, calls, box) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        model.clock = { now }
        let running = Self.id(.aria2, "a1"), torrent = Self.id(.transmission, "t1"), done = Self.id(.aria2, "a2")
        let list: [(TransferID, TransferStatus)] = [(running, .downloading), (torrent, .seeding), (done, .completed)]

        model.schedulePause(afterMinutes: 10, targets: nil)
        now += 9 * 60
        await show(harness, list)
        #expect(calls.paused.isEmpty && model.scheduledPause != nil)
        now += 61
        await show(harness, list)
        #expect(calls.paused == [[running, torrent]], "biten dışarıda")
        #expect(model.scheduledPause == nil)
        #expect(box.items.map(\.title) == [harness.settings.t(.notifyScheduledPauseTitle)])
        #expect(box.items.first?.body == harness.settings.t(.notifyScheduledPauseBody, 2))
        now += 3600
        await show(harness, list)
        #expect(calls.paused.count == 1 && box.items.count == 1, "bir kez")

        model.schedulePause(at: now + 60, targets: [torrent])
        model.cancelScheduledPause()
        now += 120
        await show(harness, list)
        #expect(calls.paused.count == 1 && model.scheduledPause == nil)

        // Saatinde: geçtiyse ertesi gün.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul") ?? .current
        let nine = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9)))
        let eight = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 8, minute: 30)))
        let next = AppModel.nextOccurrence(ofTimeIn: eight, after: nine, calendar: calendar)
        #expect(calendar.dateComponents([.day, .hour, .minute], from: next) == DateComponents(day: 7, hour: 8, minute: 30))
    }

    /// 2026-12-09 denetimi: zamanlanmış sürdürme kritik pilin ve bekletilen kuyruğun duraklattıklarını başlatmaz; ikisinin
    /// de zamanı aynı yenilemede gelen Sonra Duraklat ve Sonra Sürdür saat sırasıyla işler; yeni kimlik alan aktarım izlenir.
    @Test func scheduledResumeLeavesHeldTransfersAndOverdueSchedulesRunInOrder() async throws {
        let (harness, calls, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        model.clock = { now }
        let held = Self.id(.aria2, "h1"), battery = Self.id(.transmission, "b1"), paused = Self.id(.aria2, "p1"), running = Self.id(.aria2, "r1")
        let all: [(TransferID, TransferStatus)] = [(held, .paused), (battery, .paused), (paused, .paused), (running, .downloading)]
        model.pausedForQueueHold = [held]
        model.pausedForBattery = [battery]
        model.scheduleResume(afterMinutes: 1, targets: nil)
        now += 61
        await show(harness, all)
        #expect(calls.resumed == [[paused]], "beklemelerin duraklattıkları başlatılmaz")
        #expect(model.pausedForQueueHold.contains(held) && model.pausedForBattery.contains(battery))

        model.pausedForQueueHold = []
        model.pausedForBattery = []
        let two: [(TransferID, TransferStatus)] = [(paused, .paused), (running, .downloading)]
        calls.resumed = []
        model.scheduleResume(at: now + 60, targets: nil)
        model.schedulePause(at: now + 120, targets: nil)
        now += 300
        await show(harness, two)
        #expect(calls.resumed == [[paused]] && calls.paused == [[paused, running]], "önce sürdürme, sonra hepsi duraklatılır")

        calls.resumed = []
        calls.paused = []
        model.schedulePause(at: now + 60, targets: nil)
        model.scheduleResume(at: now + 120, targets: nil)
        now += 300
        await show(harness, two)
        #expect(calls.paused == [[running]] && calls.resumed == [[paused, running]], "önce duraklatma, sonra hepsi sürer")

        model.scheduleResume(at: now + 60, targets: [paused])
        model.schedulePause(at: now + 60, targets: [running, paused])
        model.rekeySchedules(from: paused, to: held)
        #expect(model.scheduledResume?.targets == [held] && model.scheduledPause?.targets == [running, held])
    }

    private static func rcloneFolder(_ id: TransferID, _ status: TransferStatus) -> TransferRecord {
        TransferRecord(id: id, name: "klasor", status: status,
                       rclone: RcloneSpec(srcFs: "sunucu:", srcRemote: "klasor", dstFs: FileManager.default.temporaryDirectory.path,
                                          dstRemote: "klasor", isDirectory: true))
    }

    /// Madde 529: zamanı ikisi de geçmiş Sonra Duraklat ve Sonra Sürdür'de, motorları duraklatmadan önce okumuş bir yenileme
    /// sürerken (duraklatmanın kendi yenilemesi atlanır, liste aktarımı hâlâ sürüyor gösterir) de sonraki sürdürme kazanır.
    /// Gerçek Duraklat ve Sürdür yolları, motorsuz bir rclone kaydıyla (iş kimliği yok, motor çağrısı yok).
    @Test func overdueResumeAfterPauseWinsWhateverRefreshIsInFlight() async throws {
        let (harness, _, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        model.queueEngineAction = nil
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        model.clock = { now }
        let id = Self.id(.rclone, "52900000-0000-4000-8000-000000000001")
        model.records[id] = Self.rcloneFolder(id, .downloading)
        model.rebuildTransfers()
        model.schedulePause(at: now + 60, targets: nil)
        model.scheduleResume(at: now + 120, targets: nil)
        now += 300

        model.refreshInFlight = true
        model.updateActivity()
        for _ in 0..<1_000 {
            if model.records[id]?.status == .paused { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.records[id]?.status == .paused, "önce duraklatma")
        #expect(model.transfer(id)?.status == .downloading, "süren yenileme yüzünden liste eski hâli gösteriyor")
        // Süren yenileme biter.
        model.refreshInFlight = false
        await model.queueTask?.value
        #expect(model.records[id]?.status == .queued && model.transfer(id)?.status == .queued, "sonraki sürdürme kazanır")
        #expect(model.scheduledPause == nil && model.scheduledResume == nil && model.resumingScheduled.isEmpty)
    }

    /// Madde 529: rclone'un başlatma çağrısı (bir yenilemenin içinde) beklenirken duraklatılıp yeniden sürdürülen aktarım
    /// sıraya döner ve etkin sayılır. Çağrı dönünce işin kimliği ona yazılmaz (eski koşul `isActive` yazardı; sıradaki
    /// yenileme aynı aktarıma ikinci bir iş başlatırdı), iş durdurulur.
    @Test func anRcloneTransferPausedAndResumedWhileItsStartIsInFlightDoesNotKeepTheJob() async throws {
        let (harness, _, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        model.queueEngineAction = nil
        let id = Self.id(.rclone, "52900000-0000-4000-8000-000000000002")
        model.records[id] = Self.rcloneFolder(id, .queued)
        model.rebuildTransfers()
        // `startQueuedRcloneTransfers`'ın çağrıdan önceki adımı; yenileme sürüyor.
        model.refreshInFlight = true
        model.records[id]?.status = .downloading
        #expect(AppModel.keepsStartedRcloneJob(model.records[id]?.status) && AppModel.keepsStartedRcloneJob(.uploading))
        await model.pauseTransfers([id])
        #expect(model.records[id]?.status == .paused)
        // Arada liste yeniden kurulur (ör. başka bir aktarım eklendi), kullanıcı sürdürür.
        model.rebuildTransfers()
        await model.resumeTransfers([id])
        model.refreshInFlight = false
        let status = model.records[id]?.status
        #expect(status == .queued && status?.isActive == true)
        #expect(!AppModel.keepsStartedRcloneJob(status), "dönen iş durdurulur, kimliği sıradaki kayda yazılmaz")
        #expect(!AppModel.keepsStartedRcloneJob(.paused) && !AppModel.keepsStartedRcloneJob(.waitingForDisk) && !AppModel.keepsStartedRcloneJob(nil))
    }

    /// Yenileme motorları okuduktan sonra eklenen kayıt o yenilemede "motorda yok" sayılmaz.
    /// Madde 521: bir klasörde başka torrentlerin tuttuğu adlar: hedef ve bitince taşınacağı klasör sayılır, adı henüz
    /// denetlenmemiş torrentler, öbür motorlar ve torrentin kendisi sayılmaz.
    @Test func torrentNamesInUseCoverTheDownloadAndFinalFolders() throws {
        let (harness, _, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        let own = Self.id(.transmission, "t1")
        model.insertRecord(TransferRecord(id: own, name: "Film.mkv", status: .downloading, directory: "/tmp/d521/a"))
        model.insertRecord(TransferRecord(id: Self.id(.transmission, "t2"), name: "Dizi", status: .paused, directory: "/tmp/d521/yarim",
                                          finalDirectory: "/tmp/d521/a"))
        model.insertRecord(TransferRecord(id: Self.id(.transmission, "t3"), name: "Bekleyen", status: .paused, directory: "/tmp/d521/a",
                                          nameCheck: TorrentNameCheck(choice: .keepBoth, starts: false, staging: "/tmp/d521/s")))
        model.insertRecord(TransferRecord(id: Self.id(.aria2, "g1"), name: "baglanti.zip", status: .downloading, directory: "/tmp/d521/a"))
        model.insertRecord(TransferRecord(id: Self.id(.transmission, "t4"), name: "Baska", status: .downloading, directory: "/tmp/d521/b"))
        let folder = URL(fileURLWithPath: "/tmp/d521/a/", isDirectory: true)
        #expect(model.torrentNamesInUse(in: [folder]) == [TorrentNames.reservedKey("film.mkv"), TorrentNames.reservedKey("dizi")])
        #expect(model.torrentNamesInUse(in: [folder], except: own) == [TorrentNames.reservedKey("dizi")])
        #expect(model.torrentNamesInUse(in: [URL(fileURLWithPath: "/tmp/d521/c")]).isEmpty)
    }

    @Test func aRecordInsertedDuringARefreshIsNotTakenForRemoved() throws {
        let (harness, _, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        let id = Self.id(.transmission, "t9")
        model.refreshInFlight = true
        model.insertRecord(TransferRecord(id: id, name: "t9", status: .queued))
        model.merge(live: [:], liveEngines: [.transmission])
        #expect(model.records[id] != nil)
        model.refreshInFlight = false
        model.insertedDuringRefresh = []
        model.merge(live: [:], liveEngines: [.transmission])
        #expect(model.records[id] == nil, "sonraki yenilemede de listede yoksa kaldırılmıştır")
    }

    /// Madde 517: sonra sürdür yalnızca o anda duraklatılmış olanları, bir kez sürdürür; iptal edilebilir, çıkıştan sonra
    /// da sürer ve uygulama kapalıyken zamanı geçtiyse bırakılır (açılışta hiçbir şey kendiliğinden başlamaz). Zamanlanmış
    /// duraklatmayla birlikte durabilir.
    @Test func scheduledResumeStartsOnlyPausedTransfersOnce() async throws {
        let (harness, calls, box) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        model.clock = { now }
        let paused = Self.id(.aria2, "a1"), torrent = Self.id(.transmission, "t1"), failed = Self.id(.aria2, "a2")
        let running = Self.id(.aria2, "a3"), done = Self.id(.transmission, "t2")
        let list: [(TransferID, TransferStatus)] = [(paused, .paused), (torrent, .paused), (failed, .failed), (running, .downloading),
                                                    (done, .completed)]
        model.records[paused] = TransferRecord(id: paused, name: "a.bin", status: .paused)
        model.saveRecords(force: true)

        model.scheduleResume(afterMinutes: 10, targets: nil)
        model.schedulePause(afterMinutes: 600, targets: nil)
        now += 9 * 60
        await show(harness, list)
        #expect(calls.resumed.isEmpty && model.scheduledResume != nil)
        now += 61
        await show(harness, list)
        #expect(calls.resumed == [[paused, torrent]], "başarısız, süren ve biten dışarıda")
        #expect(model.scheduledResume == nil && model.scheduledPause != nil && calls.paused.isEmpty)
        #expect(box.items.map(\.title) == [harness.settings.t(.notifyScheduledResumeTitle)])
        #expect(box.items.first?.body == harness.settings.t(.notifyScheduledResumeBody, 2))
        now += 600
        await show(harness, list)
        #expect(calls.resumed.count == 1, "bir kez")

        model.scheduleResume(at: now + 60, targets: [torrent])
        model.cancelScheduledResume()
        now += 120
        await show(harness, list)
        #expect(calls.resumed.count == 1 && model.scheduledResume == nil && harness.settings.storedScheduledResume == nil)

        func reopen() -> AppModel {
            let reopened = AppModel(settings: AppSettings(defaults: harness.defaults, bundle: .main), supportDirectory: harness.support,
                                    keychain: RcloneKeychain(keychain: harness.support.appendingPathComponent("unused.keychain")),
                                    logDirectory: harness.support.appendingPathComponent("Logs", isDirectory: true), appLog: harness.log)
            reopened.clock = { now }
            reopened.loadRecords()
            return reopened
        }
        model.scheduleResume(afterMinutes: 30, targets: [paused, torrent])
        #expect(reopen().scheduledResume == ScheduledPause(date: now + 1800, targets: [paused]), "seçilenlerden kalan")
        now += 31 * 60
        #expect(reopen().scheduledResume == nil && harness.settings.storedScheduledResume == nil, "kapalıyken zamanı geçti")
        #expect(calls.resumed.count == 1, "açılışta hiçbir şey sürdürülmez")
    }

    /// Madde 499: sonra duraklat çıkıştan sonra da sürer (uygulama kapalıyken zamanı geçtiyse ya da seçilenlerden hiçbiri
    /// kalmadıysa bırakılır); Tüm Ayarları Sıfırla bekletmeyi bırakır ve bekletmenin duraklattıkları sürer, zamanlanmış
    /// duraklatma bir ayar olmadığından kalır.
    @Test func pauseLaterSurvivesAQuitAndResetReleasesTheHold() async throws {
        let (harness, calls, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        model.clock = { now }
        let kept = Self.id(.aria2, "a1"), gone = Self.id(.transmission, "t1"), waiting = Self.id(.aria2, "a2")
        model.records[kept] = TransferRecord(id: kept, name: "a.bin", status: .downloading)
        model.saveRecords(force: true)
        func reopen() -> AppModel {
            let reopened = AppModel(settings: AppSettings(defaults: harness.defaults, bundle: .main), supportDirectory: harness.support,
                                    keychain: RcloneKeychain(keychain: harness.support.appendingPathComponent("unused.keychain")),
                                    logDirectory: harness.support.appendingPathComponent("Logs", isDirectory: true), appLog: harness.log)
            reopened.clock = { now }
            reopened.loadRecords()
            return reopened
        }

        model.schedulePause(afterMinutes: 30, targets: [kept, gone])
        #expect(reopen().scheduledPause == ScheduledPause(date: now + 1800, targets: [kept]), "seçilenlerden kalan")
        model.schedulePause(at: now + 60, targets: [gone])
        #expect(reopen().scheduledPause == nil && harness.settings.storedScheduledPause == nil, "seçilenlerden hiçbiri kalmadı")
        model.schedulePause(afterMinutes: 30, targets: nil)
        #expect(reopen().scheduledPause == ScheduledPause(date: now + 1800, targets: nil))
        now += 31 * 60
        #expect(reopen().scheduledPause == nil && harness.settings.storedScheduledPause == nil, "kapalıyken zamanı geçti")
        #expect(calls.paused.isEmpty, "açılışta hiçbir şey duraklatılmaz")

        model.schedulePause(afterMinutes: 10, targets: nil)
        model.setQueueHeld(true)
        await show(harness, [(waiting, .queued)])
        #expect(model.pausedForQueueHold == [waiting])
        await show(harness, [(waiting, .paused)])
        model.resetAllSettings()
        await model.queueTask?.value
        #expect(calls.resumed == [[waiting]] && model.pausedForQueueHold.isEmpty)
        #expect(!AppSettings(defaults: harness.defaults, bundle: .main).queueHeld)
        #expect(model.scheduledPause != nil && harness.settings.storedScheduledPause == model.scheduledPause, "bir ayar değil")
    }

    @Test func itemLimitsReachAria2OptionsAndTheRcloneJob() async throws {
        let (harness, _, _) = try make()
        defer { harness.cleanUp() }
        let model = harness.model
        let link = Self.id(.aria2, "a1"), upload = Self.id(.rclone, "r1"), torrent = Self.id(.transmission, "t1")
        let folder = RcloneSpec(srcFs: "/tmp/klasor", srcRemote: nil, dstFs: "sunucu:yedek/klasor", dstRemote: nil, isDirectory: true)
        model.records[link] = TransferRecord(id: link, name: "a.bin", status: .downloading)
        model.records[upload] = TransferRecord(id: upload, name: "klasor", status: .queued, direction: .upload, rclone: folder)
        model.records[torrent] = TransferRecord(id: torrent, name: "t", status: .downloading)
        model.injectForPreview([
            Transfer(id: link, name: "a.bin", status: .downloading, direction: .download),
            Transfer(id: upload, name: "klasor", status: .queued, direction: .upload),
            Transfer(id: torrent, name: "t", status: .downloading, direction: .download),
        ])
        var sent: [(String, [String: String])] = []
        model.aria2ItemOptions = { gid, options in sent.append((gid, options)) }

        await model.setItemLimit(500, for: [link, upload, torrent])
        #expect(sent.map(\.0) == ["a1"] && sent.first?.1 == ["max-download-limit": "500000"])
        #expect(model.records[link]?.speedLimitKB == 500 && model.records[upload]?.speedLimitKB == 500)
        #expect(model.records[torrent]?.speedLimitKB == nil, "torrentlerin sınırı Ayarlar sekmesinde")
        #expect(model.itemLimit([link, upload]) == 500)

        var spec = folder
        spec.speedLimitKB = model.records[upload]?.speedLimitKB
        #expect(spec.config["BwLimitFile"] == .string("500000B") && spec.config["Transfers"] == .number(1))

        await model.setItemLimit(nil, for: [link])
        #expect(sent.last?.1 == ["max-download-limit": "0"] && model.records[link]?.speedLimitKB == nil)

        // Kayıt: yeni alanlar saklanır, eski dosyalarda varsayılanlar.
        var record = try #require(model.records[upload])
        record.pausedForQueueHold = true
        let decoded = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.speedLimitKB == 500 && decoded.pausedForQueueHold)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        json["speedLimitKB"] = nil
        json["pausedForQueueHold"] = nil
        let old = try JSONDecoder().decode(TransferRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.speedLimitKB == nil && !old.pausedForQueueHold)
    }
}

/// Bantlar ve pencereler: kuyruk bandı ve zamanlanmış duraklatma bandı en dar içerik genişliğinde (290 nk) ve 600 nk'de
/// tek satır; Sonra Duraklat ve Hız Sınırı pencereleri kendi genişliklerinde. Her dil tek alt süreçte.
@Suite struct QueueControlLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func queueBannersAndSheetsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runQueueControlLayouts(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 genişliği aşıyor ya da boş; 60 bant en dar içerik genişliğine sığmıyor; 61 bandın yüksekliği
    ///   genişliğe bağlı.
    static func runQueueControlLayouts(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let selected = TransferID(engine: .aria2, native: "a1")
            settings.queueHeld = true
            model.scheduledPause = ScheduledPause(date: Date().addingTimeInterval(86_400 * 3), targets: [selected])
            model.scheduledResume = ScheduledPause(date: Date().addingTimeInterval(86_400 * 4), targets: nil)
            let banner = { QueueControlBanner(model: model, settings: settings) }
            let minimum = NSHostingController(rootView: banner()).sizeThatFits(in: CGSize(width: 1, height: 10_000))
            guard minimum.width <= MainWindowLayout.narrowestContentWidth else {
                FileHandle.standardError.write(Data("\(language) queue banner needs \(minimum.width)\n".utf8))
                return 60
            }
            var heights: [CGFloat] = []
            for width in [MainWindowLayout.narrowestContentWidth, 600] {
                heights.append(NSHostingController(rootView: banner()).sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
                let code = fitsWidth(AnyView(banner()), width: Int(width), minimumHeight: 20, name: "\(language)-queue-banner-\(Int(width))")
                if code != 0 { return code }
            }
            guard let first = heights.first, heights.allSatisfy({ abs($0 - first) < 1 }), first > 20 else {
                FileHandle.standardError.write(Data("\(language) queue banner heights \(heights)\n".utf8))
                return 61
            }
            model.records[selected] = TransferRecord(id: selected, name: "a.bin", status: .downloading,
                                                     rclone: nil)
            let upload = TransferID(engine: .rclone, native: "r1")
            model.records[upload] = TransferRecord(id: upload, name: "klasor", status: .queued, direction: .upload,
                                                   rclone: RcloneSpec(srcFs: "/tmp/k", srcRemote: nil, dstFs: "s:k", dstRemote: nil, isDirectory: true))
            model.injectForPreview([Transfer(id: selected, name: "a.bin", status: .downloading, direction: .download),
                                    Transfer(id: upload, name: "klasor", status: .queued, direction: .upload)])
            let sheets: [(String, AnyView, Int)] = [
                ("pauseLater", AnyView(PauseLaterSheet(request: PauseLaterRequest(selection: [selected]))), 360),
                ("resumeLater", AnyView(PauseLaterSheet(request: PauseLaterRequest(selection: [selected], resumes: true))), 360),
                ("itemLimit", AnyView(ItemLimitSheet(request: ItemLimitRequest(ids: [selected, upload]))), 340),
            ]
            for (name, sheet, width) in sheets {
                let code = fitsWidth(AnyView(sheet.environment(model).environment(settings)), width: width, minimumHeight: 120,
                                     name: "\(language)-\(name)-sheet")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
