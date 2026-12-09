// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 80 ve 101: "bitince diski çıkar" ve "bitince Mac'i uyut". Diskler `FakeDiskProbe`'un yollarıdır, çıkarma ve
/// uyutma sahte işlevlerdir: gerçek bir disk hiç çıkarılmaz, bu Mac hiç uyutulmaz.
@Suite @MainActor struct WhenDoneModelTests {
    static let disk = "/Volumes/DescFakeEject-\(UUID().uuidString.prefix(6))"
    static let sibling = disk + "-2"

    /// Çıkarılan birimler ve uyutma sayısı (seam'ler ana aktörün dışında çağrılabilir).
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var ejectedPaths: [String] = []
        private var sleepCount = 0
        private var shutDownCount = 0
        private var quitCount = 0
        var ejected: [String] { lock.withLock { ejectedPaths } }
        var slept: Int { lock.withLock { sleepCount } }
        var shutDowns: Int { lock.withLock { shutDownCount } }
        var quits: Int { lock.withLock { quitCount } }
        func eject(_ url: URL) { lock.withLock { ejectedPaths.append(url.path) } }
        func sleep() { lock.withLock { sleepCount += 1 } }
        func shutDown() { lock.withLock { shutDownCount += 1 } }
        func quit() { lock.withLock { quitCount += 1 } }
    }

    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let probe: FakeDiskProbe
        let calls: Calls
        let notifications: NotificationBox
        let cleanUp: () -> Void
    }

    private func makeModel(ejectError: String? = nil, shutDownSucceeds: Bool = true) throws -> Setup {
        let store = try TestDefaults("DescarcatorWhenDone")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.notifyOnFinish = true
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let probe = FakeDiskProbe()
        probe.attach(Self.disk, name: "USB Fake", uuid: "EJECT-UUID-1", wholeDisk: "disk8")
        // Aynı diskin ikinci birimi (bölüm ya da APFS kabındaki birim).
        probe.attach(Self.sibling, name: "USB Fake 2", uuid: "EJECT-UUID-2", wholeDisk: "disk8")
        model.diskProbe = probe
        let calls = Calls()
        model.diskEjector = { url in
            calls.eject(url)
            return ejectError
        }
        model.macSleeper = {
            calls.sleep()
            return true
        }
        // Madde 516: bu Mac hiçbir testte kapatılmaz ve test süreci sonlandırılmaz.
        model.macShutDown = {
            calls.shutDown()
            return shutDownSucceeds
        }
        model.appQuitter = { calls.quit() }
        model.isAppActive = { false }
        let box = NotificationBox()
        model.notificationSink = { box.items.append($0) }
        model.refreshDiskMounts()
        return Setup(model: model, settings: settings, probe: probe, calls: calls, notifications: box, cleanUp: {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    private func transfer(_ native: String, _ status: TransferStatus, folder: String = disk + "/Downloads",
                          engine: EngineKind = .aria2, wait: DiskWait? = nil) -> Transfer {
        Transfer(id: TransferID(engine: engine, native: native), name: "\(native).bin", status: status, totalBytes: 1000,
                 completedBytes: status.isDone ? 1000 : 400, directory: URL(fileURLWithPath: folder, isDirectory: true), diskWait: wait)
    }

    @Test func theEvaluatorScopesWorkToEveryVolumeOfTheDiskAndTheTriggerFiresOnceAfterWork() {
        let mounts = [MountEntry(path: "/", source: "/dev/disk3s1s1", type: "apfs", owner: 0),
                      MountEntry(path: "/Volumes/A", source: "/dev/disk8s1", type: "apfs", owner: 501),
                      MountEntry(path: "/Volumes/A-2", source: "/dev/disk8s2", type: "apfs", owner: 501),
                      MountEntry(path: "/Volumes/B", source: "/dev/disk9s1", type: "apfs", owner: 501)]
        let disk = WhenDone.Scope.disk(mountPaths: ["/Volumes/A", "/Volumes/A-2"], uuids: ["UUID-A"], mounts: mounts)
        let elsewhere = [WhenDone.Activity(.transfer, paths: ["/Volumes/B/x"]), WhenDone.Activity(.transfer, paths: ["/Users/u/Downloads"])]
        #expect(WhenDone.verdict(elsewhere, scope: disk) == .finished)
        #expect(WhenDone.verdict(elsewhere, scope: .everything) == .busy(.transfer))
        // Diskin ikinci biriminde gönderen torrent ve UUID'siyle diski bekleyen aktarım diski tutar ("A-20" A-2 değildir).
        #expect(WhenDone.verdict([WhenDone.Activity(.seeding, paths: ["/Volumes/A-2/t"])], scope: disk) == .busy(.seeding))
        #expect(WhenDone.verdict([WhenDone.Activity(.diskWait, paths: [], volumeUUID: "uuid-a")], scope: disk) == .busy(.diskWait))
        #expect(WhenDone.verdict([WhenDone.Activity(.sync, paths: ["/Volumes/A-20/s"])], scope: disk) == .finished)
        // Uyutma duraklatılanları ve boştaki birimleri yok sayar; gönderimi yalnızca seçilince.
        let idle = [WhenDone.Activity(.paused, paths: ["/x"]), WhenDone.Activity(.volume, paths: ["/y"])]
        #expect(WhenDone.verdict(idle, scope: .everything, ignoring: WhenDone.sleepIgnored(allowSeeding: false)) == .finished)
        let seeding = idle + [WhenDone.Activity(.seeding, paths: ["/z"])]
        #expect(WhenDone.verdict(seeding, scope: .everything, ignoring: WhenDone.sleepIgnored(allowSeeding: false)) == .busy(.seeding))
        #expect(WhenDone.verdict(seeding, scope: .everything, ignoring: WhenDone.sleepIgnored(allowSeeding: true)) == .finished)
        #expect(WhenDone.verdict(seeding + [WhenDone.Activity(.sync, paths: [])], scope: .everything,
                                 ignoring: WhenDone.sleepIgnored(allowSeeding: true)) == .busy(.sync))
        // `#expect` cannot call a mutating member: the results are collected first.
        var trigger = WhenDoneTrigger()
        let fired = [true, false, true, true].map { trigger.update(finished: $0) }
        #expect(fired == [false, false, true, false], "fires once, and only after work was seen")
    }

    @Test func aChosenDiskIsEjectedOnceWhenEveryVolumeIsDoneAndNeverWhileAnythingUsesIt() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        // Seçilmemiş disk hiç çıkarılmaz.
        model.injectForPreview([transfer("a", .downloading)])
        model.evaluateWhenDone()
        model.injectForPreview([transfer("a", .completed)])
        model.evaluateWhenDone()
        #expect(setup.calls.ejected.isEmpty)

        guard let choice = model.ejectChoices().first(where: { $0.uuid == "EJECT-UUID-1" }) else {
            Issue.record("the fake disk is not offered: \(model.ejectChoices())")
            return
        }
        #expect(!model.ejectChoices().contains { $0.uuid == "STARTUP-UUID" }, "the startup disk is never offered")
        model.setEjectWhenDone(choice, true)
        #expect(setup.settings.ejectWhenDoneDisks == ["EJECT-UUID-1": "USB Fake"])
        // Boştaki disk seçilince çıkarılmaz (iş görülmedi).
        model.evaluateWhenDone()
        #expect(setup.calls.ejected.isEmpty)

        let id = TransferID(engine: .transmission, native: "c")
        let blockers: [(String, () -> Void)] = [
            ("download", { model.injectForPreview([self.transfer("a", .downloading)]) }),
            ("paused", { model.injectForPreview([self.transfer("a", .paused)]) }),
            ("seeding on the second volume", { model.injectForPreview([self.transfer("b", .seeding, folder: Self.sibling + "/T", engine: .transmission)]) }),
            ("waiting for the disk", {
                model.injectForPreview([self.transfer("w", .waitingForDisk, folder: "/Users/x/Elsewhere",
                                                      wait: DiskWait(reason: .notEnoughSpace, volume: DiskVolume(mountPath: Self.disk, name: "USB Fake", uuid: "EJECT-UUID-1")))])
            }),
            ("checksum", {
                model.injectForPreview([self.transfer("c", .completed, engine: .transmission)])
                model.verificationTasks[id] = Task {}
            }),
            ("Finder volume", {
                model.verificationTasks = [:]
                model.injectForPreview([])
                model.volumes = [FinderVolume(name: "srv", mountPoint: URL(fileURLWithPath: Self.disk + "/srv", isDirectory: true), state: .mounted)]
            }),
        ]
        for (name, block) in blockers {
            block()
            model.evaluateWhenDone()
            #expect(setup.calls.ejected.isEmpty, "ejected while \(name)")
        }
        model.volumes = []
        model.injectForPreview([transfer("a", .completed), transfer("b", .completed, folder: Self.sibling + "/T", engine: .transmission)])
        model.evaluateWhenDone()
        await model.ejectTask?.value
        #expect(setup.calls.ejected == [Self.disk])
        model.evaluateWhenDone()
        await model.ejectTask?.value
        #expect(setup.calls.ejected == [Self.disk], "ejected once")
    }

    /// Madde 493: aynı fiziksel diskin başka bölümü (başka bir APFS kabı ya da bölüm) diski tutar; "önce göndermeyi durdur"
    /// gönderen torrenti durdurup çıkarır; Arhivar'ın süren çıkarması diski tutar; bağlama tablosu değişince Ayarlar'daki
    /// liste yenilenir.
    @Test func otherPartitionsSeedingArhivarAndTheSettingsListAreHandled() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var now = Date(timeIntervalSince1970: 1_900_000_000)
        model.clock = { now }
        let revision = model.diskListRevision
        // Aynı fiziksel diskin (disk7) iki bölümü: APFS kabının birimi (disk8) ve ayrı bir bölüm (disk7s3).
        let partition = Self.disk + "-HFS"
        setup.probe.attach(Self.disk, name: "USB Fake", uuid: "EJECT-UUID-1", wholeDisk: "disk8", physicalDisk: "disk7")
        setup.probe.attach(Self.sibling, name: "USB Fake 2", uuid: "EJECT-UUID-2", wholeDisk: "disk8", physicalDisk: "disk7")
        setup.probe.attach(partition, name: "USB HFS", uuid: "EJECT-UUID-3", wholeDisk: "disk7", physicalDisk: "disk7")
        model.refreshDiskMounts()
        #expect(model.diskListRevision != revision, "a changed mount table refreshes the Settings list")
        let unchanged = model.diskListRevision
        model.refreshDiskMounts()
        #expect(model.diskListRevision == unchanged)

        setup.settings.ejectWhenDoneDisks = ["EJECT-UUID-1": "USB Fake"]
        model.injectForPreview([transfer("a", .downloading), transfer("p", .downloading, folder: partition + "/D")])
        model.evaluateWhenDone()
        model.injectForPreview([transfer("a", .completed), transfer("p", .downloading, folder: partition + "/D")])
        model.evaluateWhenDone()
        #expect(setup.calls.ejected.isEmpty, "a download on another partition of the same physical disk keeps it")

        // Arhivar'ın çıkarması: verildikten sonraki kısa süre ve Arhivar'ın diskte açık dosyası olduğu sürece.
        let openFiles = Calls()
        model.arhivarOpenFiles = { openFiles.ejected }
        model.noteArhivarExtraction([URL(fileURLWithPath: partition + "/D/a.zip")])
        model.injectForPreview([transfer("a", .completed), transfer("p", .completed, folder: partition + "/D")])
        model.evaluateWhenDone()
        now += AppModel.extractionGrace + 1
        openFiles.eject(URL(fileURLWithPath: partition + "/D/a/inside.txt"))
        model.evaluateWhenDone()
        #expect(setup.calls.ejected.isEmpty, "Arhivar extracting on the disk keeps it")
        #expect(model.arhivarExtractions.count == 1)

        // "Önce göndermeyi durdur": gönderen torrent diski tutmaz; çıkarmadan önce durdurulur.
        setup.settings.ejectStopsSeeding = true
        model.arhivarOpenFiles = { [] }
        model.injectForPreview([transfer("s", .downloading, engine: .transmission)])
        model.evaluateWhenDone()
        #expect(model.arhivarExtractions.isEmpty, "a finished extraction is dropped")
        model.injectForPreview([transfer("s", .seeding, engine: .transmission)])
        model.evaluateWhenDone()
        await model.ejectTask?.value
        #expect(setup.calls.ejected == [Self.disk])
        setup.settings.ejectStopsSeeding = false
    }

    /// Madde 73: ayırma onayı izlenmeyen bir bağlama noktasında karar verene sormadan onaylar; izlenen noktada karar
    /// olumsuzsa gerekçeyle itiraz eder. Model, dosya açık tutan aktarımın diskini izler.
    @Test func theUnmountApprovalAsksOnlyForDisksWhoseTransfersHoldFilesOpen() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let asked = Calls()
        let approval = try #require(UnmountApproval { path in
            asked.eject(URL(fileURLWithPath: path))
            return false
        })
        approval.watch([Self.disk + "/."], reason: "busy")
        #expect(approval.decide(mountPath: "/Volumes/Other") == nil)
        #expect(asked.ejected.isEmpty)
        #expect(approval.decide(mountPath: Self.disk) == "busy")
        #expect(asked.ejected == [Self.disk])
        model.injectForPreview([transfer("a", .downloading), transfer("q", .paused, folder: Self.sibling + "/D")])
        #expect(model.holdsFilesOpen(onMountPath: Self.disk))
        #expect(!model.holdsFilesOpen(onMountPath: Self.sibling), "a paused transfer holds no file open")
        model.unmountApproval = approval
        model.updateUnmountWatch()
        #expect(approval.isWatched(Self.disk) && !approval.isWatched(Self.sibling))
        model.unmountApproval = nil
        #expect(AppModel.waitForUnmountDecision(Self.disk, model: nil), "no model: approved")
    }

    /// Madde 211: açılışta, disk çiftin gördüğü son takılmadan ve son çalışmadan sonra takıldıysa bir kez çalışılır.
    @Test func aPairRunsAtLaunchOnlyWhenItsDiskWasMountedWhileClosed() throws {
        let lastRun = Date(timeIntervalSince1970: 1_900_000_000)
        var pair = SyncPair(localPath: "/Volumes/X/S", remote: "r", remotePath: "p", mode: .download, lastRun: lastRun)
        #expect(!AppModel.mountedWhileClosed(appeared: lastRun + 600, pair: pair), "a mount never seen before is only recorded")
        pair.diskMountedAt = lastRun - 600
        #expect(AppModel.mountedWhileClosed(appeared: lastRun + 600, pair: pair))
        #expect(!AppModel.mountedWhileClosed(appeared: lastRun - 600, pair: pair), "the same mount")
        #expect(!AppModel.mountedWhileClosed(appeared: lastRun - 300, pair: pair), "mounted before the last run")
        #expect(!AppModel.mountedWhileClosed(appeared: nil, pair: pair), "unknown mount time")
        let old = Data(#"{"id":"\#(UUID().uuidString)","localPath":"/a","remote":"r","mode":"download"}"#.utf8)
        #expect(try JSONDecoder().decode(SyncPair.self, from: old).diskMountedAt == nil)
    }

    @Test func startupInternalAndFailedEjectsAreRefusedOrReportedOnce() async throws {
        let setup = try makeModel(ejectError: "The disk is in use")
        defer { setup.cleanUp() }
        let model = setup.model
        let internalDisk = Self.disk + "-internal"
        setup.probe.attach(internalDisk, name: "Data", uuid: "INTERNAL-UUID", wholeDisk: "disk5", ejectable: false)
        model.refreshDiskMounts()
        setup.settings.ejectWhenDoneDisks = ["STARTUP-UUID": "Macintosh HD", "INTERNAL-UUID": "Data"]
        for status in [TransferStatus.downloading, .completed] {
            model.injectForPreview([transfer("s", status, folder: "/Users/x/Downloads"), transfer("i", status, folder: internalDisk + "/D")])
            model.evaluateWhenDone()
        }
        #expect(setup.calls.ejected.isEmpty, "the startup disk and an internal disk are never ejected")
        #expect(!model.ejectChoices().contains { $0.uuid == "INTERNAL-UUID" && $0.isAttached })

        setup.settings.ejectWhenDoneDisks = ["EJECT-UUID-1": "USB Fake"]
        model.injectForPreview([transfer("a", .downloading)])
        model.evaluateWhenDone()
        model.injectForPreview([transfer("a", .completed)])
        for _ in 0..<3 {
            model.evaluateWhenDone()
            await model.ejectTask?.value
        }
        #expect(setup.calls.ejected == [Self.disk], "a failed eject is not retried silently")
        let failures = setup.notifications.items.filter { $0.title == setup.settings.t(.notifyEjectFailedTitle) }
        #expect(failures.count == 1)
        #expect(failures.first?.body.contains("USB Fake") == true)
    }

    /// Madde 516: kapatma ve çıkış aynı geri sayımı kullanır; seçim işlemden sonra kapanır, bir işlem öbürünün yerine
    /// geçer, yeni iş başlarsa hiçbiri yapılmaz, reddedilen kapatma söylenir. Uyutma hiç çağrılmaz.
    @Test(arguments: [WhenDoneAction.shutDown, .quit])
    func shutDownAndQuitRunAfterTheSameCountdown(action: WhenDoneAction) async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        model.sleepTick = .milliseconds(20)
        model.sleepCountdownSeconds = 3
        model.sleepWhenDone = true
        model.whenDoneAction = action
        #expect(!model.sleepWhenDone && model.whenDoneAction == action, "bir seçim öbürünün yerine geçer")
        model.sleepWhenDone = false
        #expect(model.whenDoneAction == action, "uyutmayı kapatmak başka bir seçimi silmez")

        model.injectForPreview([transfer("a", .downloading, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil)
        #expect(await !model.sleepNow(), "iş sürerken hiçbir şey yapılmaz")
        model.injectForPreview([transfer("a", .completed, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 3)
        #expect(setup.notifications.items.contains { $0.title == setup.settings.t(action.notifyTitleKey) })
        let deadline = Date().addingTimeInterval(20)
        while setup.calls.shutDowns + setup.calls.quits == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(setup.calls.shutDowns == (action == .shutDown ? 1 : 0) && setup.calls.quits == (action == .quit ? 1 : 0))
        #expect(setup.calls.slept == 0)
        #expect(model.whenDoneAction == nil && model.sleepCountdown == nil, "seçim işlemden sonra kapanır")
        #expect(await !model.sleepNow(), "seçim yokken hiçbir şey yapılmaz")
        #expect(setup.calls.shutDowns + setup.calls.quits == 1)
    }

    /// 2026-12-09 denetimi: geri sayım sürerken başka işlem seçilince sayım yeni işlemle baştan başlar (seçim sessizce
    /// boşa düşmez); Sonra Sürdür'ün başlatacağı duraklatılmış aktarım bekleyen iştir.
    @Test func switchingTheActionRestartsTheCountdownAndAPendingResumeCountsAsWork() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        model.sleepTick = .seconds(3600)
        model.injectForPreview([transfer("a", .downloading, folder: "/Users/x/Downloads")])
        model.sleepWhenDone = true
        model.injectForPreview([transfer("a", .completed, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 60)
        model.whenDoneAction = .shutDown
        #expect(model.sleepCountdown == 60 && model.whenDoneAction == .shutDown)
        #expect(await model.sleepNow())
        #expect(setup.calls.shutDowns == 1 && setup.calls.slept == 0)

        model.injectForPreview([transfer("b", .downloading, folder: "/Users/x/Downloads"), transfer("c", .paused, folder: "/Users/x/Downloads")])
        model.whenDoneAction = .quit
        model.scheduleResume(afterMinutes: 30, targets: nil)
        model.injectForPreview([transfer("b", .completed, folder: "/Users/x/Downloads"), transfer("c", .paused, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil, "02:00'de sürecek aktarım varken çıkılmaz")
        model.cancelScheduledResume()
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 60)
        model.whenDoneAction = nil
    }

    @Test func aRefusedShutDownIsReportedAndCancelStopsTheCountdown() async throws {
        let setup = try makeModel(shutDownSucceeds: false)
        defer { setup.cleanUp() }
        let model = setup.model
        model.sleepTick = .seconds(3600)
        model.injectForPreview([transfer("a", .downloading, folder: "/Users/x/Downloads")])
        model.whenDoneAction = .shutDown
        model.injectForPreview([transfer("a", .completed, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 60)
        model.whenDoneAction = nil
        #expect(model.sleepCountdown == nil, "Vazgeç geri sayımı durdurur")
        #expect(await !model.sleepNow())
        #expect(setup.calls.shutDowns == 0)

        model.injectForPreview([transfer("b", .downloading, folder: "/Users/x/Downloads")])
        model.whenDoneAction = .shutDown
        model.injectForPreview([transfer("b", .completed, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(await !model.sleepNow(), "reddedilen kapatma false döner")
        #expect(setup.calls.shutDowns == 1 && model.whenDoneAction == nil)
        #expect(model.toast?.message == setup.settings.t(.toastShutDownFailed))
        #expect(MacShutDown.shutDownEventID == 0x7368_7574, "'shut'")
    }

    @Test func theSleepCountdownRunsAfterWorkFinishesAndTheChoiceTurnsItselfOff() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        model.sleepTick = .milliseconds(20)
        model.sleepCountdownSeconds = 3
        // Hiçbir şey sürmezken seçilen uyutma beklemez: iş başlayıp bitince uyutulur.
        model.sleepWhenDone = true
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil)
        model.injectForPreview([transfer("a", .downloading, folder: "/Users/x/Downloads")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil)
        model.injectForPreview([transfer("a", .completed, folder: "/Users/x/Downloads"), transfer("p", .paused, folder: "/Users/x/D")])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 3)
        // Pencere önde değil: bildirim gönderilir.
        #expect(setup.notifications.items.contains { $0.title == setup.settings.t(.notifySleepTitle) })
        let deadline = Date().addingTimeInterval(20)
        while setup.calls.slept == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(setup.calls.slept == 1)
        #expect(!model.sleepWhenDone, "the choice turns itself off after sleeping")
        #expect(model.sleepCountdown == nil)
    }

    @Test func cancelNewWorkSeedingAndSyncStopOrPreventTheSleep() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        // Geri sayım bu testte kendiliğinden ilerlemez.
        model.sleepTick = .seconds(3600)
        let home = "/Users/x/Downloads"
        func finishWork() {
            model.injectForPreview([transfer("a", .downloading, folder: home)])
            model.evaluateWhenDone()
            model.injectForPreview([transfer("a", .completed, folder: home)])
            model.evaluateWhenDone()
        }
        model.sleepWhenDone = true
        finishWork()
        #expect(model.sleepCountdown == 60)
        // Vazgeç: seçim kapanır, uyutulmaz.
        model.sleepWhenDone = false
        #expect(model.sleepCountdown == nil)

        // Yeni iş geri sayımı durdurur, seçim kalır; iş bitince geri sayım yeniden başlar.
        model.sleepWhenDone = true
        finishWork()
        #expect(model.sleepCountdown == 60)
        model.injectForPreview([transfer("n", .queued, folder: home)])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil)
        #expect(model.sleepWhenDone)
        #expect(await !model.sleepNow(), "Sleep Now refuses while new work runs")
        model.injectForPreview([transfer("n", .completed, folder: home)])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 60)

        // Gönderen torrent uyutmayı engeller; "torrentler gönderirken de uyut" seçilince engellemez.
        let seeding = transfer("s", .seeding, folder: home, engine: .transmission)
        model.injectForPreview([seeding])
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil)
        #expect(await !model.sleepNow())
        setup.settings.sleepWhileSeeding = true
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == 60)

        // Eşitleme çalışması engeller (gönderim seçilmiş olsa da).
        let run = SyncRun(pairID: UUID(), mode: .upload, localPath: home + "/Sync", linkPath: nil, remoteFs: "srv:", localBackup: "",
                          remoteBackup: "", workdir: "", maxDeletePercent: 50, resync: false)
        var record = TransferRecord(id: TransferID(engine: .rclone, native: UUID().uuidString), name: "Sync", status: .uploading)
        record.rclone = RcloneSpec(srcFs: home + "/Sync", srcRemote: nil, dstFs: "srv:", dstRemote: nil, isDirectory: true, sync: run)
        model.records[record.id] = record
        model.injectForPreview([seeding, Transfer(id: record.id, name: "Sync", status: .uploading, direction: .upload)])
        #expect(model.sleepVerdict() == .busy(.sync))
        model.evaluateWhenDone()
        #expect(model.sleepCountdown == nil)
        #expect(await !model.sleepNow())
        #expect(setup.calls.slept == 0)
        #expect(model.sleepWhenDone)
    }
}

/// Bant ve Ayarlar satırı: en dar içerik genişliğinde (290 nk) ve 600 nk'de, seçim ve geri sayım; Ayarlar › Genel'in
/// "Aktarımlar bitince" bölümü uzun adlı, seçili, seçilmemiş ve takılı olmayan disklerle 520 ve 600 nk'de. Her dil tek alt
/// süreçte.
@Suite struct WhenDoneLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func sleepBannerAndEjectSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runWhenDoneLayouts(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 genişliği aşıyor ya da boş; 50 bant en dar içerik genişliğine sığmıyor; 51 bandın yüksekliği
    ///   genişliğe bağlı; 52 Ayarlar'da disk satırı yok.
    static func runWhenDoneLayouts(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            model.sleepTick = .seconds(3600)
            for (action, countdown) in WhenDoneAction.allCases.flatMap({ action in [false, true].map { (action, $0) } }) {
                model.whenDoneAction = action
                model.sleepCountdown = countdown ? 60 : nil
                let banner = { SleepWhenDoneBanner(model: model, settings: settings) }
                let minimum = NSHostingController(rootView: banner()).sizeThatFits(in: CGSize(width: 1, height: 10_000))
                guard minimum.width <= MainWindowLayout.narrowestContentWidth else {
                    FileHandle.standardError.write(Data("\(language) \(action.rawValue) banner \(countdown) needs \(minimum.width)\n".utf8))
                    return 50
                }
                var heights: [CGFloat] = []
                for width in [MainWindowLayout.narrowestContentWidth, 600] {
                    heights.append(NSHostingController(rootView: banner()).sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
                    let code = fitsWidth(AnyView(banner()), width: Int(width), minimumHeight: 10,
                                         name: "\(language)-\(action.rawValue)-banner-\(countdown)-\(Int(width))")
                    if code != 0 { return code }
                }
                guard let first = heights.first, heights.allSatisfy({ abs($0 - first) < 1 }), first > 10 else {
                    FileHandle.standardError.write(Data("\(language) sleep banner heights \(heights)\n".utf8))
                    return 51
                }
            }
            model.sleepCountdown = nil
            model.sleepWhenDone = false
            let probe = FakeDiskProbe()
            probe.attach("/Volumes/DescLayoutDisk", name: "Disc extern pentru copii de rezervă și filme din octombrie 2026", uuid: "L-1")
            probe.attach("/Volumes/DescLayoutUSB", name: "USB", uuid: "L-2", wholeDisk: "disk7")
            model.diskProbe = probe
            model.refreshDiskMounts()
            for chosen in [false, true] {
                settings.ejectWhenDoneDisks = chosen ? ["L-1": "Disc extern", "GONE": "Disc lipsă cu un nume destul de lung"] : [:]
                settings.sleepWhileSeeding = chosen
                guard model.ejectChoices().count == (chosen ? 3 : 2) else {
                    FileHandle.standardError.write(Data("\(language) eject choices \(model.ejectChoices())\n".utf8))
                    return 52
                }
                for width in [520, 600] {
                    let view = AnyView(Form { WhenDoneSettingsSection(model: model, settings: settings) }.formStyle(.grouped))
                    let code = fitsWidth(view, width: width, minimumHeight: 100,
                                         name: "\(language)-settings-whenDone-\(chosen)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}
