// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Finder tarzı tuşlar ve bırakmalar (madde 122, 126, 127, 128, 131, 134). Motor gerekmeyenler ayrı bir modelle; Finder,
/// uygulamalar ve pano hiç açılmaz (açma ve gösterme kayıt eden yerlerle değiştirilir).
@Suite @MainActor struct FinderStyleTests {
    private func makeModel() throws -> (AppModel, AppSettings, URL, () -> Void) {
        let store = try TestDefaults("DescarcatorFinderStyle")
        let support = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true))
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.notifyOnFinish = false
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        return (model, settings, support, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    private func finished(_ name: String, at path: URL?, engine: EngineKind = .aria2, status: TransferStatus = .completed,
                          direction: TransferDirection = .download) -> Transfer {
        var transfer = Transfer(id: TransferID(engine: engine, native: name), name: name, status: status, direction: direction)
        transfer.localPath = path
        return transfer
    }

    /// Madde 127: biten bağlantı ve torrent karantinadan sonra Finder'da gösterilir; açılacak öğe, sunucudan indirme ve ayar
    /// kapalıyken gösterilmez.
    @Test func finishedLinksAreRevealedOnlyWhenAsked() async throws {
        let (model, settings, folder, cleanUp) = try makeModel()
        defer { cleanUp() }
        var revealed: [URL] = []
        var opened: [URL] = []
        model.revealInFinder = { revealed.append($0) }
        model.openDownloaded = { opened.append($0) }
        func finish(_ name: String, engine: EngineKind = .aria2, opens: Bool = false) throws -> URL {
            let path = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: path)
            var record = TransferRecord(id: TransferID(engine: engine, native: name), name: name, status: .completed,
                                        localPath: path.path, sawIncomplete: true, openWhenDone: opens)
            model.complete(&record, transfer: finished(name, at: path, engine: engine))
            return path
        }
        let off = try finish("kapali.txt")
        settings.revealAfterDownload = true
        let link = try finish("bag.txt")
        let torrent = try finish("torrent.txt", engine: .transmission)
        _ = try finish("sunucu.txt", engine: .rclone)
        let opening = try finish("ac.txt", opens: true)
        #expect(await waitUntil(model) { revealed.count == 2 && opened.count == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(Set(revealed) == [link, torrent] && opened == [opening] && !revealed.contains(off))
    }

    /// Madde 126: pencereye bırakılan sıradan dosya sessizce yok sayılmaz: tek öğeden torrent oluşturulur, bağlantı yoksa
    /// birden çok öğe için sorulacak bir şey yoktur.
    @Test func ordinaryDroppedFilesOfferCreateTorrent() throws {
        let (model, settings, folder, cleanUp) = try makeModel()
        defer { cleanUp() }
        let file = folder.appendingPathComponent("rapor.pdf")
        let other = folder.appendingPathComponent("not.txt")
        try Data("pdf".utf8).write(to: file)
        try Data("not".utf8).write(to: other)
        #expect(AppModel.ordinaryFiles([file, folder.appendingPathComponent("a.torrent"), URL(string: "https://example.com/a")!]) == [file])

        model.handleDrop([file])
        let alert = try #require(model.alert)
        #expect(alert.title == settings.t(.dropOrdinaryTitle, 1) && alert.actionTitle == settings.t(.menuCreateTorrent))
        #expect(alert.secondaryAction == nil, "bağlantı yokken yükleme önerilmez")
        #expect(model.createTorrentRequest == nil, "sormadan hiçbir şey açılmaz")
        alert.action?()
        #expect(model.createTorrentRequest?.source == file)

        model.alert = nil
        model.createTorrentRequest = nil
        model.handleDrop([file, other])
        #expect(model.alert == nil && model.createTorrentRequest == nil)
    }

    /// Madde 122: ⌘C yalnızca bu Mac'te öğesi olan biten indirmeleri kopyalar; ⌘↓ onları `openAfterDownload` ile açar,
    /// metin düzenlenirken hiçbir şey açmaz. Madde 134: ⌫ yalnızca niteleyicisiz, öndeki pencerede, sayfa ve yazı yokken.
    @Test func finderKeysUseTheFinishedDownloadsAndRespectTextFields() async throws {
        let (model, _, folder, cleanUp) = try makeModel()
        defer { cleanUp() }
        var opened: [URL] = []
        model.openDownloaded = { opened.append($0) }
        let done = folder.appendingPathComponent("bitti.txt")
        let seeding = folder.appendingPathComponent("paylasilan")
        try Data("x".utf8).write(to: done)
        try FileManager.default.createDirectory(at: seeding, withIntermediateDirectories: true)
        model.injectForPreview([
            finished("bitti", at: done), finished("gonderilen", at: seeding, engine: .transmission, status: .seeding),
            finished("yarim", at: done, status: .downloading), finished("yuklenen", at: done, engine: .rclone, direction: .upload),
            finished("silinen", at: folder.appendingPathComponent("yok.txt")),
        ])
        let all = Set(model.transfers.map(\.id))
        #expect(model.copyableDownloads(all) == [done, seeding])
        model.selection = all
        #expect(model.canOpenSelection(in: nil))

        model.openSelectionCommand(in: nil, editingText: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(opened.isEmpty)
        model.openSelectionCommand(in: nil, editingText: false)
        #expect(await waitUntil(model, timeout: 5) { opened.count == 2 })
        #expect(Set(opened) == [done, seeding])
        model.selection = [TransferID(engine: .aria2, native: "yarim")]
        #expect(!model.canOpenSelection(in: nil))

        let delete = KeyboardShortcutData.SpecialKey.delete.keyCode
        #expect(RecentRemovalKey.accepts(keyCode: delete, modifiers: [], isKeyWindow: true, hasSheet: false, editingText: false))
        #expect(!RecentRemovalKey.accepts(keyCode: delete, modifiers: [], isKeyWindow: true, hasSheet: true, editingText: false))
        #expect(!RecentRemovalKey.accepts(keyCode: delete, modifiers: [], isKeyWindow: true, hasSheet: false, editingText: true))
        #expect(!RecentRemovalKey.accepts(keyCode: delete, modifiers: [.command], isKeyWindow: true, hasSheet: false, editingText: false))
        #expect(!RecentRemovalKey.accepts(keyCode: delete, modifiers: [], isKeyWindow: false, hasSheet: false, editingText: false))
        #expect(!RecentRemovalKey.accepts(keyCode: 0, modifiers: [], isKeyWindow: true, hasSheet: false, editingText: false))
    }

    @Test func browserHorizontalArrowKeysNavigateDirectoriesOnlyAndRespectRename() throws {
        let (model, _, _, cleanUp) = try makeModel()
        defer { cleanUp() }

        let session = model.mainBrowser
        let folder = RemoteEntry(path: "Belgeler/Alt", name: "Alt", size: nil, modified: nil, isDirectory: true)
        let file = RemoteEntry(path: "Belgeler/not.txt", name: "not.txt", size: 12, modified: nil, isDirectory: false)
        session.browser = RemoteBrowserState(remote: RemoteConnection(name: "yerel", type: "local"),
                                             path: "Belgeler", entries: [folder, file])

        // Sıradan dosya → ile açılmaz (indirme başlatmaz).
        session.selection = [file.id]
        #expect(!model.enterSelectedBrowserFolder(in: session, editingText: false))
        #expect(session.browser?.path == "Belgeler")

        // Klasör seçiliyken metin düzenleniyorsa veya ad değiştiriliyorsa ok tuşları metne gider.
        session.selection = [folder.id]
        #expect(!model.enterSelectedBrowserFolder(in: session, editingText: true))
        session.renamingEntry = folder.id
        #expect(!model.enterSelectedBrowserFolder(in: session, editingText: false))
        #expect(!model.navigateToParentBrowserFolder(in: session, editingText: false))
        session.renamingEntry = nil

        #expect(model.enterSelectedBrowserFolder(in: session, editingText: false))
        #expect(session.browser?.path == "Belgeler/Alt")

        #expect(!model.navigateToParentBrowserFolder(in: session, editingText: true))
        #expect(model.navigateToParentBrowserFolder(in: session, editingText: false))
        #expect(session.browser?.path == "Belgeler")
        #expect(model.navigateToParentBrowserFolder(in: session, editingText: false))
        #expect(session.browser?.path == "")
        #expect(!model.navigateToParentBrowserFolder(in: session, editingText: false))
    }
}

/// Bırakarak yükleme (madde 128, 131): gerçek rclone ve yerel bir sunucuyla.
@Suite(.serialized) @MainActor struct FinderStyleUploadTests {
    /// Yol çubuğundaki üst klasöre bırakılan dosyalar oraya yüklenir; aynı ad denetimi o klasörün listesiyle yapılır.
    /// "Bırakılanları yüklemeden önce sor" açıkken sunucu ve klasör söylenir, onaydan önce hiçbir şey başlamaz.
    @Test func pathBarDropsUploadIntoThatFolderAfterConfirmation() async throws {
        try #require(allEnginesAvailable)
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        await model.launch()
        let server = try await AppModelTests.localServer(fixture, files: ["rapor.txt": "sunucudaki", "Belgeler/eski.txt": "eski"],
                                                         name: "sunucu")
        model.sidebarSelection = .remote("sunucu")
        _ = model.selectRemote("sunucu", path: "Belgeler", in: model.mainBrowser)
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.path == "Belgeler" && model.mainBrowser.browser?.entries.count == 1 },
                "\(browserDiagnosis(model))")
        let report = fixture.root.appendingPathComponent("rapor.txt")
        let fresh = fixture.root.appendingPathComponent("yeni.txt")
        try Data("yerel".utf8).write(to: report)
        try Data("yeni".utf8).write(to: fresh)

        settings.confirmDropUploads = true
        #expect(model.uploadDropped([fresh, report], in: model.mainBrowser, folder: ""))
        let alert = try #require(model.alert)
        #expect(alert.title == settings.t(.uploadDropConfirmTitle, "sunucu") && alert.message == settings.t(.uploadDropConfirmMessage, 2))
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.transfers.isEmpty && model.mainBrowser.sameNameRequest == nil, "onaydan önce hiçbir şey yüklenmez")

        model.alert = nil
        alert.action?()
        // Kökteki "rapor.txt" sorulur (açık klasör "Belgeler"de değil); soru kökü hedefler.
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.sameNameRequest != nil })
        let question = try #require(model.mainBrowser.sameNameRequest)
        #expect(question.folder == "" && question.conflicts == ["rapor.txt"])
        #expect(try String(contentsOf: server.appendingPathComponent("rapor.txt"), encoding: .utf8) == "sunucudaki")
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler/yeni.txt").path))
        #expect(model.mainBrowser.browser?.path == "Belgeler", "yol çubuğuna bırakmak klasörü değiştirmez")
    }
}
