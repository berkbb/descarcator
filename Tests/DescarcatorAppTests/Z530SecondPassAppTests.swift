// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Boş alan sorularını sayan sahte sondaj (madde 530): boş alan yalnızca kararı ona bağlı aktarım için okunur.
final class Z530CapacityCountingProbe: DiskProbing, @unchecked Sendable {
    let base: FakeDiskProbe
    private let lock = NSLock()
    private var capacities = 0
    init(_ base: FakeDiskProbe) { self.base = base }
    func takeCapacityCount() -> Int { lock.withLock { defer { capacities = 0 }; return capacities } }
    func mounts() -> [MountEntry] { base.mounts() }
    func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?) { base.identity(ofVolumeAt: mountPath) }
    func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? {
        lock.withLock { capacities += 1 }
        return base.capacity(ofVolumeAt: mountPath)
    }
    func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? { base.ejectInfo(ofVolumeAt: mountPath) }
}

/// Madde 530, ikinci tur: listenin yalnızca girdisi değişince yeniden kurulması, kayıt dosyasının sırası ve arka planda
/// yazılması, boş alanın yalnızca gerektiğinde okunması, Sıra menüsünün ve kenar çubuğu sayılarının tek geçişi. Her biri
/// önbelleksiz ya da eski hesapla karşılaştırılır. Motor başlatılmaz; geçici klasörler.
@Suite @MainActor struct Z530SecondPassTests {
    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let store: TestDefaults
        let root: URL
        var recordsFile: URL { root.appendingPathComponent("support/transfers.json") }
        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }
        func folder(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    private func makeSetup() throws -> Setup {
        let store = try TestDefaults("DescarcatorZ530Second")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home/Library", isDirectory: true), withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.notifyOnFinish = false
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.sandboxHome = root.appendingPathComponent("home", isDirectory: true)
        model.notificationSink = { _ in }
        model.sleepGuard = FakeSleepGuard()
        model.powerProvider = { PowerSnapshot(source: .ac, hasBattery: true, batteryPercent: 80, isCharging: true) }
        model.diskProbe = FakeDiskProbe()
        return Setup(model: model, settings: settings, store: store, root: root)
    }

    private func id(_ engine: EngineKind, _ native: String) -> TransferID { TransferID(engine: engine, native: native) }

    // MARK: Listenin yeniden kurulması

    /// Girdilerden biri değişmedikçe liste kurulmaz; her girdi değişiminden sonra kurulur ve sonuç önbelleksiz kurmayla
    /// aynıdır (liste, toplam hızlar, seçim).
    @Test func z530TheListIsRebuiltOnlyWhenAnInputChangedAndMatchesTheUncachedList() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let link = id(.aria2, "link"), paused = id(.aria2, "paused"), torrent = id(.transmission, "torrent")
        let server = id(.rclone, "server"), queued = id(.rclone, "queued"), stopped = id(.aria2, "stopped")
        model.records[link] = TransferRecord(id: link, name: "link.iso", status: .downloading, totalBytes: 1_000, completedBytes: 10, queueOrder: 0)
        model.records[paused] = TransferRecord(id: paused, name: "paused.iso", status: .paused, totalBytes: 1_000, completedBytes: 400, queueOrder: 1)
        model.records[torrent] = TransferRecord(id: torrent, name: "torrent", status: .seeding, totalBytes: 2_000, completedBytes: 2_000, queueOrder: 2)
        model.records[server] = TransferRecord(id: server, name: "server.bin", status: .downloading, totalBytes: 500, queueOrder: 3)
        model.records[queued] = TransferRecord(id: queued, name: "queued.bin", status: .queued, totalBytes: 500, queueOrder: 4)
        model.records[stopped] = TransferRecord(id: stopped, name: "stopped.iso", status: .stopped, queueOrder: 5)
        var live: [TransferID: Transfer] = [:]
        for key in [link, paused, torrent] { live[key] = try #require(model.records[key]).transfer }
        live[link]?.downloadSpeed = 700
        live[paused]?.completedBytes = 0
        live[torrent]?.uploadSpeed = 30

        /// Önbellekli kurma, ardından önbelleksiz kurma: ikisi de aynı listeyi, toplamları ve seçimi verir.
        func check(_ note: String, rebuilds: Bool) {
            let before = model.rebuildCount
            model.rebuildTransfers(live: live)
            #expect((model.rebuildCount > before) == rebuilds, "\(note): kuruldu mu")
            let cached = (model.transfers, model.totalDownloadSpeed, model.totalUploadSpeed, model.selection)
            model.rebuildMemo = nil
            model.rebuildTransfers(live: live)
            #expect(model.transfers == cached.0, "\(note): liste")
            #expect(model.totalDownloadSpeed == cached.1 && model.totalUploadSpeed == cached.2, "\(note): toplam hızlar")
            #expect(model.selection == cached.3, "\(note): seçim")
            // Aynı girdilerle bir kez daha: kurulmaz.
            let settled = model.rebuildCount
            model.rebuildTransfers(live: live)
            #expect(model.rebuildCount == settled, "\(note): değişiklik yokken kurulmaz")
        }
        check("first", rebuilds: true)
        #expect(model.transfers.map(\.id) == [link, paused, torrent, server, queued, stopped])
        #expect(model.totalDownloadSpeed == 700 && model.totalUploadSpeed == 30)
        check("nothing changed", rebuilds: false)

        // Kayıt yerinde değişti.
        model.records[paused]?.labels = ["films"]
        check("record changed in place", rebuilds: true)
        #expect(model.transfers.first { $0.id == paused }?.labels == ["films"])
        model.records[stopped] = nil
        check("record removed", rebuilds: true)
        #expect(!model.transfers.contains { $0.id == stopped })
        // Canlı aktarım değişti.
        live[link]?.downloadSpeed = 900
        check("live speed", rebuilds: true)
        #expect(model.totalDownloadSpeed == 900)
        // Diskteki baytı gösterilen duraklatılmış indirme (madde 111).
        model.pausedBytesOnDisk.insert(paused)
        check("bytes on disk", rebuilds: true)
        #expect(model.transfers.first { $0.id == paused }?.completedBytes == 400)
        // rclone ilerlemesi.
        model.rcloneProgress[server] = AppModel.RcloneProgress(speed: 55, eta: 9)
        check("rclone progress", rebuilds: true)
        #expect(model.transfers.first { $0.id == server }?.downloadSpeed == 55)
        // Kuyruk bekletiliyor (madde 105): sıradaki rclone aktarımı ve bekletmenin duraklattığı.
        setup.settings.queueHeld = true
        check("queue held", rebuilds: true)
        #expect(model.transfers.first { $0.id == queued }?.noteKey == .heldInQueue)
        model.pausedForQueueHold.insert(paused)
        check("paused for queue hold", rebuilds: true)
        #expect(model.transfers.first { $0.id == paused }?.noteKey == .heldInQueue)
        model.startNowRcloneTransfers.insert(queued)
        check("start now", rebuilds: true)
        #expect(model.transfers.first { $0.id == queued }?.noteKey == nil)
        setup.settings.queueHeld = false
        check("queue released", rebuilds: true)
        // Motor çöktü (madde 525): satırı veri taşıyor görünmez. Canlı veri de yok.
        live[link] = nil
        model.engineStates[.aria2] = .failed(message: "gone")
        check("engine failed", rebuilds: true)
        #expect(model.transfers.first { $0.id == link }?.noteKey == .engineNotRunning)
        // Görünen satır dışarıdan değişti (madde 447): liste girdilerden yeniden kurulur.
        model.records[link]?.status = .failed
        model.records[link]?.note = .blockedByMacOS
        check("blocked", rebuilds: true)
        #expect(model.transfers.first { $0.id == link }?.noteKey == .blockedByMacOS)
        model.clearVisibleNote(.blockedByMacOS, of: link)
        #expect(model.transfers.first { $0.id == link }?.noteKey == nil)
        check("row changed outside", rebuilds: true)
        #expect(model.transfers.first { $0.id == link }?.noteKey == .blockedByMacOS)
        // Seçim, liste kurulmasa da görünenlerle sınırlanır.
        model.selection = [paused, id(.aria2, "gone")]
        check("selection", rebuilds: false)
        #expect(model.selection == [paused])
        // Örnek aktarımlar verildi (görünüm testleri): sonraki kurma kayıtlara döner.
        model.injectForPreview([])
        check("injected list", rebuilds: true)
        #expect(model.transfers.count == 5)
    }

    /// Transmission çalışırken listesi okunamayan yenilemede torrentlerin önceki satırları kalır; aynı girdilerle yeniden
    /// kurmak (ya da kurmamak) aynı listeyi verir, disk beklemesinin kayıttan yazdıkları dahil.
    @Test func z530TorrentRowsKeptFromTheLastListAreStableWhenNothingChanged() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        model.engineStates[.transmission] = .running(version: "test")
        let seeding = id(.transmission, "seeding"), waiting = id(.transmission, "waiting")
        model.records[seeding] = TransferRecord(id: seeding, name: "seeding", status: .seeding, totalBytes: 100, completedBytes: 100, queueOrder: 0)
        model.records[waiting] = TransferRecord(id: waiting, name: "waiting", status: .downloading, totalBytes: 100, completedBytes: 40, queueOrder: 1)
        var live: [TransferID: Transfer] = [:]
        for key in [seeding, waiting] { live[key] = try #require(model.records[key]).transfer }
        live[seeding]?.uploadSpeed = 77
        live[waiting]?.downloadSpeed = 5
        model.rebuildTransfers(live: live)
        #expect(model.totalUploadSpeed == 77)
        // Disk beklemesi kayda yazıldı; bu yenilemede Transmission'ın listesi yok.
        model.records[waiting]?.diskWait = DiskWait(reason: .diskMissing, volume: DiskVolume(mountPath: "/Volumes/Z530", name: "Z530"), since: Date())
        model.records[waiting]?.status = .waitingForDisk
        model.rebuildTransfers()
        let kept = model.transfers
        #expect(kept.map(\.id) == [seeding, waiting], "torrentlerin önceki satırları kalır")
        #expect(kept[0].uploadSpeed == 77)
        #expect(kept[1].status == .waitingForDisk && kept[1].downloadSpeed == 0 && kept[1].completedBytes == 40)
        let count = model.rebuildCount
        model.rebuildTransfers()
        #expect(model.rebuildCount == count && model.transfers == kept)
        model.rebuildMemo = nil
        model.rebuildTransfers()
        #expect(model.rebuildCount == count + 1 && model.transfers == kept, "önbelleksiz kurma aynı listeyi verir")
    }

    /// Yenileme listeyi iki kez kurmaz: boşta (hiçbir girdi değişmeden) hiç kurmaz, kayıt değişince kurar.
    @Test func z530AnIdleRefreshDoesNotRebuildTheList() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        for index in 0..<30 {
            let key = id(index % 2 == 0 ? .aria2 : .rclone, "idle-\(index)")
            model.records[key] = TransferRecord(id: key, name: "f\(index)", status: .completed, totalBytes: 10, completedBytes: 10,
                                                finishedAt: Date(), quarantined: true, notified: true)
        }
        await model.refresh()
        let listed = model.transfers
        #expect(listed.count == 30)
        let count = model.rebuildCount
        await model.refresh()
        await model.refresh()
        #expect(model.rebuildCount == count, "boştaki yenileme listeyi yeniden kurmaz")
        #expect(model.transfers == listed)
        let first = try #require(listed.first).id
        model.records[first]?.labels = ["z530"]
        await model.refresh()
        #expect(model.rebuildCount > count)
        #expect(model.transfers.first { $0.id == first }?.labels == ["z530"])
    }

    /// Motorların aynı durumu yeniden bildirdiği birleştirme (duraklatılmış ve gönderilen aktarımlar) kayıtları değiştirmez ve
    /// listeyi yeniden kurdurmaz; değişen tek bir aktarım kaydı da listeyi de günceller.
    @Test func z530MergingTheSameEngineStateAgainChangesNothingAndDoesNotRebuild() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        model.engineStates[.aria2] = .running(version: "test")
        model.engineStates[.transmission] = .running(version: "test")
        var live: [TransferID: Transfer] = [:]
        for index in 0..<20 {
            let key = id(index % 2 == 0 ? .aria2 : .transmission, "same-\(index)")
            let record = TransferRecord(id: key, name: "s\(index)", status: index % 4 == 1 ? .seeding : .paused, totalBytes: 100,
                                        completedBytes: index % 4 == 1 ? 100 : 30, sawIncomplete: true, queueOrder: Double(index))
            model.records[key] = record
            live[key] = record.transfer
        }
        let engines: Set<EngineKind> = [.aria2, .transmission]
        model.merge(live: live, liveEngines: engines)
        let records = model.records, listed = model.transfers
        #expect(listed.count == 20)
        model.recordsDirty = false
        let count = model.rebuildCount
        // Yeni okunmuş, içeriği aynı durumlar (her yenilemede yeni bir sözlük gelir).
        model.merge(live: Dictionary(uniqueKeysWithValues: live.map { ($0.key, $0.value) }), liveEngines: engines)
        model.rebuildTransfers(live: live)
        #expect(model.rebuildCount == count, "aynı durum listeyi yeniden kurdurmaz")
        #expect(model.records == records && model.transfers == listed && !model.recordsDirty)
        // Bir aktarım ilerledi: kaydı ve satırı güncellenir.
        let moved = id(.aria2, "same-0")
        live[moved]?.completedBytes = 60
        model.merge(live: live, liveEngines: engines)
        #expect(model.rebuildCount == count + 1)
        #expect(model.records[moved]?.completedBytes == 60 && model.recordsDirty)
        #expect(model.transfers.first { $0.id == moved }?.completedBytes == 60)
        model.rebuildMemo = nil
        let cached = model.transfers
        model.rebuildTransfers(live: live)
        #expect(model.transfers == cached)
    }

    // MARK: Kayıt dosyası

    private func sampleRecords(_ count: Int) -> [TransferRecord] {
        (0..<count).map { index in
            let engine: EngineKind = [.aria2, .transmission, .rclone][index % 3]
            // Eklenme zamanları çakışır: eşitlikte kimlik belirler.
            return TransferRecord(id: id(engine, String(format: "z530-%03d", (index * 37) % count)), name: "t\(index)", status: .paused,
                                  totalBytes: Int64(index), addedAt: Date(timeIntervalSince1970: Double(1_790_000_000 + (index * 7) % 11)))
        }
    }

    /// Dosyadaki sıra kayıtların kendisini `(addedAt, id)` ile sıralamakla aynıdır ve yazılan baytlar aynıdır.
    @Test func z530TheSavedFileHasTheSameOrderAndBytesAsSortingTheRecords() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let records = sampleRecords(60)
        let expected = records.sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
        #expect(AppModel.inSaveOrder(records) == expected)
        #expect(AppModel.inSaveOrder([]).isEmpty)
        for record in records { model.records[record.id] = record }
        model.pausedForBattery = [records[3].id]
        model.pausedForQueueHold = [records[4].id]
        model.filePromiseTransfers = [records[5].id]
        model.saveRecords(force: true)
        let reference = setup.root.appendingPathComponent("reference.json")
        try TransferRecordStore(url: reference).save(expected.filter { $0.id != records[5].id }.map { record in
            var record = record
            record.pausedForBattery = record.id == records[3].id
            record.pausedForQueueHold = record.id == records[4].id
            return record
        })
        #expect(try Data(contentsOf: setup.recordsFile) == Data(contentsOf: reference))
    }

    /// Yenilemenin arka plandaki yazması aynı dosyayı yazar; döndüğünde dosya disktedir. Yazma sürerken gelen zorla kaydetme
    /// onu bekler: dosyada en son hâl kalır (eski hâl yenisinin üzerine yazılmaz).
    @Test func z530TheBackgroundSaveWritesTheSameFileAndNeverOverwritesALaterForcedSave() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let records = sampleRecords(40)
        for record in records { model.records[record.id] = record }
        // Değişmediyse yazılmaz.
        await model.saveRecordsInBackground()
        #expect(!FileManager.default.fileExists(atPath: setup.recordsFile.path))
        model.recordsDirty = true
        await model.saveRecordsInBackground()
        #expect(!model.recordsDirty)
        let reference = setup.root.appendingPathComponent("reference.json")
        try TransferRecordStore(url: reference).save(records.sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) })
        #expect(try Data(contentsOf: setup.recordsFile) == Data(contentsOf: reference))

        // Arka plan yazması sürerken (ya da sırasını beklerken) zorla kaydetme: dosyada zorla kaydedilen hâl kalır.
        let second = try makeSetup()
        defer { second.cleanUp() }
        for round in 0..<20 {
            let model = second.model
            for record in sampleRecords(200) { model.records[record.id] = record }
            let marker = id(.aria2, "z530-marker")
            model.records[marker] = TransferRecord(id: marker, name: "before-\(round)", status: .paused)
            model.recordsDirty = true
            let background = Task { await second.model.saveRecordsInBackground() }
            // Görev ana aktörde başlayıp yazmayı kuyruğa verene dek sıra ona bırakılır.
            await Task.yield()
            model.records[marker]?.name = "after-\(round)"
            model.saveRecords(force: true)
            await background.value
            guard case .loaded(let loaded) = TransferRecordStore(url: second.recordsFile).load() else {
                Issue.record("dosya okunamadı")
                return
            }
            #expect(loaded.first { $0.id == marker }?.name == "after-\(round)", "tur \(round)")
            #expect(loaded.count == 201)
            // Sonraki turda arka plan yazması yeniden çalışsın diye son yazmanın zamanı unutulur (yeni model).
            second.model.records = [:]
            try? FileManager.default.removeItem(at: second.recordsFile)
            second.model.forgetLastSaveForTests()
        }
    }

    /// Zorlanmayan yazmalar en çok `saveSpacing` saniyede bir olur; aralık modelin saatiyle ölçülür (gerçek zaman beklenmez,
    /// yükten etkilenmez). Zorla kaydetme aralığı beklemez ve aralığı yeniden başlatır. İki yol da (ana aktörde ve arka planda).
    @Test func z530UnforcedSavesKeepTheirSpacingByTheModelClock() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = start
        model.clock = { now }
        let key = id(.aria2, "z530-spacing")
        func savedName() -> String? {
            guard case .loaded(let loaded) = TransferRecordStore(url: setup.recordsFile).load() else { return nil }
            return loaded.first { $0.id == key }?.name
        }
        func change(_ name: String) {
            model.records[key] = TransferRecord(id: key, name: name, status: .paused)
            model.recordsDirty = true
        }
        let spacing = AppModel.saveSpacing
        for background in [false, true] {
            func save() async {
                if background { await model.saveRecordsInBackground() } else { model.saveRecords() }
            }
            let tag = background ? "background" : "main"
            change("\(tag)-1")
            await save()
            #expect(savedName() == "\(tag)-1", "ilk yazma beklemez")
            // Aralık dolmadan: yazılmaz, kayıtlar "değişti" kalır.
            change("\(tag)-2")
            now += spacing - 0.001
            await save()
            #expect(savedName() == "\(tag)-1")
            #expect(model.recordsDirty)
            // Aralık dolunca yazılır.
            now += 0.001
            await save()
            #expect(savedName() == "\(tag)-2")
            #expect(!model.recordsDirty)
            // Zorla kaydetme aralığı beklemez ve aralığı yeniden başlatır.
            change("\(tag)-3")
            now += 1
            model.saveRecords(force: true)
            #expect(savedName() == "\(tag)-3")
            change("\(tag)-4")
            now += spacing - 0.001
            await save()
            #expect(savedName() == "\(tag)-3")
            now += spacing
            await save()
            #expect(savedName() == "\(tag)-4")
            now += spacing
        }
    }

    /// Yazılamazsa eskisi gibi: kayıtlar "değişti" kalır, söylenir ve sonraki yenileme yeniden dener.
    @Test func z530AFailedBackgroundSaveIsReportedAndRetried() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        // Destek klasörünün yerinde bir dosya: klasör oluşturulamaz, yazılamaz.
        let support = setup.root.appendingPathComponent("support")
        try? FileManager.default.removeItem(at: support)
        try Data("x".utf8).write(to: support)
        let key = id(.aria2, "z530-fail")
        model.records[key] = TransferRecord(id: key, name: "kept", status: .paused)
        model.recordsDirty = true
        model.toast = nil
        await model.saveRecordsInBackground()
        #expect(model.recordsDirty, "yazılamayan kayıtlar değişti kalır")
        #expect(model.toast?.message == setup.settings.t(.errorSaveFailed))
        // Engel kalkınca sonraki yenileme yazar (5 saniyelik aralık başarısız yazmayla başlamaz).
        try FileManager.default.removeItem(at: support)
        await model.saveRecordsInBackground()
        #expect(!model.recordsDirty)
        guard case .loaded(let loaded) = TransferRecordStore(url: setup.recordsFile).load() else {
            Issue.record("dosya okunamadı")
            return
        }
        #expect(loaded.map(\.name) == ["kept"])
    }

    // MARK: Boş alan

    /// Boş alan yalnızca diske yazan (sırada ya da inen) aktarımın birimi için okunur; kararlar her kayıt için ayrı ayrı,
    /// boş alan okunarak hesaplananlarla aynıdır: dolu diskte inen bekler, duraklatılmış, biten ve gönderilen beklemez,
    /// diski takılı olmayan gönderim boş alan okunmadan bekler.
    @Test func z530FreeSpaceIsReadOnlyForTransfersThatWriteAndVerdictsAreUnchanged() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let full = try setup.folder("full"), roomy = try setup.folder("roomy"), gone = try setup.folder("gone")
        let fake = FakeDiskProbe()
        fake.attach(full.path, name: "Z530Full", uuid: "Z530-FULL", free: 1_000)
        fake.attach(roomy.path, name: "Z530Roomy", uuid: "Z530-ROOMY")
        fake.attach(gone.path, name: "Z530Gone", uuid: "Z530-GONE")
        let probe = Z530CapacityCountingProbe(fake)
        model.diskProbe = probe
        var live: [TransferID: Transfer] = [:]
        func add(_ native: String, _ engine: EngineKind, _ status: TransferStatus, _ folder: URL, done: Bool = false) -> TransferID {
            let key = id(engine, native)
            let record = TransferRecord(id: key, name: native, status: status, directory: folder.path, totalBytes: 50_000_000_000,
                                        completedBytes: done ? 50_000_000_000 : 10)
            model.records[key] = record
            if engine != .rclone { live[key] = record.transfer }
            return key
        }
        let pausedLink = add("pausedLink", .aria2, .paused, full)
        let seeding = add("seeding", .transmission, .seeding, full, done: true)
        let finishedTorrent = add("finishedTorrent", .transmission, .completed, full, done: true)
        let pausedTorrent = add("pausedTorrent", .transmission, .paused, roomy)
        let goneSeeding = add("goneSeeding", .transmission, .seeding, gone, done: true)
        model.refreshDiskMounts()
        model.rebuildTransfers(live: live)

        /// Eski hesap: her kayıt için boş alanı okuyan durumla verilen karar.
        func expectedWaits() -> [TransferID: DiskWait.Reason] {
            var waits: [TransferID: DiskWait.Reason] = [:]
            for record in model.records.values where record.diskWait == nil {
                guard let status = record.id.engine == .rclone ? record.status : live[record.id]?.status else { continue }
                let verdict = DiskWaitRules.verdict(status: status, total: record.totalBytes, completed: record.completedBytes, problem: nil,
                                                    failedNow: false, state: model.diskState(for: record), readsOnly: record.direction == .upload)
                if case .wait(let reason, _, _) = verdict { waits[record.id] = reason }
            }
            return waits
        }
        func waiting() -> [TransferID: DiskWait.Reason] {
            Dictionary(uniqueKeysWithValues: model.records.values.compactMap { record in record.diskWait.map { (record.id, $0.reason) } })
        }

        // Yalnızca duraklatılmış, biten ve gönderilenler: kimse beklemez, boş alan hiç okunmaz.
        var expected = expectedWaits()
        #expect(expected.isEmpty)
        model.refreshDiskMounts()
        _ = probe.takeCapacityCount()
        await model.checkDisks(live: live)
        #expect(probe.takeCapacityCount() == 0, "yazmayan aktarımlar için boş alan okunmaz")
        #expect(waiting().isEmpty)
        #expect(model.records[seeding]?.volume?.uuid == "Z530-FULL", "disk yine ilk görüldüğünde kayda yazılır")

        // Dolu diske inen ve yeri olan diske inen: boş alan yalnızca bu iki birim için, birer kez okunur.
        let downloading = add("downloading", .aria2, .downloading, full)
        let queued = add("queued", .aria2, .queued, full)
        let fits = add("fits", .rclone, .downloading, roomy)
        model.records[fits]?.totalBytes = 1_000
        model.rebuildTransfers(live: live)
        model.refreshDiskMounts()
        expected = expectedWaits()
        #expect(expected == [downloading: .notEnoughSpace, queued: .notEnoughSpace])
        model.refreshDiskMounts()
        _ = probe.takeCapacityCount()
        await model.checkDisks(live: live)
        #expect(probe.takeCapacityCount() == 2, "boş alan yalnızca yazan aktarımların iki birimi için okunur")
        #expect(waiting() == expected)
        #expect(model.records[downloading]?.diskWait?.available == 1_000)
        #expect([pausedLink, seeding, finishedTorrent, pausedTorrent, fits].allSatisfy { model.records[$0]?.diskWait == nil })

        // Disk çıktı: gönderilen torrent boş alan okunmadan bekler.
        fake.eject(gone.path)
        model.refreshDiskMounts()
        expected = expectedWaits()
        #expect(expected == [goneSeeding: .diskMissing])
        model.refreshDiskMounts()
        await model.checkDisks(live: live)
        #expect(model.records[goneSeeding]?.diskWait?.reason == .diskMissing)
        #expect(model.records[pausedTorrent]?.diskWait == nil)
    }

    // MARK: Sıra menüsü ve kenar çubuğu

    /// `possibleMoves` dört `canMove` sorusunun eski yanıtlarıyla aynıdır: boş seçim, uçlardaki ve ortadaki aktarımlar,
    /// hepsi ve süzgecin göstermedikleri.
    @Test func z530PossibleMovesMatchTheFourSeparateAnswers() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        var ids: [TransferID] = []
        for index in 0..<9 {
            let key = id(.rclone, "move-\(index)")
            model.records[key] = TransferRecord(id: key, name: "m\(index)", status: index % 3 == 0 ? .paused : .completed, queueOrder: Double(index))
            ids.append(key)
        }
        model.rebuildTransfers()
        func old(_ chosen: Set<TransferID>, _ move: QueueMove) -> Bool {
            let visible = model.visibleTransfersInQueueOrder.map(\.id)
            guard !chosen.intersection(visible).isEmpty else { return false }
            return QueueOrder.moving(chosen.intersection(visible), in: visible, move) != visible
        }
        let selections: [Set<TransferID>] = [[], [ids[0]], [ids[8]], [ids[4]], [ids[0], ids[1]], [ids[3], ids[6]], Set(ids),
                                             [id(.aria2, "unknown")], [ids[1], id(.aria2, "unknown")]]
        for filter in [SidebarItem.filter(.all), .filter(.paused), .filter(.failed), .remote("z530")] {
            model.sidebarSelection = filter
            for chosen in selections {
                let moves = model.possibleMoves(chosen)
                for move in QueueMove.allCases {
                    #expect(moves.contains(move) == old(chosen, move), "\(filter) \(chosen.map(\.native).sorted()) \(move)")
                    #expect(model.canMove(chosen, move) == old(chosen, move))
                }
            }
        }
        model.sidebarSelection = .filter(.all)
        #expect(model.possibleMoves([ids[0]]) == [.down, .bottom])
        #expect(model.possibleMoves(Set(ids)).isEmpty)
    }

    /// Kenar çubuğunun tek geçişteki sayıları her süzgecin `count(for:)` sayısıdır.
    @Test func z530FilterCountsMatchCountingEachFilter() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        #expect(model.filterCounts.isEmpty)
        let statuses: [TransferStatus] = [.queued, .downloading, .uploading, .seeding, .paused, .completed, .failed, .stopped, .waitingForDisk,
                                          .checking, .fetchingMetadata, .completed, .paused]
        for (index, status) in statuses.enumerated() {
            let key = id(.rclone, "count-\(index)")
            model.records[key] = TransferRecord(id: key, name: "c\(index)", status: status)
        }
        model.rebuildTransfers()
        #expect(model.transfers.count == statuses.count)
        let counts = model.filterCounts
        for filter in TransferFilter.allCases { #expect((counts[filter] ?? 0) == model.count(for: filter), "\(filter)") }
        #expect(counts[.all] == statuses.count)
    }
}
