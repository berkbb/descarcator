// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 97: Finder'dan, Kestirmeler'den ve kenar çubuğundan yükleme, paketteki gerçek rclone ve geçici klasörlere gösteren bir
/// `alias` bağlantısıyla. Sıralı `TransferActionsAppTests` içinde çalışır (Kestirmeler ve Finder hizmeti testleri gibi).
extension TransferActionsAppTests {
    /// Geçici bir sunucu klasörü ve ona gösteren "sunucu" bağlantısı.
    static func uploadServer(_ fixture: Fixture, files: [String: String] = [:]) async throws -> URL {
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Gelen"), withIntermediateDirectories: true)
        for (path, text) in files {
            let url = server.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let client = try #require(await fixture.model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await fixture.model.refreshRemotes()
        #expect(fixture.model.remotes.map(\.name) == ["sunucu"])
        return server
    }

    /// Yüklenecek yerel öğeler: bir dosya, içinde dosya olan bir klasör ve dosyaya sembolik bağ.
    static func uploadItems(_ fixture: Fixture) throws -> (file: URL, folder: URL, link: URL) {
        let local = fixture.root.appendingPathComponent("yerel", isDirectory: true)
        let folder = local.appendingPathComponent("Klasör", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = local.appendingPathComponent("veri.bin")
        try shortcutPayload.write(to: file)
        try Data("iç dosya".utf8).write(to: folder.appendingPathComponent("iç.txt"))
        let link = local.appendingPathComponent("bag.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        return (file, folder, link)
    }

    /// Finder hizmeti "Descarcator ile Yükle" yalnızca sayfayı açar (sembolik bağ ve olmayan öğe alınmaz, hiçbir şey yüklenmez);
    /// sayfanın Buraya Yükle'si öğeleri `requestUpload` ile seçilen klasöre bayt bayt yükler. Kenar çubuğundaki bağlantıya
    /// bırakılan dosya bağlantının açık klasörüne gider ve aynı adlı öğe varsa sorulur (varsayılan "ikisini de tut").
    @Test func uploadServiceAndSidebarDropGoThroughRequestUpload() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        await model.launch()
        let server = try await Self.uploadServer(fixture)
        let (file, folder, link) = try Self.uploadItems(fixture)

        let provider = FinderServiceProvider(model: { model })
        #expect(provider.responds(to: NSSelectorFromString("\(FinderServiceProvider.uploadMessage):userData:error:")))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.babadogantech.descarcator.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([link, fixture.root.appendingPathComponent("yok.bin")] as [NSURL]))
        var error: NSString?
        provider.uploadFiles(pasteboard, userData: nil, error: &error)
        #expect(error as String? == settings.t(.serviceNoUploadItems))
        #expect(model.uploadTargetRequest == nil)

        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([file, folder, link, file] as [NSURL]))
        error = nil
        provider.uploadFiles(pasteboard, userData: nil, error: &error)
        #expect(error == nil)
        let request = try #require(model.uploadTargetRequest)
        #expect(request.items.map(\.lastPathComponent) == ["veri.bin", "Klasör"] && request.remote == "sunucu" && request.folder == "")
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.transfers.isEmpty && model.mainBrowser.browser == nil, "Buraya Yükle'ye basılmadan hiçbir şey yüklenmez")

        // Sayfanın Buraya Yükle'si: "Gelen" klasörü seçildi.
        model.uploadTargetRequest = nil
        #expect(await model.uploadFromOtherApp(request.items, toRemote: "sunucu", folder: "Gelen") == .started(2))
        #expect(model.sidebarSelection == .remote("sunucu") && model.mainBrowser.browser?.path == "Gelen")
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 2 })
        #expect(try Data(contentsOf: server.appendingPathComponent("Gelen/veri.bin")) == Self.shortcutPayload)
        #expect(try String(contentsOf: server.appendingPathComponent("Gelen/Klasör/iç.txt"), encoding: .utf8) == "iç dosya")

        // Kenar çubuğuna bırakma: tarayıcı bu bağlantıda "Gelen"de; aynı adlı dosya sorulur, üzerine yazılmaz.
        #expect(model.uploadDropped([link], onConnection: "sunucu") == nil)
        #expect(model.uploadDropped([file], onConnection: "olmayan") == nil)
        let drop = try #require(model.uploadDropped([file], onConnection: "sunucu"))
        #expect(await drop.value == .asking)
        let question = try #require(model.mainBrowser.sameNameRequest)
        #expect(question.direction == .upload && question.conflicts == ["veri.bin"] && question.folder == "Gelen")
        model.resolveSameName(question, choice: .keepBoth)
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 3 })
        #expect(try Data(contentsOf: server.appendingPathComponent("Gelen/veri 2.bin")) == Self.shortcutPayload)
        #expect(try Data(contentsOf: server.appendingPathComponent("Gelen/veri.bin")) == Self.shortcutPayload)

        // Eşitleme çiftine bırakma: çiftin sunucudaki klasörüne ("Eş") yüklenir; olmayan çifte bırakılanlar alınmaz.
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Eş"), withIntermediateDirectories: true)
        let pair = SyncPair(localPath: fixture.root.appendingPathComponent("yerel").path, remote: "sunucu", remotePath: "Eş", mode: .upload)
        model.syncPairs = [pair]
        #expect(model.uploadDropped([file], onSyncPair: UUID()) == nil)
        #expect(model.uploadDropped([link], onSyncPair: pair.id) == nil)
        let pairDrop = try #require(model.uploadDropped([file], onSyncPair: pair.id))
        #expect(await pairDrop.value == .started(1))
        #expect(model.mainBrowser.browser?.path == "Eş")
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 4 })
        #expect(try Data(contentsOf: server.appendingPathComponent("Eş/veri.bin")) == Self.shortcutPayload)
    }

    /// Dosyaları Yükle: dosyaları ve klasörü verilen bağlantının klasörüne bayt bayt yükler (bağlantı adı büyük küçük harf
    /// ayrımsız tek bir bağlantıya uyar); aynı adlı öğe varsa üzerine yazmaz, ana penceredeki sayfa sorar; bağlantı yoksa
    /// "Descarcator ile Yükle" sayfası açılır; dosya yoksa ya da klasör açılamazsa hata söylenir.
    @Test func uploadFilesShortcutUploadsAndAsksOnSameName() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        ShortcutActions.modelOverride = model
        defer { ShortcutActions.modelOverride = nil }
        // Korunan klasör denetimi (`requestUpload`): sahte ev klasörünün `.ssh`indeki anahtar yüklenmez, baştan söylenir.
        let home = fixture.root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        let key = home.appendingPathComponent(".ssh/id_test")
        try Data("gizli".utf8).write(to: key)
        model.sandboxHome = home
        await model.launch()
        let server = try await Self.uploadServer(fixture, files: ["Belgeler/rapor.txt": "eski"])
        let (file, folder, link) = try Self.uploadItems(fixture)

        // Madde 490: diskte yolu olmayan dosya önce karantinaya alınmış geçici bir dosyaya yazılır (adı yol taşıyamaz).
        let probe = try #require(model.stageShortcutFile(Data("deneme".utf8), name: "../iç/a:b.txt"))
        #expect(probe.lastPathComponent == ".._iç_a_b.txt" && probe.path.hasPrefix(model.shortcutFilesDirectory.path + "/"))
        #expect(getxattr(probe.path, DownloadQuarantine.attributeName, nil, 0, 0, XATTR_NOFOLLOW) > 0, "quarantined")
        #expect((try FileManager.default.attributesOfItem(atPath: probe.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        model.releaseShortcutFiles([probe], waitsForUser: false)
        #expect(!FileManager.default.fileExists(atPath: probe.deletingLastPathComponent().path), "nothing started: removed at once")

        let intent = UploadFilesIntent()
        intent.files = [IntentFile(fileURL: file), IntentFile(fileURL: folder), IntentFile(fileURL: link), IntentFile(fileURL: key),
                        IntentFile(data: Data("yalnızca içerik".utf8), filename: "notlar.txt")]
        intent.connection = " SUNUCU "
        intent.folder = "Belgeler"
        _ = try await intent.perform()
        let alert = try #require(model.alertQueue.first { $0.title == settings.t(.uploadProtectedTitle) })
        #expect(alert.message.contains("id_test"))
        #expect(await waitUntil(model) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 3 })
        #expect(try Data(contentsOf: server.appendingPathComponent("Belgeler/veri.bin")) == Self.shortcutPayload)
        #expect(try String(contentsOf: server.appendingPathComponent("Belgeler/notlar.txt"), encoding: .utf8) == "yalnızca içerik")
        // Yüklemesi biten geçici kopya silinir.
        let staged = { (try? FileManager.default.contentsOfDirectory(atPath: model.shortcutFilesDirectory.path)) ?? [] }
        #expect(await waitUntil(model) { staged().isEmpty }, "\(staged())")
        #expect(try String(contentsOf: server.appendingPathComponent("Belgeler/Klasör/iç.txt"), encoding: .utf8) == "iç dosya")
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler/bag.bin").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Belgeler/id_test").path))

        // Aynı adlı öğe: sorulur, sunucudaki dosya olduğu gibi kalır.
        let report = fixture.root.appendingPathComponent("yerel/rapor.txt")
        try Data("yeni".utf8).write(to: report)
        let asked = try await ShortcutActions.uploadFiles([report], connection: "sunucu", folder: "Belgeler", model: model)
        #expect(asked == settings.t(.intentUploadAsking))
        let question = try #require(model.mainBrowser.sameNameRequest)
        #expect(question.conflicts == ["rapor.txt"] && question.folder == "Belgeler")
        #expect(model.transfers.filter { $0.direction == .upload }.count == 3)
        #expect(try String(contentsOf: server.appendingPathComponent("Belgeler/rapor.txt"), encoding: .utf8) == "eski")
        model.mainBrowser.sameNameRequest = nil

        // Madde 487: soruyu ya da "Descarcator ile Yükle" sayfasını bekleyen kopya, sayfa iptal edilince hemen silinir.
        let content = ShortcutFile.data(Data("içerik".utf8), name: "rapor.txt")
        let waiting = try await ShortcutActions.uploadFiles([content], connection: "sunucu", folder: "Belgeler", model: model)
        #expect(waiting == settings.t(.intentUploadAsking) && staged().count == 1)
        model.cancelSameName(try #require(model.mainBrowser.sameNameRequest))
        #expect(model.mainBrowser.sameNameRequest == nil && staged().isEmpty, "\(staged())")
        _ = try await ShortcutActions.uploadFiles([content], connection: "başka", folder: nil, model: model)
        #expect(model.uploadTargetRequest != nil && staged().count == 1)
        model.cancelUploadTarget()
        #expect(model.uploadTargetRequest == nil && staged().isEmpty, "\(staged())")
        #expect(try String(contentsOf: server.appendingPathComponent("Belgeler/rapor.txt"), encoding: .utf8) == "eski")

        // Bağlantı verilmedi ya da bulunamadı: sayfa sorar.
        for connection in [nil, "başka"] as [String?] {
            model.uploadTargetRequest = nil
            let choose = try await ShortcutActions.uploadFiles([report], connection: connection, folder: nil, model: model)
            #expect(choose == settings.t(.intentUploadChoose))
            #expect(model.uploadTargetRequest?.items.map(\.path) == [report.path] && model.uploadTargetRequest?.remote == "sunucu")
        }
        model.uploadTargetRequest = nil

        // Hatalar: dosya yok (yalnızca sembolik bağ), klasör açılamıyor.
        intent.files = [IntentFile(fileURL: link)]
        #expect(await Self.intentFailure { _ = try await intent.perform() } == settings.t(.intentErrorNoFiles))
        intent.files = [IntentFile(fileURL: report)]
        intent.folder = "olmayan/klasör"
        let failure = await Self.intentFailure { _ = try await intent.perform() }
        #expect(failure?.hasPrefix(settings.t(.intentErrorUploadFolder, "")) == true, "\(failure ?? "")")
        #expect(model.transfers.filter { $0.direction == .upload }.count == 3)
        // Klasör açılamadı: yalnızca içeriği verilen dosyanın kopyası hemen silinir.
        intent.files = [IntentFile(data: Data("x".utf8), filename: "y.txt")]
        #expect(await Self.intentFailure { _ = try await intent.perform() } != nil)
        #expect(staged().isEmpty, "\(staged())")
    }
}

/// "Descarcator ile Yükle" sayfası (madde 97): uzun bağlantı, klasör ve öğe adlarıyla, bağlantı yokken de, üç dilde ve küçük
/// ekran yüksekliklerinde sabit genişliğinde kalır ve ekrana sığar. Her dil tek alt süreçte.
@Suite struct UploadTargetLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func uploadTargetSheetLaysOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runUploadTarget(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 40 sayfa sabit genişliğini aştı, boş ya da ekrandan yüksek.
    static func runUploadTarget(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let remote = RemoteConnection(name: "a server connection with a rather long name for uploads", type: "sftp")
            let folders = (0..<40).map { index in
                RemoteEntry(path: "public_html/wp-content/uploads/a folder with a long name that keeps going \(index)",
                            name: "a folder with a long name that keeps going \(index)", size: nil, modified: nil, isDirectory: true)
            }
            let items = (0..<12).map { URL(fileURLWithPath: "/Users/someone/Documents/A long document name for the upload \($0).pdf") }
            // Madde 103: öğelerden biri gerçek bir klasörse sembolik bağ seçeneği de gösterilir.
            let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            // "folded": önizleme listesi yok, sayfa klasörleri Klasörleri Göster'e basılana kadar listelemez (hiçbir sunucuya
            // bağlanmaz); yol satırı ve düğme sabit genişlikte kalır.
            let cases: [(name: String, connections: [RemoteConnection], files: [URL], preview: [RemoteEntry]?)] = [
                ("many", [remote], items, folders), ("one", [remote], [items[0]], folders), ("none", [], items, folders),
                ("folded", [remote], items, nil), ("folder", [remote], [folder] + items, folders),
            ]
            for (name, connections, files, preview) in cases {
                model.remotesForPreview(connections)
                let request = UploadTargetRequest(items: files, remote: connections.first?.name,
                                                  folder: "public_html/wp-content/uploads/2026/a very long folder name on the server",
                                                  preview: preview)
                for screenHeight in [560, 760] as [CGFloat] {
                    let controller = NSHostingController(rootView: UploadTargetSheet(request: request).environment(model).environment(settings)
                        .environment(\.sheetScreenHeight, screenHeight))
                    let window = OffscreenWindow(contentViewController: controller)
                    window.styleMask = [.titled, .closable]
                    window.isReleasedWhenClosed = false
                    window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
                    window.orderFrontRegardless()
                    window.setContentSize(controller.view.fittingSize)
                    settle(window)
                    let label = "\(language)-upload-target-\(name)-\(Int(screenHeight))"
                    snapshot(window, name: label)
                    let size = controller.view.fittingSize
                    window.close()
                    guard size.width <= UploadTargetSheet.width + 1, size.height > 150, size.height <= screenHeight else {
                        FileHandle.standardError.write(Data("\(label): \(Int(size.width))x\(Int(size.height))\n".utf8))
                        return 40
                    }
                }
            }
            return 0
        }
    }
}
