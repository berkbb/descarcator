// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Descarcator
@testable import DescarcatorCore

/// Aktarım listesinde Hızlı Bakış ve sürükleme (madde 66) için gerçek biçimli aktarımlar: aria2 tek dosya, gönderilen
/// tek dosyalı torrent, bitmiş çok dosyalı torrent (klasör), rclone indirmesi, süren aria2 indirmesi (`.aria2` denetim
/// dosyasıyla), rclone yüklemesi ve dosyası silinmiş bir aria2 indirmesi. Dosyalar geçici bir klasördedir.
@MainActor final class QuickLookFixture {
    let root: URL
    let transfers: [Transfer]
    /// Gösterilebilir öğeleri olanlar (aktarım kimliği → öğe).
    let items: [TransferID: URL]
    let running: Transfer
    let upload: Transfer
    let gone: Transfer

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorQuickLook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let root = base.resolvingSymlinksInPath()
        self.root = root
        func write(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("hello world".utf8).write(to: url)
            return url
        }
        let downloads = root.appendingPathComponent("Descarcari", isDirectory: true)
        let iso = try write("Descarcari/ubuntu-26.04.iso")
        let film = try write("Descarcari/film.mkv")
        _ = try write("Descarcari/Album 2026/01.flac")
        _ = try write("Descarcari/Album 2026/02.flac")
        let album = downloads.appendingPathComponent("Album 2026")
        let report = try write("Descarcari/raport.pdf")
        _ = try write("Descarcari/partial.iso")
        _ = try write("Descarcari/partial.iso.aria2")
        let source = try write("Documente/prezentare.key")

        func aria2(_ gid: String, _ state: String, _ file: String) -> Transfer {
            Aria2Mapper.transfer(from: [
                "gid": .string(gid), "status": .string(state), "totalLength": "11", "completedLength": .string(state == "complete" ? "11" : "4"),
                "downloadSpeed": .string(state == "active" ? "1000" : "0"), "uploadSpeed": "0", "connections": "1", "errorCode": "0",
                "dir": .string(downloads.path),
                "files": [["path": .string(downloads.appendingPathComponent(file).path), "length": "11", "completedLength": "11",
                           "selected": "true", "uris": [["uri": .string("https://example.invalid/\(file)"), "status": "used"]]]],
            ])!
        }
        func torrent(_ hash: String, _ code: Int, _ name: String, files: [String]) -> Transfer {
            TransmissionMapper.transfer(from: [
                "hashString": .string(hash), "name": .string(name), "status": .number(Double(code)), "error": 0, "errorString": "",
                "sizeWhenDone": 22, "leftUntilDone": 0, "percentDone": 1, "metadataPercentComplete": 1, "rateDownload": 0,
                "rateUpload": 0, "eta": -1, "uploadedEver": 0, "uploadRatio": 0, "peersConnected": 0, "downloadDir": .string(downloads.path),
                "addedDate": 1_792_800_000, "doneDate": 1_792_800_100, "downloadedEver": 22,
                "files": .array(files.map { ["name": .string($0), "length": 11, "bytesCompleted": 11] }),
            ])!
        }
        func rclone(_ id: String, _ status: TransferStatus, _ direction: TransferDirection, _ local: URL) -> Transfer {
            TransferRecord(id: TransferID(engine: .rclone, native: id), name: local.lastPathComponent, status: status, direction: direction,
                           source: "sftp-acasa:/srv/\(local.lastPathComponent)", directory: local.deletingLastPathComponent().path,
                           localPath: local.path, totalBytes: 11, sawIncomplete: true).transfer
        }
        let done = aria2("2089b05ecca3d829", "complete", "ubuntu-26.04.iso")
        let seeding = torrent("c9e15763f722f23e98a29decdfae341b98d53056", 6, "film.mkv", files: ["film.mkv"])
        let finished = torrent("5a1b8d2f3e4c6b7a8d9e0f1a2b3c4d5e6f7a8b9c", 0, "Album 2026", files: ["Album 2026/01.flac", "Album 2026/02.flac"])
        let fetched = rclone("6D1C9A35-1B2E-4F44-8C0B-3F7E9A2D1C55", .completed, .download, report)
        running = aria2("3a7c0f1e9d2b4c66", "active", "partial.iso")
        upload = rclone("8E2B7C41-5A3D-4E19-9F6A-1C2D3E4F5A6B", .completed, .upload, source)
        gone = aria2("4b8d1f2e0c3a5d77", "complete", "sters.iso")
        var list = [done, seeding, running, finished, upload, fetched, gone]
        for index in list.indices { list[index].addedAt = Date(timeIntervalSince1970: 1_792_800_000 + Double(index)) }
        transfers = list
        items = [done.id: iso.standardizedFileURL, seeding.id: film.standardizedFileURL, finished.id: album.standardizedFileURL,
                 fetched.id: report.standardizedFileURL]
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static func makeModel(_ language: String = "tr") throws -> (AppModel, AppSettings, () -> Void) {
        let store = try TestDefaults("DescarcatorQuickLook")
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        return (model, settings, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }
}

// MARK: - Model

@Suite @MainActor struct QuickLookModelTests {
    @Test func spaceOpensTheFinishedItemsInListOrderAndClosesAgain() throws {
        let fixture = try QuickLookFixture()
        let (model, _, cleanUp) = try QuickLookFixture.makeModel()
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        model.sidebarSelection = .filter(.all)
        model.selection = Set(fixture.transfers.map(\.id)).subtracting([fixture.gone.id])
        #expect(model.canToggleQuickLook)
        model.toggleQuickLook()
        let expected = model.visibleTransfers.compactMap { fixture.items[$0.id] }
        #expect(expected.count == 4)
        #expect(model.transferPreviewItems == expected)
        #expect(model.transferPreviewURL == expected.first)
        #expect(model.toast == nil)
        // Boşluk yeniden: panel kapanır; menü kapatmak için etkin kalır.
        #expect(model.canToggleQuickLook)
        model.toggleQuickLook()
        #expect(model.transferPreviewURL == nil)
        // Tarayıcıya geçilince açık önizleme kapanır.
        model.quickLookTransfers([fixture.transfers[0].id])
        #expect(model.transferPreviewURL == fixture.items[fixture.transfers[0].id])
        model.sidebarSelection = .remote("sftp-acasa")
        model.sidebarSelectionChanged()
        #expect(model.transferPreviewURL == nil)
    }

    /// Madde 89: paylaşılan panelin göstermesi gereken, gösterilen görünüme göre (`quickLookPresentation`); panel kendisi
    /// kapanınca ya da adımlanınca model izler; görünümler arasında geçmek öbürünün önizlemesini bitirir (tarayıcıda
    /// önbellek silinir). Panel yaratılmaz (görünüm yok).
    @Test func presentationFollowsTheShownViewAndThePanel() throws {
        let fixture = try QuickLookFixture()
        let (model, _, cleanUp) = try QuickLookFixture.makeModel()
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        let remote = RemoteConnection(name: "sunucu", type: "sftp")
        model.remotesForPreview([remote])
        model.mainBrowser.browser = RemoteBrowserState(remote: remote, path: "", entries: [])
        model.sidebarSelection = .filter(.all)
        #expect(model.quickLookPresentation == nil)
        model.selection = Set(fixture.items.keys)
        model.toggleQuickLook()
        let items = model.visibleTransfers.compactMap { fixture.items[$0.id] }
        #expect(model.quickLookPresentation == QuickLookPresentation(owner: .transfers, items: items, current: items[0]))
        // Oklar: yalnızca öğelerden birine; panel kapanınca biter.
        model.quickLookPanelStepped(to: items[2], owner: .transfers)
        #expect(model.quickLookPresentation?.current == items[2])
        model.quickLookPanelStepped(to: fixture.root.appendingPathComponent("baska.iso"), owner: .transfers)
        model.quickLookPanelStepped(to: items[1], owner: .browser(model.mainBrowser.id))
        #expect(model.transferPreviewURL == items[2])
        model.quickLookPanelClosed(.transfers)
        #expect(model.transferPreviewURL == nil && model.quickLookPresentation == nil)
        // Kapalıyken adım gelmez; gelirse yok sayılır.
        model.quickLookPanelStepped(to: items[1], owner: .transfers)
        #expect(model.transferPreviewURL == nil)

        // Tarayıcının önizlemesi (önbellekteki dosya) yalnızca bağlantı gösterilirken istenir.
        model.toggleQuickLook()
        model.sidebarSelection = .remote(remote.name)
        model.sidebarSelectionChanged()
        #expect(model.transferPreviewURL == nil)
        let folder = model.quickLookDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("not.txt")
        try Data("x".utf8).write(to: file)
        model.mainBrowser.quickLookFolder = folder
        model.mainBrowser.quickLookURL = file
        #expect(model.quickLookPresentation == QuickLookPresentation(owner: .browser(model.mainBrowser.id), items: [file], current: file))
        model.quickLookPanelClosed(.browser(model.mainBrowser.id))
        #expect(model.mainBrowser.quickLookURL == nil && !FileManager.default.fileExists(atPath: folder.path))
        // Aktarımlara dönmek tarayıcının önizlemesini bitirir ve önbelleğini siler.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        model.mainBrowser.quickLookFolder = folder
        model.mainBrowser.quickLookURL = file
        model.sidebarSelection = .filter(.all)
        model.sidebarSelectionChanged()
        #expect(model.mainBrowser.quickLookURL == nil && model.quickLookPresentation == nil && !FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func runningFailedAndUploadSelectionsDoNothing() throws {
        let fixture = try QuickLookFixture()
        let (model, _, cleanUp) = try QuickLookFixture.makeModel()
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        model.selection = [fixture.running.id, fixture.upload.id]
        #expect(!model.canToggleQuickLook)
        model.toggleQuickLook()
        #expect(model.transferPreviewURL == nil && model.toast == nil)
        model.selection = []
        #expect(!model.canToggleQuickLook)
    }

    @Test(arguments: ["tr", "en", "ro"])
    func movedOrDeletedFilesShowAShortToast(language: String) throws {
        let fixture = try QuickLookFixture()
        let (model, settings, cleanUp) = try QuickLookFixture.makeModel(language)
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        // Yalnızca silinen: önizleme açılmaz, adıyla söylenir (menü durumdan karar verir, etkin kalır).
        model.selection = [fixture.gone.id]
        #expect(model.canToggleQuickLook)
        model.toggleQuickLook()
        #expect(model.transferPreviewURL == nil)
        #expect(model.toast?.message == settings.t(.toastItemMissing, "sters.iso"))
        // Silinen ve yerinde olan: yerinde olan açılır, silinen yine söylenir.
        model.toast = nil
        let done = fixture.transfers[0]
        model.selection = [fixture.gone.id, done.id]
        model.toggleQuickLook()
        #expect(model.transferPreviewItems == [fixture.items[done.id]!])
        #expect(model.toast?.message == settings.t(.toastItemMissing, "sters.iso"))
        model.endTransferQuickLook()
        // İki silinen: sayısı.
        let album = try #require(fixture.transfers.first { $0.name == "Album 2026" })
        try FileManager.default.removeItem(at: fixture.items[album.id]!)
        model.selection = [fixture.gone.id, album.id]
        model.toggleQuickLook()
        #expect(model.transferPreviewURL == nil)
        #expect(model.toast?.message == settings.t(.toastItemsMissing, 2))
    }

    @Test func dragGivesFileURLsOnlyForFinishedItemsOnDisk() async throws {
        let fixture = try QuickLookFixture()
        let (model, settings, cleanUp) = try QuickLookFixture.makeModel()
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        for transfer in fixture.transfers {
            let provider = model.dragItemProvider(for: transfer.id)
            guard let expected = fixture.items[transfer.id] else {
                #expect(provider == nil, "\(transfer.name)")
                continue
            }
            let item = try #require(provider, "\(transfer.name)")
            #expect(item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier), "\(transfer.name)")
            #expect(item.suggestedName == expected.lastPathComponent)
            let url = try await item.loadURL()
            #expect(url?.standardizedFileURL == expected, "\(transfer.name)")
        }
        // Silinen dosya sürüklenirken de söylenir.
        #expect(model.toast?.message == settings.t(.toastItemMissing, "sters.iso"))
    }

    @Test func droppingAListedDownloadBackDoesNotAddItAgain() throws {
        let fixture = try QuickLookFixture()
        let (model, _, cleanUp) = try QuickLookFixture.makeModel()
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        let listed = Array(fixture.items.values)
        let outside = URL(fileURLWithPath: "/tmp/elsewhere/linux.torrent")
        let link = try #require(URL(string: "https://example.invalid/linux.torrent"))
        #expect(model.droppedURLsToAdd(listed + [outside, link]) == [outside, link])
        // Yüklemenin kaynağı bir indirme değildir.
        let source = try #require(fixture.upload.localPath)
        #expect(model.droppedURLsToAdd([source]) == [source])
    }
}

// MARK: - Olaylar ve pencereler (alt süreçte: ana menü ve olay izleyicisi süreç genelidir)

@Suite struct QuickLookEventTests {
    /// Boşluk: odaktaki arama alanına yazılır; ana penceredeki tabloda Hızlı Bakış'ı açar ve kapatır; düğmede, sayfada ve
    /// başka pencerede menüye gitmez. Menü öğesi gerçek `QuickLookCommand`'dır (`NSHostingMenu`).
    @Test(arguments: ["tr", "en", "ro"])
    func spaceGoesToTextFieldsAndOpensQuickLookOnlyInTheMainList(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { QuickLookHarness.runSpaceRouting(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }

    /// Gerçek ana pencerenin aktarım listesi: satırların sürükleme yazıcıları tam olarak uygun öğelerin dosya bağlantılarını
    /// verir (sıralama elle de ada göre de), dışarıya yalnızca kopyalama; satırın menüsünde Hızlı Bakış Finder'da Göster'in
    /// önünde ve yalnızca biten indirmelerde etkin; arama alanı odaktayken Boşluk aramaya yazılır.
    @Test(arguments: ["tr", "en", "ro"])
    func transferListDragsFileURLsAndOffersQuickLook(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { QuickLookHarness.runMainWindow(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

/// Boş bir tablo ilk yanıtlayıcı olmayı reddeder; listelerin yerine geçen tablo odak alır.
final class FocusableTable: NSTableView {
    override var acceptsFirstResponder: Bool { true }
}

/// Tam Klavye Erişimi açıkmış gibi odak alan düğme (test Mac'inde ayar kapalı olabilir).
final class FocusableButton: NSButton {
    override var acceptsFirstResponder: Bool { true }
}

final class ButtonTarget: NSObject {
    var pressed = 0
    @objc func press(_ sender: Any?) { pressed += 1 }
}

@MainActor
enum QuickLookHarness {
    static func fail(_ code: Int32, _ message: String) -> Int32 {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        return code
    }

    static func space(_ window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                         isARepeat: false, keyCode: 49)!
    }

    /// Görünüm menüsü: gerçek `QuickLookCommand`. - Returns: menü öğesi.
    static func installMenu(model: AppModel, settings: AppSettings) -> NSMenuItem? {
        let commands = NSHostingMenu(rootView: QuickLookCommand(model: model, settings: settings))
        commands.update()
        let main = NSMenu()
        let view = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        view.submenu = commands
        main.addItem(view)
        NSApplication.shared.mainMenu = main
        return commands.items.first
    }

    static func runSpaceRouting(language: String) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let fixture = try? QuickLookFixture(), let made = try? QuickLookFixture.makeModel(language) else { return 2 }
        let (model, settings, cleanUp) = made
        defer { cleanUp() }
        model.injectForPreview(fixture.transfers)
        let done = fixture.transfers[0]
        model.selection = [done.id]
        QuickLookKeys.install()
        defer { QuickLookKeys.uninstall() }
        guard let item = installMenu(model: model, settings: settings) else { return fail(3, "no menu item") }
        guard item.title == settings.t(.menuQuickLook), item.keyEquivalent == " ", item.keyEquivalentModifierMask.isEmpty, item.isEnabled else {
            return fail(3, "menu item \(item.title) '\(item.keyEquivalent)' \(item.keyEquivalentModifierMask) \(item.isEnabled)")
        }

        let window = OffscreenWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 480, height: 320), styleMask: [.titled], backing: .buffered,
                                     defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(WindowID.main)
        let search = NSSearchField(frame: NSRect(x: 10, y: 280, width: 200, height: 24))
        let table = FocusableTable(frame: NSRect(x: 10, y: 60, width: 300, height: 200))
        let target = ButtonTarget()
        let button = FocusableButton(title: "OK", target: target, action: #selector(ButtonTarget.press(_:)))
        button.frame = NSRect(x: 320, y: 10, width: 80, height: 30)
        for view in [search, table, button] as [NSView] { window.contentView?.addSubview(view) }
        window.orderFrontRegardless()
        defer { window.close() }

        // Arama alanı odakta: boşluk metne yazılır, Hızlı Bakış açılmaz.
        guard window.makeFirstResponder(search), window.firstResponder is NSText else { return fail(4, "search field not focused") }
        guard QuickLookKeys.bypassesMenus(space(window)) else { return fail(4, "text field not routed to the window") }
        app.sendEvent(space(window))
        guard model.transferPreviewURL == nil, search.currentEditor()?.string == " " else {
            return fail(4, "search: preview \(String(describing: model.transferPreviewURL)) text '\(search.currentEditor()?.string ?? "-")'")
        }
        // Liste (tablo) odakta: menü açar, ikinci Boşluk kapatır.
        guard window.makeFirstResponder(table), window.firstResponder === table, !QuickLookKeys.bypassesMenus(space(window)) else {
            return fail(5, "table not focused")
        }
        app.sendEvent(space(window))
        guard model.transferPreviewURL == fixture.items[done.id] else { return fail(5, "table: preview \(String(describing: model.transferPreviewURL))") }
        app.sendEvent(space(window))
        guard model.transferPreviewURL == nil else { return fail(5, "second space did not close") }
        // Odaktaki düğme (Tam Klavye Erişimi): menü tuşu çalmaz.
        guard window.makeFirstResponder(button), window.firstResponder === button else { return fail(6, "button not focused") }
        guard QuickLookKeys.bypassesMenus(space(window)) else { return fail(6, "button not routed to the window") }
        app.sendEvent(space(window))
        guard model.transferPreviewURL == nil else { return fail(6, "button: preview opened") }
        // Başka bir pencerenin tablosu (ör. İleti Günlüğü): menüye gitmez.
        let other = OffscreenWindow(contentRect: NSRect(x: -30_000, y: -29_000, width: 300, height: 200), styleMask: [.titled],
                                    backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        let otherTable = FocusableTable(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        other.contentView?.addSubview(otherTable)
        other.orderFrontRegardless()
        defer { other.close() }
        guard other.makeFirstResponder(otherTable), other.firstResponder === otherTable else { return fail(7, "other table not focused") }
        app.sendEvent(space(other))
        guard model.transferPreviewURL == nil else { return fail(7, "other window: preview opened") }
        // Ana pencerede sayfa açıkken: menüye gitmez.
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard window.attachedSheet != nil else { return fail(8, "sheet not attached") }
        window.makeFirstResponder(table)
        app.sendEvent(space(window))
        window.endSheet(sheet)
        guard model.transferPreviewURL == nil else { return fail(8, "sheet: preview opened") }
        // Uygun seçim yokken menü devre dışıdır: tablo odakta olsa da bir şey olmaz.
        model.selection = [fixture.running.id, fixture.upload.id]
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        item.menu?.update()
        guard !item.isEnabled else { return fail(9, "menu enabled for running and upload") }
        window.makeFirstResponder(table)
        app.sendEvent(space(window))
        guard model.transferPreviewURL == nil, model.toast == nil else { return fail(9, "ineligible selection opened something") }
        return 0
    }

    static func runMainWindow(language: String) -> Int32 {
        guard let fixture = try? QuickLookFixture() else { return 2 }
        let done = fixture.transfers[0]
        return WindowLayoutHarness.withMainWindow(language: language) { model, settings in
            model.injectForPreview(fixture.transfers)
            model.sidebarSelection = .filter(.all)
            model.selection = [done.id]
        } body: { window, model, settings in
            window.identifier = NSUserInterfaceItemIdentifier(WindowID.main)
            WindowLayoutHarness.layOut(window, width: 1120)
            // Sürükleme: elle sıralamada (satır listede de taşınır) ve ada göre sıralamada.
            for sort in [settings.transferSort, TransferSort(key: .name)] {
                settings.transferSort = sort
                WindowLayoutHarness.layOut(window, width: 1120)
                if let code = checkDrag(window, model: model, fixture: fixture, manual: sort.allowsManualOrder) { return code }
            }
            settings.transferSort = TransferSort()
            WindowLayoutHarness.layOut(window, width: 1120)
            // Satır menüsü: Hızlı Bakış, Finder'da Göster'in önünde; biten indirmelerde etkin.
            for width in [860, 1120] {
                WindowLayoutHarness.layOut(window, width: width)
                if let code = checkContextMenu(window, model: model, settings: settings, fixture: fixture, width: width) { return code }
            }
            WindowLayoutHarness.snapshot(window, name: "\(language)-quicklook-window")
            // Arama alanı odaktayken Boşluk aramaya yazılır, uygun seçim olsa da Hızlı Bakış açılmaz.
            QuickLookKeys.install()
            defer { QuickLookKeys.uninstall() }
            guard installMenu(model: model, settings: settings)?.isEnabled == true else { return fail(40, "menu disabled with a finished selection") }
            guard let search = window.toolbar?.items.compactMap({ ($0 as? NSSearchToolbarItem)?.searchField }).first else {
                return fail(41, "no search field in the toolbar")
            }
            guard window.makeFirstResponder(search), window.firstResponder is NSText else { return fail(41, "search field not focused") }
            NSApplication.shared.sendEvent(space(window))
            WindowLayoutHarness.settle(window)
            guard model.transferPreviewURL == nil, search.stringValue == " " || search.currentEditor()?.string == " " else {
                return fail(42, "search: preview \(String(describing: model.transferPreviewURL)) text '\(search.stringValue)'")
            }
            return 0
        }
    }

    /// Her satırın sürükleme yazıcısı: uygunsa yalnızca kendi öğesinin dosya bağlantısı; dışarıya yalnızca kopyalama.
    static func checkDrag(_ window: NSWindow, model: AppModel, fixture: QuickLookFixture, manual: Bool) -> Int32? {
        guard let table = WindowLayoutHarness.transferTable(in: window) as? NSOutlineView,
              let source = table.dataSource, table.numberOfRows == model.visibleTransfers.count else {
            return fail(30, "no transfer outline view")
        }
        for (row, transfer) in model.visibleTransfers.enumerated() {
            let writer = source.outlineView?(table, pasteboardWriterForItem: table.item(atRow: row) as Any)
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("DescarcatorQuickLook-\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            if let writer { pasteboard.writeObjects([writer]) }
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            let expected = fixture.items[transfer.id].map { [$0] } ?? []
            guard urls.map(\.standardizedFileURL) == expected else {
                return fail(31, "row \(row) \(transfer.name) (manual \(manual)): \(urls) expected \(expected)")
            }
            // Elle sıralamada her satır listede taşınabilir kalır.
            if manual, writer == nil { return fail(32, "row \(row) lost reordering") }
        }
        let session = NSDraggingSession()
        let outside = table.draggingSession(session, sourceOperationMaskFor: .outsideApplication)
        guard outside == .copy else { return fail(33, "outside operations \(outside.rawValue), expected copy only") }
        return nil
    }

    static func checkContextMenu(_ window: NSWindow, model: AppModel, settings: AppSettings, fixture: QuickLookFixture, width: Int) -> Int32? {
        guard let table = WindowLayoutHarness.transferTable(in: window) else { return fail(20, "no transfer table") }
        for (row, transfer) in model.visibleTransfers.enumerated() {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                  let menu = table.menu(for: event) else { return fail(21, "no menu for row \(row) at \(width)") }
            menu.update()
            let titles = menu.items.map(\.title)
            guard let quickLook = titles.firstIndex(of: settings.t(.menuQuickLook)),
                  titles.indices.contains(quickLook + 1), titles[quickLook + 1] == settings.t(.menuReveal) else {
                return fail(22, "row \(row) menu at \(width): \(titles)")
            }
            // Seçili satırda seçim (biten aria2 indirmesi), öbürlerinde satırın kendisi.
            let ids: Set<TransferID> = model.selection.contains(transfer.id) ? model.selection : [transfer.id]
            let eligible = model.transfers.contains { ids.contains($0.id) && TransferItems.isFinishedDownload($0) }
            guard menu.items[quickLook].isEnabled == eligible else {
                return fail(23, "row \(row) \(transfer.name): Quick Look enabled \(menu.items[quickLook].isEnabled), expected \(eligible)")
            }
            guard menu.items[quickLook].image != nil, menu.size.width < 480 else {
                return fail(24, "row \(row) menu size \(menu.size), image \(menu.items[quickLook].image != nil)")
            }
        }
        _ = fixture
        return nil
    }
}
