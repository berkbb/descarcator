// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 522 modelde, motor olmadan: hangi aktarımın hedefi ilk başlatmada yeniden denetlenir ve o arada alınmış yerel
/// hedefin boş bir adla kaydedilmesi (var olan öğeye dokunulmaz). Dosyalar geçici klasördedir.
@Suite @MainActor struct TargetRecheckModelTests {
    private static func record(_ spec: RcloneSpec, completed: Int64 = 0, timeline: [TransferEvent.Kind] = []) -> TransferRecord {
        var record = TransferRecord(id: TransferID(engine: .rclone, native: UUID().uuidString), name: "rapor.txt", status: .queued,
                                    completedBytes: completed, rclone: spec)
        record.timeline = timeline.isEmpty ? nil : timeline.map { TransferEvent($0) }
        return record
    }

    @Test func onlyFirstStartsThatExpectNoOverwriteAreRechecked() {
        let base = RcloneSpec(srcFs: "srv:docs", srcRemote: "rapor.txt", dstFs: "/tmp/indirilenler", dstRemote: "rapor.txt", isDirectory: false)
        #expect(AppModel.rechecksTarget(Self.record(base)), "never started")
        #expect(AppModel.rechecksTarget(Self.record(base, timeline: [.started, .failed])), "the last try failed without data")
        #expect(!AppModel.rechecksTarget(Self.record(base, timeline: [.started])))
        #expect(!AppModel.rechecksTarget(Self.record(base, timeline: [.started, .paused])), "a resume is not rechecked")
        #expect(!AppModel.rechecksTarget(Self.record(base, completed: 10)), "owns a partial file")
        // Klasör: ilk deneme hedef klasörü veri gelmeden oluşturmuş olabilir; Yeniden Dene kendi klasörünü "ad 2" yapmaz.
        let folder = RcloneSpec(srcFs: "srv:docs", srcRemote: "proje", dstFs: "/tmp/indirilenler", dstRemote: "proje", isDirectory: true)
        #expect(AppModel.rechecksTarget(Self.record(folder)), "a folder that never started")
        #expect(!AppModel.rechecksTarget(Self.record(folder, timeline: [.started, .failed])), "a folder retried after a failure")
        var replace = base
        replace.replaces = true
        #expect(!AppModel.rechecksTarget(Self.record(replace)), "an explicit replace")
        var missing = base
        missing.onlyMissing = true
        #expect(!AppModel.rechecksTarget(Self.record(missing)))
        let pair = SyncPair(localPath: "/tmp/site", remote: "srv", remotePath: "site", mode: .download)
        let root = URL(fileURLWithPath: "/tmp/descarcator-unused", isDirectory: true)
        var sync = base
        sync.sync = SyncRun.make(pair, backups: root, links: root, workdir: root)
        #expect(!AppModel.rechecksTarget(Self.record(sync)), "a sync run")
    }

    @Test func aDownloadWhoseTargetWasTakenIsSavedUnderAFreeName() throws {
        let store = try TestDefaults("DescarcatorTargetRecheck")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let folder = support.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Proje", isDirectory: true), withIntermediateDirectories: true)
        let mine = folder.appendingPathComponent("rapor.txt")
        try Data("user".utf8).write(to: mine)

        // Dosya: hedef alınmış, "rapor 2.txt" olur; kullanıcının dosyası olduğu gibi kalır.
        let file = Self.record(RcloneSpec(srcFs: "srv:docs", srcRemote: "rapor.txt", dstFs: folder.path, dstRemote: "rapor.txt", isDirectory: false))
        model.insertRecord(file)
        var spec = try #require(file.rclone)
        model.recheckDownloadTarget(file.id, spec: &spec)
        #expect(spec.dstRemote == "rapor 2.txt" && spec.dstFs == folder.path)
        #expect(model.records[file.id]?.rclone?.dstRemote == "rapor 2.txt")
        #expect(model.records[file.id]?.name == "rapor 2.txt")
        #expect(model.records[file.id]?.localPath == folder.appendingPathComponent("rapor 2.txt").path)
        #expect(model.shownToasts.last == settings.t(.toastTargetTakenRenamed, OpenSafety.visibleName("rapor.txt"), OpenSafety.visibleName("rapor 2.txt")))
        #expect(try String(contentsOf: mine, encoding: .utf8) == "user")

        // Klasör: hedef yolun kendisi değişir.
        var proje = Self.record(RcloneSpec(srcFs: "srv:docs/Proje", srcRemote: nil, dstFs: folder.appendingPathComponent("Proje").path,
                                           dstRemote: nil, isDirectory: true))
        proje.name = "Proje"
        model.insertRecord(proje)
        var folderSpec = try #require(proje.rclone)
        model.recheckDownloadTarget(proje.id, spec: &folderSpec)
        #expect(folderSpec.dstFs == folder.appendingPathComponent("Proje 2").path)
        #expect(model.records[proje.id]?.name == "Proje 2" && model.records[proje.id]?.rclone?.dstFs == folderSpec.dstFs)

        // Boş hedef: hiçbir şey değişmez.
        let free = Self.record(RcloneSpec(srcFs: "srv:docs", srcRemote: "yeni.txt", dstFs: folder.path, dstRemote: "yeni.txt", isDirectory: false))
        model.insertRecord(free)
        var freeSpec = try #require(free.rclone)
        let toasts = model.shownToasts.count
        model.recheckDownloadTarget(free.id, spec: &freeSpec)
        #expect(freeSpec == free.rclone && model.records[free.id]?.rclone == free.rclone && model.shownToasts.count == toasts)
    }
}
