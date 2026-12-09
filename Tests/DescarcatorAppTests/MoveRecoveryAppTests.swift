// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 523: yarıda kalan taşımalar, modelde (motor gerekmez). "Diskler" sınamanın kendi geçici klasörleridir
/// (`FakeDiskProbe`); gerçek bir birime dokunulmaz.
@Suite @MainActor struct MoveRecoveryModelTests {
    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let probe: FakeDiskProbe
        /// Başlangıç diskindeki "eski klasör" ve sahte diskteki hedef.
        let source: URL
        let disk: URL
        let target: URL
        let cleanUp: () -> Void
    }

    static let id = TransferID(engine: .transmission, native: "0123456789abcdef0123456789abcdef01234567")

    private func makeModel(free: Int64 = 50_000_000_000) throws -> Setup {
        let store = try TestDefaults("DescarcatorMoves")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory)
            .appendingPathComponent("DescarcatorMoves-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("yarim", isDirectory: true)
        let disk = root.appendingPathComponent("USB", isDirectory: true)
        let target = disk.appendingPathComponent("Filmler", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("film"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let probe = FakeDiskProbe()
        probe.attach(disk.path, name: "USB Fake", uuid: "USB-UUID-A", free: free, total: 16_000_000_000)
        model.diskProbe = probe
        model.refreshDiskMounts()
        return Setup(model: model, settings: settings, probe: probe, source: source, disk: disk, target: target, cleanUp: {
            store.remove()
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: root)
        })
    }

    /// İki dosyalı torrent: `a.bin` (600 bayt) ve `b.bin` (400 bayt), ikisi de tam.
    static let files = [TransferFile(path: "film/a.bin", length: 600, completed: 600), TransferFile(path: "film/b.bin", length: 400, completed: 400)]

    private func record(_ setup: Setup, status: TransferStatus = .seeding, final: Bool = false) -> TransferRecord {
        TransferRecord(id: Self.id, name: "film", status: status, directory: setup.source.path, totalBytes: 1000, completedBytes: 1000,
                       finalDirectory: final ? setup.target.path : nil)
    }

    private func write(_ bytes: Int, _ path: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }

    /// Başka birime taşıma hedefe sığmıyorsa: kullanıcının taşıması iletiyle reddedilir, kendiliğinden taşıma hedef diskte yer
    /// bekler (bekleme hedefin diskini ve eski klasörde duran veriyi gösterir). Aynı birimde taşıma denetlenmez.
    @Test func aMoveToAnotherVolumeThatCannotFitIsRefused() async throws {
        let setup = try makeModel(free: 100)
        defer { setup.cleanUp() }
        let model = setup.model
        try write(600, "film/a.bin", in: setup.source)
        try write(400, "film/b.bin", in: setup.source)
        model.records[Self.id] = record(setup)

        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: setup.target, automatic: false) == nil)
        #expect(model.alert?.title == setup.settings.t(.moveDataTitle))
        #expect(model.alert?.message == setup.settings.t(.moveDataNoSpace, "USB Fake", setup.settings.bytes(1000), setup.settings.bytes(100)))
        #expect(model.records[Self.id]?.moveTarget == nil && model.records[Self.id]?.diskWait == nil, "hiçbir şey değişmedi")

        // Aynı birimde taşıma yeniden adlandırmadır: yer denetlenmez.
        let near = setup.source.deletingLastPathComponent().appendingPathComponent("baska", isDirectory: true)
        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: near, automatic: false)?.resumes == false)

        // Kendiliğinden taşıma: ileti yok, torrent hedef diskte yer bekler.
        model.alert = nil
        model.records[Self.id] = record(setup, final: true)
        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: setup.target, automatic: true) == nil)
        #expect(model.alert == nil)
        let wait = try #require(model.records[Self.id]?.diskWait)
        #expect(model.records[Self.id]?.status == .waitingForDisk)
        #expect(wait.reason == .notEnoughSpace && wait.volume.uuid == "USB-UUID-A" && wait.needed == 1000 && wait.available == 100)
        #expect(wait.moveStartsAfter == false, "a move wait; the torrent was not said to be running")
        #expect(model.records[Self.id]?.moveTarget == setup.target.path)
        #expect(model.records[Self.id]?.finalDirectory == setup.target.path, "hedef kayıtta kalır")

        // Yer açılınca denetim geçer.
        setup.probe.setFree(setup.disk.path, 10_000_000_000)
        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: setup.target, automatic: true)?.resumes == false)
    }

    /// Yarıda kalmış taşımanın hedefi yeniden seçilince torrentin kendi taşınmış yarısı çakışma sayılmaz; başkasının öğesi
    /// (eski klasörde de duran ya da Transmission'ın veri bildirmediği) kendi verisi sayılmaz ve hiçbir şey taşınmaz.
    @Test func aRetryRecognisesOnlyTheTorrentsOwnMovedHalf() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        try write(600, "film/a.bin", in: setup.target)
        try write(400, "film/b.bin", in: setup.source)
        var moved = record(setup, status: .failed)
        moved.moveTarget = setup.target.path
        model.records[Self.id] = moved

        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: setup.target, automatic: false)?.resumes == true)
        #expect(model.alert == nil)

        // Uygulamanın o klasöre taşıma başlattığı kayıtlı değilse aynı adlar yalnızca addır: olağan ad denetimi çalışır.
        model.records[Self.id]?.moveTarget = nil
        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: setup.target, automatic: false)?.resumes == false)

        // Yarım taşıma başka bir klasöre sürdürülmez.
        model.records[Self.id]?.moveTarget = setup.target.path
        let elsewhere = setup.disk.appendingPathComponent("Diziler", isDirectory: true)
        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: elsewhere, automatic: false) == nil)
        #expect(model.alert?.message == setup.settings.t(.moveDataPartial, OpenSafety.visibleName(setup.target.path)))
        model.alert = nil

        // Hedefte eski klasörde de duran bir dosya: kendi verisi değil.
        try write(400, "film/b.bin", in: setup.target)
        #expect(await model.checkMoveStart(Self.id, files: Self.files, from: setup.source, to: setup.target, automatic: false) == nil)
        #expect(model.alert?.message == setup.settings.t(.moveDataPartialForeign, "film/b.bin", OpenSafety.visibleName(setup.target.path)))
        #expect(try Data(contentsOf: setup.target.appendingPathComponent("film/b.bin")).count == 400, "öğeye dokunulmadı")
        #expect(model.records[Self.id]?.moveTarget == setup.target.path)
    }

    /// Hata veren taşımadan sonra kayıt doğruyu söyler: hedefte veri varsa `moveTarget` (ve `finalDirectory`) kalır; yer
    /// bittiyse torrent hedef diskte, eski klasörde kalan veri kadar yer bekler; hiçbir şey taşınmadıysa kayıt temizlenir.
    @Test func aFailedMoveLeavesTheRecordTellingWhereTheDataMayBe() async throws {
        let setup = try makeModel(free: 5_000)
        defer { setup.cleanUp() }
        let model = setup.model
        try write(600, "film/a.bin", in: setup.target)
        try write(400, "film/b.bin", in: setup.source)
        var moving = record(setup, final: true)
        moving.moveTarget = setup.target.path
        model.records[Self.id] = moving
        let sent = (files: Self.files, from: setup.source)

        let noSpace = RPCError.engine("Couldn't move '\(setup.source.path)/film/b.bin' to '\(setup.target.path)/film/b.bin': No space left on device (28)")
        #expect(await model.moveFailed(Self.id, sent: sent, to: setup.target, error: noSpace) == .partial)
        #expect(model.records[Self.id]?.moveTarget == setup.target.path && model.records[Self.id]?.finalDirectory == setup.target.path)
        let wait = try #require(model.records[Self.id]?.diskWait)
        #expect(wait.reason == .notEnoughSpace && wait.volume.uuid == "USB-UUID-A", "bekleme hedefin diskinde")
        #expect(wait.needed == 400 && wait.available == 5_000 && wait.freeAtFailure == 5_000)
        // Bekleyen taşıma baştan başka klasöre indirilmez.
        var shown = moving.transfer
        shown.status = .waitingForDisk
        #expect(!model.canDownloadElsewhere(shown))

        // Yerle ilgisi olmayan hata, hedefte veri var: bekleme yok, kayıt hedefi tutar.
        model.records[Self.id] = moving
        #expect(await model.moveFailed(Self.id, sent: sent, to: setup.target, error: RPCError.engine("Permission denied (13)")) == .partial)
        #expect(model.records[Self.id]?.diskWait == nil && model.records[Self.id]?.moveTarget == setup.target.path)

        // Hiçbir şey taşınmadı: kayıtta taşıma kalmaz.
        try FileManager.default.removeItem(at: setup.target.appendingPathComponent("film"))
        #expect(await model.moveFailed(Self.id, sent: sent, to: setup.target, error: RPCError.engine("Permission denied (13)")) == .nothingMoved)
        #expect(model.records[Self.id]?.moveTarget == nil)

        // İstek gönderilmediyse kayıt değişmez.
        model.records[Self.id] = moving
        #expect(await model.moveFailed(Self.id, sent: nil, to: setup.target, error: RPCError.invalidResponse) == .pending)
        #expect(model.records[Self.id]?.moveTarget == setup.target.path)
    }

    /// Verisi taşınan torrentin "yer yok" hatası hedefin diskine göre yargılanır (eski klasörün diskine göre değil) ve
    /// bekleme, eski klasörde duran veri hedefe sığana kadar sürer.
    @Test func theSpaceWaitLooksAtTheDiskTheDataMovesTo() async throws {
        let setup = try makeModel(free: 5_000)
        defer { setup.cleanUp() }
        let model = setup.model
        var moving = record(setup)
        #expect(model.diskWaitForFailure(moving, problem: .noSpace, completed: 1000)?.volume.name == "Macintosh HD")
        moving.moveTarget = setup.target.path
        // Kayıtta kalmış eski hedef taşıma sürmezken hatayı değiştirmez; süren taşımada hedefin diski.
        #expect(model.diskWaitForFailure(moving, problem: .noSpace, completed: 1000)?.volume.name == "Macintosh HD")
        model.movingTransfers.insert(Self.id)
        let wait = try #require(model.diskWaitForFailure(moving, problem: .noSpace, completed: 1000))
        model.movingTransfers.remove(Self.id)
        #expect(wait.volume.uuid == "USB-UUID-A" && wait.reason == .notEnoughSpace)

        // Bekleme: gereken alan beklemede kayıtlıdır (tam torrentin "kalan indirmesi" 0'dır ve hemen sürdürürdü).
        moving.status = .waitingForDisk
        var moveWait = DiskWait(reason: .notEnoughSpace, volume: wait.volume, needed: 400_000_000, available: 5_000, since: model.clock())
        moveWait.moveStartsAfter = false
        moving.diskWait = moveWait
        #expect(model.diskWaitForFailure(moving, problem: .noSpace, completed: 1000)?.volume.uuid == "USB-UUID-A", "taşımanın beklemesi")
        model.records[Self.id] = moving
        setup.probe.setFree(setup.disk.path, 300_000_000)
        model.refreshDiskMounts()
        await model.checkDisks(live: [:])
        #expect(model.records[Self.id]?.status == .waitingForDisk)
        #expect(model.records[Self.id]?.diskWait?.needed == 400_000_000 && model.records[Self.id]?.diskWait?.available == 300_000_000)
        #expect(model.movingTransfers.isEmpty)
    }

    /// Hedef klasörün diski ilk görüldüğünde kayda yazılır; bitince orada aynı adla başka bir disk takılıysa taşınmaz ve bir
    /// kez söylenir; seçilen disk başka bir bağlama noktasındaysa oradaki klasöre taşınır.
    @Test func finishedDataIsNotMovedToAnotherDiskWithTheSameName() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        model.records[Self.id] = record(setup, final: true)
        let done = Transfer(id: Self.id, name: "film", status: .seeding, totalBytes: 1000, completedBytes: 1000,
                            directory: setup.source)

        model.rememberFinalVolume(Self.id)
        #expect(model.records[Self.id]?.finalVolume == DiskVolume(mountPath: setup.disk.path, name: "USB Fake", uuid: "USB-UUID-A"))
        #expect(model.finalFolderOnItsDisk(Self.id, setup.target)?.path == setup.target.path)

        // Aynı yolda başka bir disk.
        setup.probe.attach(setup.disk.path, name: "USB Fake", uuid: "USB-UUID-B")
        model.refreshDiskMounts()
        model.moveFinishedFromIncompleteFolder(live: [Self.id: done])
        #expect(model.movingTransfers.isEmpty, "taşıma başlamadı")
        #expect(model.alert?.message == setup.settings.t(.moveDataOtherDisk, "film", OpenSafety.visibleName(setup.target.path)))
        #expect(model.records[Self.id]?.finalDirectory == setup.target.path && model.records[Self.id]?.finalVolume?.uuid == "USB-UUID-A")
        model.alert = nil
        model.moveFinishedFromIncompleteFolder(live: [Self.id: done])
        #expect(model.alert == nil, "bir kez söylenir")

        // Seçilen disk "USB 1" olarak takılı: oradaki klasör.
        let again = setup.disk.deletingLastPathComponent().appendingPathComponent("USB 1", isDirectory: true)
        setup.probe.attach(again.path, name: "USB Fake", uuid: "USB-UUID-A")
        model.refreshDiskMounts()
        #expect(model.finalFolderOnItsDisk(Self.id, setup.target)?.path == again.appendingPathComponent("Filmler").path)
        #expect(model.records[Self.id]?.finalDirectory == again.appendingPathComponent("Filmler").path)
    }

    /// Transmission uygulamanın başlattığı taşımayı beklemenin dışında bitirdi (motorun klasörü kayıttaki hedef): kayıt hedefe
    /// alınır, taşımanın beklemesi biter. Süren taşımada ve motorun başka bir klasöründe (madde 520) kayıt değişmez.
    @Test func aMoveTheEngineFinishedOutsideTheWaitIsAdopted() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var moved = record(setup, status: .waitingForDisk, final: true)
        moved.moveTarget = setup.target.path
        func live(_ folder: URL, status: TransferStatus = .paused) -> [TransferID: Transfer] {
            [Self.id: Transfer(id: Self.id, name: "film", status: status, totalBytes: 1000, completedBytes: 1000, directory: folder)]
        }

        // Taşıma sürüyor: kaydı taşımanın kendi yolu günceller.
        model.records[Self.id] = moved
        model.movingTransfers.insert(Self.id)
        model.merge(live: live(setup.target), liveEngines: [.transmission])
        model.movingTransfers.remove(Self.id)
        #expect(model.records[Self.id]?.directory == setup.source.path && model.records[Self.id]?.moveTarget == setup.target.path)

        // Motorun bildirdiği başka bir klasör kayda yazılmaz.
        model.records[Self.id] = moved
        model.merge(live: live(setup.disk.appendingPathComponent("Diziler", isDirectory: true)), liveEngines: [.transmission])
        #expect(model.records[Self.id]?.directory == setup.source.path && model.records[Self.id]?.moveTarget == setup.target.path)

        // Duraklatılmış torrentin taşıma beklemesi: kayıt hedefte, bekleme biter, torrent başlatılmaz.
        var wait = DiskWait(reason: .notEnoughSpace, volume: DiskVolume(mountPath: setup.disk.path, name: "USB Fake", uuid: "USB-UUID-A"),
                            needed: 400, available: 100, since: model.clock())
        wait.moveStartsAfter = false
        moved.diskWait = wait
        model.records[Self.id] = moved
        model.merge(live: live(setup.target), liveEngines: [.transmission])
        let adopted = try #require(model.records[Self.id])
        #expect(adopted.directory == setup.target.path)
        #expect(adopted.moveTarget == nil && adopted.finalDirectory == nil)
        #expect(adopted.diskWait == nil && adopted.status == .paused)

        // Çalışan torrentin beklemesi: torrent başlatılır.
        wait.moveStartsAfter = true
        moved.diskWait = wait
        model.records[Self.id] = moved
        model.merge(live: live(setup.target), liveEngines: [.transmission])
        #expect(model.records[Self.id]?.diskWait == nil && model.records[Self.id]?.status == .queued)
    }

    /// Taşıma beklemesi bitince torrent yalnızca taşımadan önce çalışıyorduysa başlatılır; duraklatılmış torrent duraklatılmış
    /// kalır. Taşımanın işareti kayıtla saklanır; eski kayıtta yoktur.
    @Test func aMoveWaitStartsOnlyATorrentThatWasRunning() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var wait = DiskWait(reason: .notEnoughSpace, volume: DiskVolume(mountPath: setup.disk.path, name: "USB Fake", uuid: "USB-UUID-A"),
                            needed: 400, available: 100, since: model.clock())
        wait.moveStartsAfter = false
        var waiting = record(setup, status: .waitingForDisk)
        waiting.moveTarget = setup.target.path
        waiting.diskWait = wait
        model.records[Self.id] = waiting
        await model.finishMoveWait(Self.id)
        #expect(model.records[Self.id]?.diskWait == nil && model.records[Self.id]?.status == .paused)

        wait.moveStartsAfter = true
        waiting.diskWait = wait
        model.records[Self.id] = waiting
        await model.finishMoveWait(Self.id)
        #expect(model.records[Self.id]?.diskWait == nil && model.records[Self.id]?.status == .queued)

        let saved = try JSONDecoder().decode(DiskWait.self, from: JSONEncoder().encode(wait))
        #expect(saved.moveStartsAfter == true)
        wait.moveStartsAfter = nil
        let legacy = try JSONDecoder().decode(DiskWait.self, from: JSONEncoder().encode(wait))
        #expect(legacy.moveStartsAfter == nil)
    }

    /// Yarıda kalmış taşımadan sonra torrent eski klasöründe sürdürüldü (`moveTarget` kayıtta kaldı): sonraki, taşımayla
    /// ilgisi olmayan bekleme olağan yoldan biter ve Başka Klasöre İndir sunulur; taşıma yeniden denenmez.
    @Test func aStaleMoveTargetDoesNotTurnAnotherWaitIntoAMove() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let startup = try #require(model.diskWaitForFailure(record(setup), problem: .noSpace, completed: 1000)?.volume)
        #expect(startup.name == "Macintosh HD")
        var waiting = record(setup, status: .waitingForDisk)
        waiting.moveTarget = setup.target.path
        waiting.diskWait = DiskWait(reason: .notEnoughSpace, volume: startup, needed: 400, available: 0, since: model.clock())
        model.records[Self.id] = waiting
        #expect(!model.isInMove(waiting))
        var shown = waiting.transfer
        shown.status = .waitingForDisk
        #expect(model.canDownloadElsewhere(shown))

        await model.checkDisks(live: [:])
        #expect(model.records[Self.id]?.diskWait == nil, "the wait ends the ordinary way")
        #expect(model.movingTransfers.isEmpty)
    }

    /// Çıkış, süren taşımaları yüklemelerin penceresinden sonra ve arayüz gizlenmeden önce bekler; pencerede vazgeçilirse
    /// hiçbir şey gizlenmez ve motorlar durdurulmaz.
    @Test func quittingWaitsForMovesInFlight() async {
        final class Recorder { var steps: [String] = [] }
        func steps(_ recorder: Recorder, moving: Bool, quits: Bool) -> QuitSteps {
            QuitSteps(
                hasPendingUploads: { recorder.steps.append("pending"); return false },
                runUploadsPanel: { recorder.steps.append("panel"); return true },
                hasMovesInFlight: { recorder.steps.append("moving"); return moving },
                runMovesPanel: { recorder.steps.append("moves panel"); return quits },
                hideInterface: { recorder.steps.append("hide") },
                prepare: { recorder.steps.append("prepare") },
                reply: { recorder.steps.append("reply \($0)") })
        }
        let idle = Recorder()
        #expect(await QuitFlow.finish(steps(idle, moving: false, quits: true)))
        #expect(idle.steps == ["pending", "moving", "hide", "prepare", "reply true"])

        let waited = Recorder()
        #expect(await QuitFlow.finish(steps(waited, moving: true, quits: true)))
        #expect(waited.steps == ["pending", "moving", "moves panel", "hide", "prepare", "reply true"])

        let cancelled = Recorder()
        #expect(await QuitFlow.finish(steps(cancelled, moving: true, quits: false)) == false)
        #expect(cancelled.steps == ["pending", "moving", "moves panel", "reply false"])
    }
}

/// Madde 523, gerçek Transmission ile (kısa): sahte diskteki hedefe sığmayan taşıma reddedilir ve hiçbir şey taşınmaz; yarıda
/// kalmış bir taşımanın hedefi yeniden seçilince torrentin oradaki kendi verisi çakışma sayılmaz, torrent aynı adla oraya alınır.
extension TorrentQueueAppTests {
    @Test func moveDataChecksSpaceAndFinishesAMoveThatStoppedMidway() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let probe = FakeDiskProbe()
        let disk = fixture.root.appendingPathComponent("USB", isDirectory: true)
        let target = disk.appendingPathComponent("Filmler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "USB", uuid: "DESC523-UUID", free: 100_000, total: 16_000_000_000)
        model.diskProbe = probe
        await model.launch()
        try Self.payload.write(to: fixture.downloads.appendingPathComponent("film.bin"))
        guard case .added(let id, .placed) = try await model.addTorrentChecked(.metainfo(makeTorrent(name: "film.bin", data: Self.payload)),
                                                                                 to: fixture.downloads, starts: true, choice: .useExisting)
        else { Issue.record("eklenemedi"); return }
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })

        // Hedefte 100 KB boş: 288 KB'lık veri sığmaz. Hiçbir şey taşınmaz.
        #expect(await !model.prepareMoveData(id, to: target))
        #expect(model.alert?.title == fixture.settings.t(.moveDataTitle))
        #expect(model.alert?.message.contains(fixture.settings.bytes(100_000)) == true, "\(model.alert?.message ?? "")")
        #expect(Self.names(target).isEmpty && Self.names(fixture.downloads) == ["film.bin"])
        #expect(model.records[id]?.moveTarget == nil && model.records[id]?.directory == fixture.downloads.path)
        model.alert = nil
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.status == .seeding })

        // Yarıda kalmış taşıma: veri hedefte, Transmission eski klasörü gösteriyor, kayıt hedefi tutuyor.
        probe.setFree(disk.path, 50_000_000_000)
        try FileManager.default.moveItem(at: fixture.downloads.appendingPathComponent("film.bin"), to: target.appendingPathComponent("film.bin"))
        model.records[id]?.moveTarget = target.path
        #expect(await model.prepareMoveData(id, to: target))
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(Self.names(target) == ["film.bin"], "kendi verisi çakışma sayılmadı: yeniden adlandırılmadı")
        #expect(try Data(contentsOf: target.appendingPathComponent("film.bin")) == Self.payload)
        #expect(model.records[id]?.directory == target.path && model.records[id]?.moveTarget == nil)
        #expect(await waitUntil(model, timeout: 30) { model.transfer(id)?.directory?.path == target.path && model.transfer(id)?.name == "film.bin" })
    }
}
