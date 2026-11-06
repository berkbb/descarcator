// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 330, motorsuz model ve madde 67'nin sahte bağlama tablosu: "diskler" sınamanın geçici klasörleridir, gerçek bir
/// diske, Finder'a ya da `NSWorkspace.open`'a dokunulmaz (açma ve gösterme sınamanın kaydedicilerine gider). Biten indirme
/// ve geçmiş kaydı `/…/USB/…` yolunu tutar; disk aynı adlı başka bir "USB" takılıyken "USB 1" olarak bağlanınca Finder'da
/// Göster, Aç, Hızlı Bakış ve sürükleme öğeyi "USB 1"de bulur, eski yoldaki öbür diskin aynı adlı dosyasına hiç bakmaz.
@Suite @MainActor struct DiskWaitFinishedItemModelTests {
    @MainActor final class Setup {
        let model: AppModel
        let settings: AppSettings
        let probe = FakeDiskProbe()
        let store: TestDefaults
        let root: URL
        var revealed: [URL] = []
        var openedFolders: [URL] = []
        var opened: [URL] = []
        var trashed: [URL] = []

        init() throws {
            store = try TestDefaults("DescarcatorFinishedDisk")
            root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true).resolvingSymlinksInPath()
            let support = root.appendingPathComponent("support", isDirectory: true)
            settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
            settings.language = .en
            settings.notifyOnFinish = false
            settings.keepTransferHistory = true
            model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
            model.diskProbe = probe
            model.revealInFinder = { [unowned self] in revealed.append($0) }
            model.openFolder = { [unowned self] in openedFolders.append($0) }
            model.openDownloaded = { [unowned self] in opened.append($0) }
            model.moveToTrash = { [unowned self] in trashed.append($0) }
            model.markLaunchedForPreview()
        }

        func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<200 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return condition()
        }

        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }

        /// Diskteki "Descarcari" klasörüne dosya yazar.
        @discardableResult
        func write(_ name: String, on disk: URL, _ text: String) throws -> URL {
            let folder = disk.appendingPathComponent("Descarcari", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            return file
        }

        /// "USB"deki biten aria2 indirmesi (kayıt ve listedeki aktarım); `uuid` nil: diskin UUID'si kaydedilmemiş.
        func finished(_ native: String, name: String, on disk: URL, uuid: String?) -> TransferRecord {
            let folder = disk.appendingPathComponent("Descarcari", isDirectory: true)
            var record = TransferRecord(id: TransferID(engine: .aria2, native: native), name: name, status: .completed,
                                        source: "http://127.0.0.1:9/\(name)", directory: folder.path,
                                        localPath: folder.appendingPathComponent(name).path, totalBytes: 4, completedBytes: 4)
            record.volume = uuid.map { DiskVolume(mountPath: disk.path, name: "USB", uuid: $0) }
            model.records[record.id] = record
            return record
        }
    }

    /// Disk "USB 1"de, "USB"de aynı adlı (ve içinde aynı adlı dosyası olan) başka bir disk: satırın Finder'da Göster'i,
    /// bildirimin Aç ve Finder'da Göster düğmeleri, Hızlı Bakış, sürükleme ve geçmiş penceresinin Finder'da Göster'i "USB 1"deki
    /// öğeyi kullanır; kayıttaki yol değişmez. UUID'siz kayıt eskisi gibi kaydedilen yolu kullanır. Disk hiç takılı değilken
    /// eski yoldaki öbür diskin dosyası açılmaz, gösterilmez, önizlenmez, sürüklenmez; kısa bildirim söyler. Disk kendi yerine
    /// dönünce eski yol kullanılır. Eski kodda (kaydedilen yol olduğu gibi) ilk beklenti başarısız olur: öbür diskin dosyası
    /// Finder'da gösterilirdi.
    @Test func finishedItemsFollowTheirDiskToAnotherMountPathAndNeverUseASameNamedDisk() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let disk = setup.root.appendingPathComponent("USB", isDirectory: true)
        let moved = setup.root.appendingPathComponent("USB 1", isDirectory: true)
        // İndirme "USB"ye bitti; sonra disk çıkarıldı, aynı adlı başka bir disk "USB" oldu, bizimki "USB 1" olarak geldi.
        let real = try setup.write("raport.pdf", on: moved, "ours")
        let impostor = try setup.write("raport.pdf", on: disk, "other disk")
        let legacyFile = try setup.write("eski.pdf", on: disk, "other disk, legacy")
        setup.probe.attach(disk.path, name: "USB", uuid: "OTHER-UUID")
        setup.probe.attach(moved.path, name: "USB", uuid: "DESC330-UUID")
        let record = setup.finished("2089b05ecca3d829", name: "raport.pdf", on: disk, uuid: "DESC330-UUID")
        let legacy = setup.finished("3a7c0f1e9d2b4c66", name: "eski.pdf", on: disk, uuid: nil)
        model.injectForPreview([record.transfer, legacy.transfer])
        model.recordHistory(model.records[record.id]!, result: .completed)
        model.recordHistory(model.records[legacy.id]!, result: .completed)
        let entry = try #require(model.transferHistory.first { $0.transferID == record.id.description })
        let legacyEntry = try #require(model.transferHistory.first { $0.transferID == legacy.id.description })
        #expect(entry.volume?.uuid == "DESC330-UUID" && legacyEntry.volume == nil)

        // Satır: Finder'da Göster.
        model.reveal(record.id)
        #expect(setup.revealed.map(\.path) == [real.path], "the item on USB 1, never the other disk's \(impostor.lastPathComponent)")
        // Bildirim: Aç ve Finder'da Göster.
        await model.handleNotificationTap(.button(.open, record.id))
        #expect(setup.opened.map(\.path) == [real.path])
        await model.handleNotificationTap(.button(.showInFinder, record.id))
        #expect(setup.revealed.map(\.path) == [real.path, real.path])
        // Hızlı Bakış ve sürükleme.
        model.quickLookTransfers([record.id])
        #expect(model.transferPreviewItems.map(\.path) == [real.path])
        model.endTransferQuickLook()
        let provider = try #require(model.dragItemProvider(for: record.id))
        #expect(try await provider.loadURL()?.path == real.path)
        // Geçmiş penceresinin Finder'da Göster'i.
        #expect(model.revealTransferHistoryEntry(entry))
        #expect(setup.revealed.last?.path == real.path)
        // Kayıtlar değişmez.
        #expect(model.records[record.id]?.localPath == disk.appendingPathComponent("Descarcari/raport.pdf").path)
        #expect(model.transferHistory.first { $0.id == entry.id }?.path == entry.path)
        #expect(model.toast == nil)

        // UUID'siz kayıt: eskisi gibi kaydedilen yol (bugünkü davranış).
        setup.revealed = []
        model.reveal(legacy.id)
        #expect(model.revealTransferHistoryEntry(legacyEntry))
        #expect(setup.revealed.map(\.path) == [legacyFile.path, legacyFile.path])

        // Disk hiç takılı değil, "USB"de yalnızca öbür disk: hiçbir şey açılmaz ya da gösterilmez.
        setup.probe.eject(moved.path)
        setup.revealed = []
        setup.opened = []
        model.reveal(record.id)
        #expect(setup.revealed.isEmpty && setup.openedFolders.isEmpty, "the other disk named USB is never shown")
        // Madde 400: kısa bildirim diskin adını ve takılı olmadığını söyler ("taşınmış ya da silinmiş" değil).
        let notConnected = setup.settings.t(.toastItemDiskNotConnected, "raport.pdf", "USB")
        #expect(model.toast?.message == notConnected)
        model.toast = nil
        await model.handleNotificationTap(.button(.open, record.id))
        await model.handleNotificationTap(.button(.showInFinder, record.id))
        #expect(setup.opened.isEmpty && setup.revealed.isEmpty)
        model.quickLookTransfers([record.id])
        #expect(model.transferPreviewURL == nil)
        #expect(model.dragItemProvider(for: record.id) == nil)
        #expect(!model.revealTransferHistoryEntry(entry))
        #expect(setup.revealed.isEmpty && setup.opened.isEmpty)
        #expect(model.shownToasts.suffix(4) == Array(repeating: notConnected, count: 4), "\(model.shownToasts)")
        // Geçmiş penceresi aynı metni kullanır; disk takılıyken ve UUID'siz kayıtta eski metin.
        #expect(model.missingItemsMessage([entry.name], disks: [model.disconnectedDisk(of: entry)]) == notConnected)
        #expect(model.disconnectedDisk(of: legacyEntry) == nil && model.disconnectedDisk(of: legacy.transfer) == nil)
        let usb = try #require(model.disconnectedDisk(of: record.transfer))
        let other = DiskVolume(mountPath: "/Volumes/Alt", name: "Alt", uuid: "ALT-UUID")
        #expect(model.missingItemsMessage(["a", "b"], disks: [usb, usb]) == setup.settings.t(.toastItemsDiskNotConnected, 2, "USB"))
        #expect(model.missingItemsMessage(["a", "b"], disks: [usb, other]) == setup.settings.t(.toastItemsMissing, 2))
        #expect(model.missingItemsMessage(["a", "b"], disks: [usb, nil]) == setup.settings.t(.toastItemsMissing, 2))

        // Disk kendi yerine döndü (öbür disk çıkarıldı): kaydedilen yol.
        try FileManager.default.removeItem(at: disk)
        try FileManager.default.moveItem(at: moved, to: disk)
        setup.probe.eject(disk.path)
        setup.probe.attach(disk.path, name: "USB", uuid: "DESC330-UUID")
        model.reveal(record.id)
        #expect(model.revealTransferHistoryEntry(entry))
        let home = disk.appendingPathComponent("Descarcari/raport.pdf").path
        #expect(setup.revealed.map(\.path) == [home, home])
        #expect(try String(contentsOfFile: home, encoding: .utf8) == "ours")
    }

    /// Satırın dosyası yerinde değilse klasörü açılır: disk "USB 1"de ise "USB 1"deki klasör, eski yoldaki öbür diskinki değil.
    @Test func showInFinderOpensTheFolderOnTheMovedDisk() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let disk = setup.root.appendingPathComponent("USB", isDirectory: true)
        let moved = setup.root.appendingPathComponent("USB 1", isDirectory: true)
        try setup.write("baska.txt", on: moved, "ours")
        try setup.write("baska.txt", on: disk, "other")
        setup.probe.attach(disk.path, name: "USB", uuid: "OTHER-UUID")
        setup.probe.attach(moved.path, name: "USB", uuid: "DESC330-UUID")
        let record = setup.finished("4b8d1f2e0c3a5d77", name: "silindi.iso", on: disk, uuid: "DESC330-UUID")
        setup.model.injectForPreview([record.transfer])
        setup.model.reveal(record.id)
        #expect(setup.revealed.isEmpty)
        #expect(setup.openedFolders.map { DiskVolumes.kernelPath($0.path) } == [DiskVolumes.kernelPath(moved.appendingPathComponent("Descarcari").path)])
    }

    /// Kaldır ve Verileri Çöp Sepeti'ne Taşı: disk "USB 1"deyse oradaki öğe taşınır; disk takılı değilken eski yoldaki öbür
    /// diskin aynı adlı dosyasına dokunulmaz ve taşınamadığı söylenir.
    @Test func trashingFollowsTheDiskAndNeverTouchesASameNamedDisk() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let disk = setup.root.appendingPathComponent("USB", isDirectory: true)
        let moved = setup.root.appendingPathComponent("USB 1", isDirectory: true)
        let real = try setup.write("a.bin", on: moved, "ours")
        try setup.write("a.bin", on: disk, "other")
        try setup.write("b.bin", on: disk, "other")
        setup.probe.attach(disk.path, name: "USB", uuid: "OTHER-UUID")
        setup.probe.attach(moved.path, name: "USB", uuid: "DESC330-UUID")
        let first = setup.finished("5c9e2f3a1d4b6e88", name: "a.bin", on: disk, uuid: "DESC330-UUID")
        let second = setup.finished("6d0f3a4b2e5c7f99", name: "b.bin", on: disk, uuid: "DESC330-UUID")
        model.injectForPreview([first.transfer, second.transfer])
        model.requestRemove([first.id], trashData: true)
        let trashFirst = try #require(model.alert?.action)
        trashFirst()
        model.alert = nil
        #expect(await setup.waitUntil { model.records[first.id] == nil })
        #expect(setup.trashed.map(\.path) == [real.path])
        // Disk hiç takılı değil: öbür diskin "b.bin"i Çöp Sepeti'ne taşınmaz.
        setup.probe.eject(moved.path)
        model.requestRemove([second.id], trashData: true)
        let trashSecond = try #require(model.alert?.action)
        trashSecond()
        #expect(await setup.waitUntil { model.records[second.id] == nil })
        #expect(setup.trashed.map(\.path) == [real.path])
        #expect(model.shownToasts.last == setup.settings.t(.toastTrashFailed, 1))
    }
}
