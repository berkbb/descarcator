// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

extension AppModelTests {
    /// Madde 110 (model, motorsuz): aynı adlı öğelerde öğe başına seçim (ada göre; verilmeyen adlara hepsine seçilen),
    /// bir öğe bile yerine konacaksa onaysız hiçbir şey olmaz; Ayarlar'daki önceden seçili seçim yerine koyma olamaz ve
    /// klasör çakışması yokken Sürdür İkisini de tut olur.
    @Test func sameNameChoicesCanBeGivenPerItem() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let remote = RemoteConnection(name: "sunucu", type: "alias")
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        try FileManager.default.createDirectory(at: local.appendingPathComponent("Klasor/ic"), withIntermediateDirectories: true)
        let names = ["a.txt", "b.txt", "c.txt", "d.txt"]
        var items: [URL] = []
        for name in names {
            items.append(local.appendingPathComponent(name))
            try Data(name.utf8).write(to: local.appendingPathComponent(name))
        }
        items.append(local.appendingPathComponent("Klasor", isDirectory: true))
        let onServer = names.map { RemoteEntry(path: "p/\($0)", name: $0, size: 5, modified: nil, isDirectory: false) }
            + [RemoteEntry(path: "p/Klasor", name: "Klasor", size: nil, modified: nil, isDirectory: true)]
        model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: "p", entries: onServer)
        let perItem: [String: SameNameChoice] = ["a.txt": .keepBoth, "b.txt": .skip, "c.txt": .replace, "Klasor": .resume]

        _ = await model.requestUpload(items)?.value
        let request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == names + ["Klasor"] && request.folderConflicts == ["Klasor"])
        model.resolveSameName(request, choice: .keepBoth, perItem: perItem)
        #expect(model.records.isEmpty, "yerine koyma onaysız yapılmaz")

        _ = await model.requestUpload(items)?.value
        model.resolveSameName(try #require(model.mainBrowser.sameNameRequest), choice: .skip, perItem: perItem, replaceConfirmed: true)
        #expect(Self.uploadTargets(model, in: "p", on: remote) == ["Klasor", "a 2.txt", "c.txt"])
        let bySource = Dictionary(model.records.values.compactMap { record in record.localPath.map { (URL(fileURLWithPath: $0).lastPathComponent, record) } },
                                  uniquingKeysWith: { $1 })
        #expect(bySource["c.txt"]?.rclone?.replaces == true && bySource["Klasor"]?.rclone?.onlyMissing == true)
        #expect(bySource["b.txt"] == nil && bySource["d.txt"] == nil, "d.txt'ye hepsine seçilen (atla) uygulanır")

        #expect(SameNameSheet.initialChoice(.resume, foldersConflict: false) == .keepBoth)
        #expect(SameNameSheet.initialChoice(.resume, foldersConflict: true) == .resume)
        #expect(SameNameSheet.initialChoice(.skip, foldersConflict: false) == .skip)
        fixture.settings.sameNameDefault = .skip
        let bundle = Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main
        #expect(AppSettings(defaults: fixture.defaults, bundle: bundle).sameNameDefault == .skip)
        fixture.defaults.set(SameNameChoice.replace.rawValue, forKey: "sameNameDefault")
        #expect(AppSettings(defaults: fixture.defaults, bundle: bundle).sameNameDefault == .keepBoth, "yerine koyma önceden seçilmez")
    }
}

extension AppModelTests {
    /// Madde 111 (model, motorsuz): sırada bekleyen ya da duraklatılan, henüz veri gelmemiş sunucu indirmesinin klasörü
    /// değişir (duraklatılan duraklatılmış kalır; yeni klasörde aynı ad varsa yeni ad); veri gelmiş olan değişmez. Bağlantı
    /// indirmesi Bağlantı Ekle sayfasına, eşitleme çifti yeni bir çift olarak sayfaya çoğaltılır; hiçbir şey eklenmez.
    @Test func queuedDownloadsChangeFolderAndTransfersDuplicateIntoSheets() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let remote = RemoteConnection(name: "sunucu", type: "alias")
        let entry = RemoteEntry(path: "belgeler/rapor.pdf", name: "rapor.pdf", size: 10, modified: nil, isDirectory: false)
        let old = fixture.downloads
        let new = fixture.root.appendingPathComponent("yeni", isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("var".utf8).write(to: new.appendingPathComponent("rapor.pdf"))
        func record(_ status: TransferStatus, completed: Int64 = 0) -> TransferID {
            let id = TransferID(engine: .rclone, native: UUID().uuidString)
            let target = old.appendingPathComponent("rapor.pdf")
            model.insertRecord(TransferRecord(id: id, name: entry.name, status: status, direction: .download, source: remote.fs + entry.path,
                                              directory: old.path, localPath: target.path, totalBytes: 10, completedBytes: completed,
                                              sawIncomplete: true, rclone: RcloneSpec.into(target, entry: entry, from: remote)))
            return id
        }
        let queued = record(.queued), paused = record(.paused), started = record(.paused, completed: 4)
        #expect(model.canDownloadElsewhere(try #require(model.transfer(queued))))
        #expect(!model.canDownloadElsewhere(try #require(model.transfer(started))), "yarım veri eski klasörde kalmasın")
        #expect(await model.downloadElsewhere(queued, to: new))
        #expect(await model.downloadElsewhere(paused, to: new))
        #expect(await !model.downloadElsewhere(started, to: new))
        #expect(model.records[queued]?.status == .queued && model.records[paused]?.status == .paused)
        #expect(model.records[queued]?.rclone?.dstFs == new.path && model.records[queued]?.rclone?.dstRemote == "rapor 2.pdf")
        #expect(model.records[paused]?.rclone?.dstRemote == "rapor 3.pdf", "taşınan ikinci indirme birincinin adını almaz")
        #expect(model.records[started]?.rclone?.dstFs == old.path)
        #expect(Self.text(new.appendingPathComponent("rapor.pdf")) == "var")

        let link = TransferID(engine: .aria2, native: "0123456789abcdef")
        model.insertRecord(TransferRecord(id: link, name: "dosya.iso", status: .completed, source: "https://example.com/dosya.iso",
                                          directory: new.path, labels: ["iş"]))
        #expect(model.canDuplicate(try #require(model.transfer(queued))), "sunucu indirmesi de çoğaltılır (duraklatılmış, aynı klasöre)")
        model.duplicateTransfer(link)
        let added = try #require(model.addLinksRequest)
        #expect(added.text == "https://example.com/dosya.iso" && added.directory.path == new.path && added.label == "iş")
        #expect(model.records.count == 4, "çoğaltma hiçbir şey eklemez")

        var pair = SyncPair(localPath: new.path, remote: "sunucu", remotePath: "yedek", mode: .twoWay, intervalMinutes: 60, hasBaseline: true,
                            confirmed: true)
        pair.maxSizeBytes = 1_000
        model.syncPairs = [pair]
        model.beginDuplicateSyncPair(pair.id)
        let copy = try #require(model.syncPairRequest)
        #expect(copy.isNew && copy.draft.id != pair.id && copy.draft.localPath == pair.localPath && copy.draft.remotePath == "yedek")
        #expect(copy.draft.mode == .twoWay && copy.draft.intervalMinutes == 60 && copy.draft.maxSizeBytes == 1_000)
        #expect(!copy.draft.hasBaseline && !copy.draft.confirmed && model.syncPairs.count == 1)
    }

    /// Madde 111, gerçek rclone ve testin `alias` bağlantısıyla: sunucu indirmesinin (dosya ve klasör) çoğaltması aynı yerel
    /// klasöre boş bir adla duraklatılmış yeniden sıraya girer (bitmemiş kopyanın adı da alınmaz), balonla söylenir ve
    /// kendiliğinden başlamaz; sürdürülünce aynı sunucu öğesi yeni adla iner, ilk indirmeye dokunulmaz.
    @Test func z606ServerDownloadDuplicatesPausedUnderAFreeNameInTheSameFolder() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = fixture.root.appendingPathComponent("z606-server", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("klasor"), withIntermediateDirectories: true)
        let payload = Data("z606 sunucu dosyası".utf8)
        try payload.write(to: server.appendingPathComponent("rapor.txt"))
        try Data("iç".utf8).write(to: server.appendingPathComponent("klasor/ic.txt"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "z606-alias", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("z606-alias")
        model.selectRemote("z606-alias")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 2 })
        model.download(try #require(model.mainBrowser.browser?.entries))
        #expect(await waitUntil(model, timeout: 30) {
            model.transfers.filter { $0.direction == .download && $0.status == .completed }.count == 2
        })
        let file = try #require(model.transfers.first { $0.name == "rapor.txt" }?.id)
        let folder = try #require(model.transfers.first { $0.name == "klasor" }?.id)
        let fileTransfer = try #require(model.transfer(file))
        let folderTransfer = try #require(model.transfer(folder))
        #expect(model.canDuplicate(fileTransfer) && model.canDuplicate(folderTransfer))

        func z606Added(_ action: () -> Void) throws -> TransferID {
            let before = Set(model.records.keys)
            action()
            return try #require(Set(model.records.keys).subtracting(before).first)
        }
        let fileCopy = try z606Added { model.duplicateTransfer(file) }
        let folderCopy = try z606Added { model.duplicateTransfer(folder) }
        let again = try z606Added { model.duplicateTransfer(file) }
        #expect(model.addLinksRequest == nil, "sunucu indirmesinin sayfası yoktur")
        #expect(model.shownToasts.filter { $0 == fixture.settings.t(.toastDuplicated, 1) }.count == 3, "\(model.shownToasts)")
        let downloads = fixture.downloads
        #expect(model.records[fileCopy]?.localPath == downloads.appendingPathComponent("rapor 2.txt").path)
        #expect(model.records[again]?.localPath == downloads.appendingPathComponent("rapor 3.txt").path, "bitmemiş kopyanın adı alınmaz")
        #expect(model.records[folderCopy]?.localPath == downloads.appendingPathComponent("klasor 2").path)
        #expect(model.records[fileCopy]?.source == model.records[file]?.source && model.records[fileCopy]?.rclone?.srcRemote == "rapor.txt")
        #expect(model.records[folderCopy]?.rclone?.srcFs == model.records[folder]?.rclone?.srcFs)

        // Hiçbir şey kendiliğinden başlamaz.
        await model.refresh()
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        for id in [fileCopy, folderCopy, again] { #expect(model.records[id]?.status == .paused) }
        #expect(!FileManager.default.fileExists(atPath: downloads.appendingPathComponent("rapor 2.txt").path))

        await model.resumeTransfers([fileCopy, folderCopy])
        #expect(await waitUntil(model, timeout: 60) {
            model.records[fileCopy]?.status == .completed && model.records[folderCopy]?.status == .completed
        })
        #expect(try Data(contentsOf: downloads.appendingPathComponent("rapor 2.txt")) == payload)
        #expect(try Data(contentsOf: downloads.appendingPathComponent("klasor 2/ic.txt")) == Data("iç".utf8))
        #expect(try Data(contentsOf: downloads.appendingPathComponent("rapor.txt")) == payload)
        #expect(model.records[again]?.status == .paused)
    }
}

extension TransferActionsAppTests {
    /// Madde 114: ayar açıkken başlatılan tek dosya yüklemesi bitince sunucudaki kopya özetle doğrulanır ve kaynak yalnızca
    /// özet aynıysa Çöp Sepeti'ne (testin klasörü) taşınır; ayar kapalıyken başlatılanlar yerinde kalır. Klasör de
    /// (2026-11-07, `UploadTrashFolderAppTests`) her dosyası doğrulanınca tek öğe olarak taşınır.
    @Test func verifiedUploadsMoveOnlyTheirSourceFilesToTheTrash() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        settings.trashUploadedAfterVerify = true
        await model.launch()
        let server = try await Self.uploadServer(fixture)
        let (file, folder, _) = try Self.uploadItems(fixture)
        let bytes = try Data(contentsOf: file)
        func completed() -> Int { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count }

        #expect(await model.uploadFromOtherApp([file, folder], toRemote: "sunucu", folder: "Gelen") == .started(2))
        #expect(await waitUntil(model) { completed() == 2 })
        #expect(await waitUntil(model) { trash.items.count == 2 })
        await model.waitForVerifications()
        #expect(Set(trash.items) == [file, folder] && !FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path), "the verified folder goes as one item")
        #expect(try Data(contentsOf: server.appendingPathComponent("Gelen/veri.bin")) == bytes)
        let record = try #require(model.records.values.first { $0.localPath == file.path })
        #expect(record.trashSourceAfterUpload == nil)
        if case .checksumMatched = record.verification {} else { Issue.record("özet karşılaştırılmadı: \(String(describing: record.verification))") }
        #expect(model.shownToasts.contains(settings.t(.toastUploadTrashed, "veri.bin")))

        // Ayar kapalıyken başlatılan yükleme yerinde kalır.
        settings.trashUploadedAfterVerify = false
        let second = file.deletingLastPathComponent().appendingPathComponent("ikinci.txt")
        try Data("ikinci".utf8).write(to: second)
        #expect(await model.uploadFromOtherApp([second], toRemote: "sunucu", folder: "Gelen") == .started(1))
        #expect(await waitUntil(model) { completed() == 3 })
        await model.waitForVerifications()
        #expect(trash.items.count == 2 && FileManager.default.fileExists(atPath: second.path))
    }
}
