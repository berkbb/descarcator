// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 8 ve 96, motorsuz: Hizmetler menüsünün "Bağlantıları Descarcator ile İndir" işleyicisi (testin kendi adlı panosuyla;
/// genel panoya hiç dokunulmaz) ve tarayıcı eklentisinin `descarcator:` adresleri yalnızca Bağlantı Ekle sayfasını doldurur,
/// açık sayfaya ekler, açılışı bekler; tarayıcı eklentisinin klasörü geçici destek klasörüne kopyalanır ve yenilenir; sistemin
/// hizmet listesi yalnızca gerçek pakette yenilenir. Hiçbir aktarım eklenmez, hiçbir pencere ya da uygulama öne getirilmez.
@Suite @MainActor struct IncomingLinksModelTests {
    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let store: TestDefaults
        var defaults: UserDefaults { store.defaults }
        let root: URL
        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    final class Calls {
        var activations = 0
        var windows = 0
        var revealed: [URL] = []
    }

    private func makeModel(launched: Bool = true, calls: Calls = Calls()) throws -> Setup {
        let store = try TestDefaults("DescarcatorIncoming")
        let defaults = store.defaults
        let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        // Test süreci kullanıcının uygulamasının önüne geçmez, Finder açılmaz: yalnızca sayılır.
        model.activateApp = { calls.activations += 1 }
        model.registerWindowOpener { calls.windows += 1 }
        model.revealInFinder = { calls.revealed.append($0) }
        if launched { model.markLaunchedForPreview() }
        _ = NSApplication.shared
        return Setup(model: model, settings: settings, store: store, root: root)
    }

    private static func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.babadogantech.descarcator.tests.\(UUID().uuidString)"))
    }

    /// Düz metin, RTF'nin bağlantı öznitelikleri ve HTML'nin adresleri sayfayı doldurur; ikinci çağrı aynı sayfaya ekler
    /// (yazılan satır kalır, yinelenenler atlanır), alınmayanları sayar; bağlantısız pano bir hata iletisi döndürür. Hiçbir
    /// aktarım eklenmez.
    @Test func servicesMenuFillsTheAddLinksSheetAndAppendsToIt() throws {
        let calls = Calls()
        let setup = try makeModel(calls: calls)
        defer { setup.cleanUp() }
        let model = setup.model
        let provider = FinderServiceProvider(model: { model })
        #expect(provider.responds(to: NSSelectorFromString("\(FinderServiceProvider.linksMessage):userData:error:")))
        let pasteboard = Self.privatePasteboard()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.setString("Get https://example.com/a.iso and ftp://ftp.example.org/b.tar.gz (or magnet:?xt=urn:btih:\(String(repeating: "ab", count: 20))).",
                             forType: .string)
        var error: NSString?
        provider.downloadLinks(pasteboard, userData: nil, error: &error)
        #expect(error == nil)
        let request = try #require(model.addLinksRequest)
        let magnet = "magnet:?xt=urn:btih:\(String(repeating: "ab", count: 20))"
        #expect(request.text == "https://example.com/a.iso\nftp://ftp.example.org/b.tar.gz\n\(magnet)")
        #expect(request.draft.receivedFromOtherApp && request.draft.leftOut == 0)
        #expect(request.directory == setup.settings.downloadDirectory && request.followsRules && request.label == nil)
        #expect(calls.activations == 1 && calls.windows == 1, "ana pencere açılır")
        #expect(model.transfers.isEmpty && model.records.isEmpty, "hiçbir şey eklenmez")

        // Kullanıcı bir satır yazdı; seçilen bağlantı metni ("Buradan indirin") adresini yalnızca RTF'de ve HTML'de taşır.
        request.draft.text += "\nhttps://typed.example/c.dmg"
        let rich = NSMutableAttributedString(string: "Buradan indirin ya da aynadan; betik")
        rich.addAttribute(.link, value: try #require(URL(string: "https://example.com/indir.zip")), range: NSRange(location: 0, length: 15))
        rich.addAttribute(.link, value: try #require(URL(string: "https://EXAMPLE.com/a.iso")), range: NSRange(location: 22, length: 7))
        rich.addAttribute(.link, value: "javascript:alert(1)", range: NSRange(location: 31, length: 5))
        let rtf = try #require(rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        let item = NSPasteboardItem()
        item.setData(rtf, forType: .rtf)
        item.setString("<p><a href=\"https://mirror.example.org/indir.zip\">ayna</a> <a href=\"data:text/html,x\">x</a></p>", forType: .html)
        item.setString(rich.string, forType: .string)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))
        #expect(provider.handleLinks(pasteboard) == nil)
        let appended = try #require(model.addLinksRequest)
        #expect(appended.id == request.id, "aynı sayfa: yeniden açılmaz")
        #expect(appended.text == "https://example.com/a.iso\nftp://ftp.example.org/b.tar.gz\n\(magnet)\nhttps://typed.example/c.dmg\n"
            + "https://example.com/indir.zip\nhttps://mirror.example.org/indir.zip")
        #expect(appended.draft.leftOut == 2, "betik ve veri adresleri")

        // Bağlantısız pano (Finder'dan bir dosya, yalnızca betik): hata iletisi, sayfa değişmez.
        for write in [{ pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/örnek.torrent") as NSURL]) },
                      { pasteboard.setString("javascript:alert(1) file:///etc/passwd /Users/me/a.torrent", forType: .string) }] {
            pasteboard.clearContents()
            #expect(write())
            error = nil
            provider.downloadLinks(pasteboard, userData: nil, error: &error)
            #expect(error as String? == setup.settings.t(.serviceNoLinks))
        }
        #expect(model.addLinksRequest?.text == appended.text && model.addLinksRequest?.id == request.id)
        #expect(model.transfers.isEmpty && model.records.isEmpty)
    }

    /// Tarayıcının adresleri aynı sayfayı doldurur; art arda gelen yirmi adres tek sayfada birleşir; geçersiz ya da
    /// bağlantısı alınmayan adres yalnızca kısa bir bildirim gösterir ve hiçbir zaman sayfaya metin olarak düşmez.
    @Test func browserAddressesFillTheSameSheetAndCoalesce() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        func open(_ links: [String]) throws {
            model.open([try #require(URL(string: BrowserLinkRequest.address(for: links)))])
        }
        try open(["https://example.com/a.iso", "javascript:alert(1)", "https://user:pw@example.com/b"])
        let request = try #require(model.addLinksRequest)
        #expect(request.text == "https://example.com/a.iso" && request.draft.leftOut == 2 && request.draft.receivedFromOtherApp)
        for index in 0..<20 { try open(["https://example.com/\(index % 4).bin", "https://Example.com/a.iso"]) }
        #expect(model.addLinksRequest?.id == request.id)
        #expect(model.addLinksRequest?.text == (["https://example.com/a.iso"] + (0..<4).map { "https://example.com/\($0).bin" }).joined(separator: "\n"))
        #expect(model.addLinksRequest?.draft.leftOut == 2)

        let before = request.text
        for address in ["descarcator://remove?url=https%3A%2F%2Fx.example%2F", "descarcator://add?url=javascript%3Aalert(1)",
                        "descarcator://add?url=https%3A%2F%2Fx.example%2F&start=1", "descarcator://add"] {
            model.toast = nil
            model.open([try #require(URL(string: address))])
            #expect(model.toast?.message == setup.settings.t(.toastBrowserLinksRefused), "\(address)")
        }
        #expect(model.addLinksRequest?.text == before && !before.contains("descarcator"))
        #expect(model.transfers.isEmpty && model.records.isEmpty)
    }

    /// Madde 140: Descarcator'ı adıyla seçen bir uygulamanın (`open -a Descarcator https://…`) açtırdığı http, https ve ftp
    /// adresleri, uzak .torrent ve .metalink adresleri dahil, `application(_:open:)`'ın kendisinden (testin modeliyle kurulan
    /// uygulama temsilcisi) yalnızca Bağlantı Ekle sayfasını doldurur, `IncomingLinks`'ten geçer ve açık sayfaya eklenir;
    /// hiçbiri alınmazsa yalnızca kısa bir bildirim görünür. Aynı yoldan gelen magnet bağlantısı ve yerel .torrent dosyası
    /// eskisi gibi ekleme penceresine gider (ayar açık). Hiçbir aktarım eklenmez.
    @Test func addressesOpenedByNameOnlyFillTheAddLinksSheet() throws {
        let calls = Calls()
        let setup = try makeModel(calls: calls)
        defer { setup.cleanUp() }
        let model = setup.model
        let delegate = AppDelegate()
        delegate.currentModel = { model }
        delegate.currentSettings = { setup.settings }
        func open(_ urls: [URL]) { delegate.application(NSApplication.shared, open: urls) }
        func addresses(_ texts: [String]) throws -> [URL] { try texts.map { try #require(URL(string: $0)) } }

        try open(addresses(["https://example.com/a.iso", "ftp://ftp.example.org/b.tar.gz", "https://example.com/c.torrent",
                            "http://example.com/d.metalink", "https://user:pw@example.com/e.bin", "sftp://example.com/f.bin"]))
        let request = try #require(model.addLinksRequest)
        #expect(request.text == "https://example.com/a.iso\nftp://ftp.example.org/b.tar.gz\nhttps://example.com/c.torrent\nhttp://example.com/d.metalink")
        #expect(request.draft.receivedFromOtherApp && request.draft.leftOut == 2, "kullanıcı adlı ve sftp adresleri alınmaz")
        #expect(request.directory == setup.settings.downloadDirectory && request.followsRules && request.label == nil)
        #expect(calls.activations == 1 && calls.windows == 1, "ana pencere açılır")
        #expect(model.transfers.isEmpty && model.records.isEmpty && model.addTorrentRequest == nil, "hiçbir şey eklenmez")

        // Sayfa açıkken: yazılan satır kalır, yinelenen atlanır, aynı sayfa (yeniden açılmaz).
        request.draft.text += "\nhttps://typed.example/g.dmg"
        try open(addresses(["https://EXAMPLE.com/a.iso", "https://example.org/h.zip"]))
        #expect(model.addLinksRequest?.id == request.id)
        let filled = "https://example.com/a.iso\nftp://ftp.example.org/b.tar.gz\nhttps://example.com/c.torrent\nhttp://example.com/d.metalink\n"
            + "https://typed.example/g.dmg\nhttps://example.org/h.zip"
        #expect(model.addLinksRequest?.text == filled)

        // Hiçbiri alınmaz: yalnızca bildirim; sayfa değişmez, adres metin olarak düşmez.
        model.toast = nil
        try open(addresses(["https://user@example.net/i.bin", "sftp://example.net/j.bin", "javascript:alert(1)"]))
        #expect(model.toast?.message == setup.settings.t(.toastOpenedLinksRefused))
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == filled)
        #expect(model.transfers.isEmpty && model.records.isEmpty && model.addTorrentRequest == nil)

        // Magnet ve Finder'dan açılan .torrent eskisi gibi: ekleme penceresi (ayar açık); Bağlantı Ekle sayfası değişmez.
        #expect(setup.settings.showAddTorrentWindow)
        let torrent = setup.root.appendingPathComponent("yerel.torrent")
        try makeTorrent(name: "yerel.bin", data: Data(repeating: 5, count: 40_000)).write(to: torrent)
        let magnet = try #require(URL(string: "magnet:?xt=urn:btih:\(String(repeating: "cd", count: 20))&dn=Film"))
        open([magnet, torrent])
        #expect(model.addTorrentRequest?.items.map(\.displayName) == ["Film", "yerel.bin"])
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == filled)
        #expect(model.transfers.isEmpty && model.records.isEmpty)
        #expect(!AppModel.fillsAddLinksWhenOpened(magnet) && !AppModel.fillsAddLinksWhenOpened(torrent))
        #expect(!AppModel.fillsAddLinksWhenOpened(try #require(URL(string: BrowserLinkRequest.address(for: ["https://example.com/a.iso"])))))
    }

    /// Madde 147: `xt`'siz bir magnet bağlantısı (`magnet:?dn=ad`; tarayıcı onu magnet işleyicisi olarak Descarcator'a verir)
    /// `application(_:open:)`'ın kendisinden (testin modeliyle kurulan uygulama temsilcisi) geldiğinde açık Bağlantı Ekle
    /// sayfasının yerine geçmez: diğer adresler gibi `IncomingLinks`'ten geçer, alınmaz ve sayılır; tek başınaysa yalnızca kısa
    /// bir bildirim görünür (sayfa yoksa da açılmaz). Geçerli magnet eskisi gibi ekleme penceresine gider (ayar açık). Pencereye
    /// bırakılan desteklenmeyen bir adres açık sayfaya eklenir; sayfa yoksa eskisi gibi kendi sayfasını açar.
    @Test func anInvalidMagnetNeverReplacesTheAddLinksSheet() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let delegate = AppDelegate()
        delegate.currentModel = { model }
        delegate.currentSettings = { setup.settings }
        func open(_ texts: [String]) throws {
            delegate.application(NSApplication.shared, open: try texts.map { try #require(URL(string: $0)) })
        }
        let refused = setup.settings.t(.toastOpenedLinksRefused)

        // Sayfa yokken: yalnızca bildirim; sayfa açılmaz, adres metin olarak düşmez.
        try open(["magnet:?dn=sadece-ad"])
        #expect(model.toast?.message == refused)
        #expect(model.addLinksRequest == nil && model.addTorrentRequest == nil)

        // Alınan bir bağlantı ve yazılan bir satırla açık sayfa kalır; magnet alınmaz, yalnızca bildirim.
        model.toast = nil
        try open(["https://example.com/a.iso"])
        let request = try #require(model.addLinksRequest)
        request.draft.text += "\nhttps://typed.example/b.dmg"
        let typed = request.text
        try open(["magnet:?dn=sadece-ad"])
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == typed)
        #expect(model.toast?.message == refused && request.draft.leftOut == 0)

        // Başka bir bağlantıyla birlikte: o eklenir, magnet alınmayan olarak sayılır.
        model.toast = nil
        try open(["magnet:?dn=yine-ad", "https://example.org/c.zip"])
        let filled = typed + "\nhttps://example.org/c.zip"
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == filled)
        #expect(request.draft.leftOut == 1 && model.toast == nil)

        // Geçerli magnet eskisi gibi: ekleme penceresi (ayar açık); Bağlantı Ekle sayfası değişmez.
        #expect(setup.settings.showAddTorrentWindow)
        let valid = "magnet:?xt=urn:btih:\(String(repeating: "ab", count: 20))&dn=Film"
        try open([valid])
        #expect(model.addTorrentRequest?.items.map(\.displayName) == ["Film"])
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == filled)
        #expect(AppModel.fillsAddLinksWhenOpened(try #require(URL(string: "magnet:?dn=sadece-ad"))))
        #expect(!AppModel.fillsAddLinksWhenOpened(try #require(URL(string: valid))))

        // Pencereye bırakılan desteklenmeyen adres (kullanıcının kendi eylemi): açık sayfaya eklenir, yerine geçmez.
        let dropped = try #require(URL(string: "sftp://example.net/d.bin"))
        model.handleDrop([dropped])
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == filled + "\nsftp://example.net/d.bin")
        // Sayfa yokken eskisi gibi kendi sayfasını açar: kullanıcı neyin anlaşılmadığını görür.
        model.addLinksRequest = nil
        model.handleDrop([dropped])
        #expect(model.addLinksRequest?.text == "sftp://example.net/d.bin" && model.addLinksRequest?.id != request.id)
        #expect(model.transfers.isEmpty && model.records.isEmpty, "hiçbir şey eklenmez")
    }

    /// Madde 250: Bağlantı Ekle komutu (menü, kısayol, araç çubuğu, menü çubuğu menüsü) ve pencereye yapıştırılan metin
    /// (`beginAddLinks`) açık sayfanın yerine geçmez. Metinsiz komut sayfayı olduğu gibi bırakır ve panoya bakmaz; yapıştırılan
    /// metnin satırları yazılanın sonuna eklenir (yinelenen, boş satır ve yorum atlanır; sınırı aşanlar alınmayan olarak sayılır).
    /// Sayfa yokken eskisi gibi: komut boş bir sayfa açar, yapıştırılan metin kendi sayfasını açar. Pano testin kendi metnidir.
    @Test func theAddLinksCommandAndAPasteNeverReplaceAnOpenSheet() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        var pasteboard = ""
        var pasteboardReads = 0
        model.pasteboardText = {
            pasteboardReads += 1
            return pasteboard
        }

        // Sayfa yokken: komut boş bir sayfa açar; yapıştırılan metin bağlantılarıyla kendi sayfasını açar.
        model.beginAddLinks()
        let empty = try #require(model.addLinksRequest)
        #expect(empty.text.isEmpty && pasteboardReads == 1)
        model.addLinksRequest = nil
        model.beginAddLinks("https://example.com/p.iso")
        #expect(model.addLinksRequest?.text == "https://example.com/p.iso" && model.addLinksRequest?.id != empty.id)

        // Alınan bir bağlantı ve yazılan bir satırla açık sayfa: komut onu olduğu gibi bırakır, panodaki bağlantı okunmaz.
        model.addLinksRequest = nil
        model.receiveLinks(IncomingLinks.Batch(links: ["https://example.com/a.iso"], refused: 1), from: .servicesMenu)
        let request = try #require(model.addLinksRequest)
        request.draft.text += "\nhttps://typed.example/b.dmg"
        let typed = request.text
        pasteboard = "https://clipboard.example/c.zip"
        model.beginAddLinks()
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == typed)
        #expect(pasteboardReads == 1 && request.draft.leftOut == 1 && request.draft.receivedFromOtherApp)

        // Yapıştırılan metin yazılanın sonuna eklenir; desteklenmeyen satır sayfada görünür (sayfa yokken olduğu gibi).
        model.beginAddLinks("  https://EXAMPLE.com/a.iso\n\n# yorum\nhttps://example.org/d.zip\nsftp://example.net/e.bin\n")
        let pasted = typed + "\nhttps://example.org/d.zip\nsftp://example.net/e.bin"
        #expect(model.addLinksRequest?.id == request.id && model.addLinksRequest?.text == pasted)
        #expect(request.draft.leftOut == 1)

        // Sınır: sayfa en çok `LinkClassifier.maxLinks` satır gösterir; sığmayanlar alınmayan bağlantı olarak sayılır.
        let many = (1...LinkClassifier.maxLinks).map { "https://many.example/\($0).bin" }
        model.beginAddLinks(many.joined(separator: "\n"))
        #expect(model.addLinksRequest?.id == request.id && request.text.hasPrefix(pasted + "\n" + many[0]))
        #expect(LinkClassifier.classify(text: request.text).count == LinkClassifier.maxLinks)
        #expect(request.draft.leftOut == 1 + 4, "dört satır sayfada vardı")
        #expect(pasteboardReads == 1 && model.transfers.isEmpty && model.records.isEmpty, "hiçbir şey eklenmez")
    }

    /// Açılış bitmeden gelenler (hizmet uygulamayı başlattığında) bekler ve birleşir; açılışın sonunda tek bir sayfa açılır.
    /// Sayfa kapandıktan sonra gelen yeni bir sayfa açar; çıkış sürerken hiçbir şey açılmaz.
    @Test func linksWaitForTheLaunchAndCoalesce() throws {
        let calls = Calls()
        let setup = try makeModel(launched: false, calls: calls)
        defer { setup.cleanUp() }
        let model = setup.model
        model.receiveLinks(IncomingLinks.Batch(links: ["https://a.example/1"], refused: 1), from: .servicesMenu)
        #expect(model.addLinksRequest == nil && model.pendingIncomingLinks == IncomingLinks.Batch(links: ["https://a.example/1"], refused: 1))
        model.receiveLinks(IncomingLinks.Batch(links: ["https://A.example/1", "https://b.example/2"]), from: .browserExtension)
        model.receiveLinks(IncomingLinks.Batch(), from: .servicesMenu)
        #expect(model.addLinksRequest == nil && model.pendingIncomingLinks?.links == ["https://a.example/1", "https://b.example/2"])
        // Açılışın sonu (`performLaunch`): bekleyenler tek sayfada.
        model.markLaunchedForPreview()
        #expect(model.presentPendingIncomingLinks())
        let request = try #require(model.addLinksRequest)
        #expect(request.text == "https://a.example/1\nhttps://b.example/2" && request.draft.leftOut == 1)
        #expect(model.pendingIncomingLinks == nil && !model.presentPendingIncomingLinks())
        #expect(model.transfers.isEmpty && model.records.isEmpty)
        // Sayfa kapandı (Vazgeç): sonraki geliş yeni bir sayfa açar.
        model.addLinksRequest = nil
        model.receiveLinks(IncomingLinks.Batch(links: ["https://c.example/3"]), from: .servicesMenu)
        #expect(model.addLinksRequest?.text == "https://c.example/3" && model.addLinksRequest?.id != request.id)
        #expect(calls.windows >= 2)
    }

    /// Madde 96: `NSUpdateDynamicServices` yalnızca gerçek pakette çağrılır; test süreci, Hızlı Bakış eklentisi ve kimliksiz
    /// süreçler sistemin hizmet listesine hiç dokunmaz (sahte bir yenileme sayılır).
    @Test func servicesAreRefreshedOnlyInTheRealBundle() {
        var refreshes = 0
        #expect(!DynamicServices.refreshAtLaunch(update: { refreshes += 1 }), "test süreci paket değildir")
        #expect(!DynamicServices.refreshAtLaunch(bundleIdentifier: nil, update: { refreshes += 1 }))
        #expect(!DynamicServices.refreshAtLaunch(bundleIdentifier: AppInfo.bundleIdentifier + ".QuickLook", update: { refreshes += 1 }))
        #expect(refreshes == 0)
        #expect(DynamicServices.refreshAtLaunch(bundleIdentifier: AppInfo.bundleIdentifier, update: { refreshes += 1 }))
        #expect(refreshes == 1)
    }

    /// Ayarlar › Genel › Eklenti Klasörünü Göster: pakette eklenti yoksa söyler; varsa testin destek klasörüne kopyalar ve
    /// Finder'da gösterir; açılış yalnızca var olan eski bir kopyayı yeniler. Durum satırı her dilde sürümü ve klasörü söyler.
    @Test func browserExtensionFolderIsPreparedRevealedAndRefreshed() async throws {
        let calls = Calls()
        let setup = try makeModel(calls: calls)
        defer { setup.cleanUp() }
        let model = setup.model
        model.bundledBrowserExtension = setup.root.appendingPathComponent("yok", isDirectory: true)
        model.showBrowserExtension()
        #expect(model.browserExtensionState == .missing && calls.revealed.isEmpty)

        let bundled = setup.root.appendingPathComponent("App/Contents/Resources/BrowserExtension/Chromium", isDirectory: true)
        #expect(try await Self.stage(to: bundled, version: "1.0.0") == 0)
        model.bundledBrowserExtension = bundled
        model.refreshBrowserExtensionIfStale()
        #expect(model.browserExtensionState == .missing, "kopya yokken açılış hiçbir şey yazmaz")
        #expect(!FileManager.default.fileExists(atPath: model.browserExtensionFolder.path))
        model.showBrowserExtension()
        #expect(model.browserExtensionState == .ready(.copied(version: "1.0.0")))
        #expect(calls.revealed == [model.browserExtensionFolder] && BrowserExtension.isComplete(model.browserExtensionFolder))
        #expect(model.browserExtensionFolder.path.hasPrefix(setup.root.path), "testin destek klasöründe")
        model.showBrowserExtension()
        #expect(model.browserExtensionState == .ready(.upToDate(version: "1.0.0")) && calls.revealed.count == 2)

        #expect(try await Self.stage(to: bundled, version: "1.2.0") == 0)
        model.refreshBrowserExtensionIfStale()
        #expect(model.browserExtensionState == .ready(.updated(from: "1.0.0", to: "1.2.0")))
        #expect(BrowserExtension.version(at: model.browserExtensionFolder) == "1.2.0" && calls.revealed.count == 2)
        for language in [AppLanguage.tr, .en, .ro] {
            setup.settings.language = language
            let status = try #require(BrowserExtensionSection.status(model.browserExtensionState, folder: model.browserExtensionFolder,
                                                                     settings: setup.settings))
            #expect(status.text.contains("1.2.0") && status.text.contains(model.browserExtensionFolder.path) && !status.isProblem, "\(language)")
        }

        // Firefox eklentisi: kendi klasörü ve kendi durumu; Chrome ve Edge'in klasörüne dokunmaz.
        model.bundledFirefoxExtension = setup.root.appendingPathComponent("yok", isDirectory: true)
        model.showFirefoxExtension()
        #expect(model.firefoxExtensionState == .missing && calls.revealed.count == 2)
        let firefox = setup.root.appendingPathComponent("App/Contents/Resources/BrowserExtension/Firefox", isDirectory: true)
        let manifest = packageRoot.appendingPathComponent("BrowserExtension/Firefox/manifest.json")
        #expect(try await Self.stage(to: firefox, version: "1.2.0", manifest: manifest) == 0)
        model.bundledFirefoxExtension = firefox
        model.refreshBrowserExtensionIfStale()
        #expect(model.firefoxExtensionState == .missing && !FileManager.default.fileExists(atPath: model.firefoxExtensionFolder.path),
                "kopya yokken açılış hiçbir şey yazmaz")
        model.showFirefoxExtension()
        #expect(model.firefoxExtensionState == .ready(.copied(version: "1.2.0")) && calls.revealed.last == model.firefoxExtensionFolder)
        #expect(model.firefoxExtensionFolder.lastPathComponent == BrowserExtension.firefoxInstallFolderName
            && model.firefoxExtensionFolder.path.hasPrefix(setup.root.path))
        let installed = try String(contentsOf: model.firefoxExtensionFolder.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(installed.contains(BrowserExtension.firefoxIdentifier) && installed.contains("\"scripts\": [\"background.js\"]"))
        #expect(model.browserExtensionState == .ready(.updated(from: "1.0.0", to: "1.2.0")), "öbür klasörün durumu değişmez")
        #expect(try await Self.stage(to: firefox, version: "1.3.0", manifest: manifest) == 0)
        model.refreshBrowserExtensionIfStale()
        #expect(model.firefoxExtensionState == .ready(.updated(from: "1.2.0", to: "1.3.0")))
        #expect(BrowserExtension.version(at: model.browserExtensionFolder) == "1.2.0")
    }

    /// `Scripts/stage-browser-extension.sh` (build_app.sh'nin çağırdığı) geçici bir klasöre. Betik bir GCD iş parçacığında
    /// beklenir, ana aktör tutulmaz (madde 496; `AppTestDiskImage.runOffTheMainActor` gibi).
    nonisolated static func stage(to destination: URL, version: String, manifest: URL? = nil) async throws -> Int32 {
        let arguments = [packageRoot.appendingPathComponent("Scripts/stage-browser-extension.sh").path,
                         packageRoot.appendingPathComponent("BrowserExtension/Chromium").path, destination.path, version]
            + (manifest.map { [$0.path] } ?? [])
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/bash")
                    process.arguments = arguments
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus
                })
            }
        }
    }
}

/// Madde 8, paketteki gerçek motorlarla ve testin kendi yerel sunucusuyla (yalnızca 127.0.0.1). Sıralı
/// `TransferActionsAppTests` içinde çalışır (bkz. yansıma 75).
extension TransferActionsAppTests {
    /// Uygulamayı hizmet ve tarayıcı adresi başlatmış gibi: ikisi de açılışı bekler ve açılışın sonunda tek bir Bağlantı Ekle
    /// sayfası açılır. Onaydan önce hiçbir şey eklenmez ya da başlatılmaz ve sunucuya tek bir istek gitmez (sayfa dolu dururken
    /// de); sayfanın kendi ekleme yoluyla onaylanınca iki bağlantı aria2 ile iner ve karantinaya alınır.
    @Test func linksFromOtherAppsWaitForTheLaunchAndAreAddedOnlyWhenConfirmed() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        model.registerWindowOpener {}
        let payload = Data((0..<250_000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) })
        let server = try NamingHTTPServer(files: ["hizmet.bin": payload, "tarayici.bin": payload], redirects: [:], dispositions: [:])
        try await server.start()
        defer { server.stop() }
        try bindAppTransmissionToLoopback(fixture)
        let provider = FinderServiceProvider(model: { model })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.babadogantech.descarcator.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("İndir: \(server.url("files/hizmet.bin"))", forType: .string)

        #expect(!model.launchFinished)
        #expect(provider.handleLinks(pasteboard) == nil)
        model.open([try #require(URL(string: BrowserLinkRequest.address(for: [server.url("files/tarayici.bin")])))])
        #expect(model.addLinksRequest == nil, "motorlar başlamadan sayfa açılmaz")
        await model.launch()
        let request = try #require(model.addLinksRequest)
        #expect(request.text == server.url("files/hizmet.bin") + "\n" + server.url("files/tarayici.bin"))
        #expect(request.draft.receivedFromOtherApp && request.directory == settings.downloadDirectory && request.followsRules)

        // Sayfa dolu dururken: hiçbir şey eklenmez, başlatılmaz, sunucuya gidilmez.
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfers.isEmpty && model.records.isEmpty)
        let client = try #require(await model.aria2.client)
        #expect(try await client.statuses().isEmpty)
        #expect(server.requestCount == 0)

        // Onay: sayfanın Ekle düğmesinin yaptığı gibi.
        let links = LinkClassifier.classify(text: request.text).filter { $0.kind != .unsupported }
        #expect(links.count == 2)
        let failed = await model.add(links, directory: request.directory, labels: request.label.map { [$0] } ?? [],
                                     checksum: nil, followsRules: request.followsRules)
        #expect(failed.isEmpty)
        for name in ["hizmet.bin", "tarayici.bin"] {
            #expect(await waitUntil(model) { model.transfers.first { $0.name == name }?.status == .completed }, "\(name)")
            let file = fixture.downloads.appendingPathComponent(name)
            #expect(try Data(contentsOf: file) == payload)
            // Karantina bitişte arka planda işaretlenir (`quarantineTasks`): tam takımın yükünde "bitti" görüldüğünde henüz
            // yazılmamış olabilir (2026-10-30'da bir kez görüldü); işaretleme beklenir, sonra denetlenir.
            for task in Array(model.quarantineTasks.values) { await task.value }
            #expect(getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "karantina")
        }
        #expect(server.requestCount >= 2)
    }

    /// Madde 140: uygulamayı Descarcator'ı adıyla seçen bir uygulama başlatmış gibi (`open -a Descarcator http://…`), uygulama
    /// temsilcisinin `application(_:open:)` yolundan. Açılış beklenir, adres yalnızca Bağlantı Ekle sayfasını doldurur; sayfa
    /// açıkken gelen https, ftp, uzak .torrent ve .metalink adresleri ona eklenir. Onaydan önce hiçbir şey eklenmez ya da
    /// başlatılmaz ve testin sunucusuna tek bir TCP bağlantısı bile kurulmaz (bütün adresler aynı kapıyı gösterir); sayfanın
    /// ekleme yoluyla onaylanınca indirilir. Pencereye bırakılan bağlantı, aynı yoldan gelen magnet ve yerel .torrent (ekleme
    /// penceresi kapalı) eskisi gibi hemen eklenir.
    @Test func addressesOpenedByNameWaitForTheLaunchAndAreAddedOnlyWhenConfirmed() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        model.registerWindowOpener {}
        let delegate = AppDelegate()
        delegate.currentModel = { model }
        delegate.currentSettings = { settings }
        let payload = Data((0..<250_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 7) })
        let server = try NamingHTTPServer(files: ["acilan.bin": payload, "birakilan.bin": payload], redirects: [:], dispositions: [:])
        try await server.start()
        defer { server.stop() }
        try bindAppTransmissionToLoopback(fixture)
        func open(_ urls: [URL]) { delegate.application(NSApplication.shared, open: urls) }
        let opened = server.url("files/acilan.bin")
        let host = "127.0.0.1:\(server.port)"
        let more = ["https://\(host)/files/guvenli.bin", "ftp://\(host)/files/ftp.bin", "http://\(host)/files/uzak.torrent",
                    "http://\(host)/files/liste.metalink"]

        // Uygulamayı açan adres motorlar başlarken gelir.
        #expect(!model.launchFinished)
        open([try #require(URL(string: opened))])
        #expect(model.addLinksRequest == nil, "motorlar başlamadan sayfa açılmaz")
        await model.launch()
        open(try more.map { try #require(URL(string: $0)) })

        // Sayfa dolu dururken: hiçbir şey eklenmez, başlatılmaz, sunucuya hiçbir bağlantı kurulmaz.
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfers.isEmpty, "\(model.transfers.map { "\($0.engine) \($0.status)" })")
        #expect(model.records.isEmpty)
        let aria2 = try #require(await model.aria2.client)
        #expect(try await aria2.statuses().count == 0)
        let transmission = try #require(await model.transmission.client)
        #expect(try await transmission.torrents().count == 0)
        #expect(server.connectionCount == 0)
        #expect(server.requestCount == 0)
        let request = try #require(model.addLinksRequest)
        #expect(request.text == ([opened] + more).joined(separator: "\n"))
        #expect(request.draft.receivedFromOtherApp && request.draft.leftOut == 0)
        #expect(request.directory == settings.downloadDirectory && request.followsRules)

        // Onay: kullanıcı yalnızca açılan bağlantıyı bırakır ve Ekle'ye basar (sayfanın Ekle düğmesinin yaptığı gibi).
        request.draft.text = opened
        let links = LinkClassifier.classify(text: request.text).filter { $0.kind != .unsupported }
        #expect(links.count == 1)
        let failed = await model.add(links, directory: request.directory, labels: request.label.map { [$0] } ?? [],
                                     checksum: nil, followsRules: request.followsRules)
        #expect(failed.isEmpty)
        model.addLinksRequest = nil
        #expect(await waitUntil(model) { model.transfers.first { $0.name == "acilan.bin" }?.status == .completed })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("acilan.bin")) == payload)
        #expect(server.requestCount >= 1)

        // Pencereye bırakılan bağlantı kullanıcının kendi eylemidir: eskisi gibi sorulmadan eklenir.
        model.handleDrop([try #require(URL(string: server.url("files/birakilan.bin")))])
        #expect(await waitUntil(model) { model.transfers.first { $0.name == "birakilan.bin" }?.status == .completed })
        #expect(model.addLinksRequest == nil)

        // Ekleme penceresi kapalıyken magnet ve Finder'dan açılan .torrent eskisi gibi hemen eklenir (eşsiz: ağa çıkılmaz).
        settings.showAddTorrentWindow = false
        let hash = "fedcba9876543210fedcba9876543210fedcba98"
        let torrent = fixture.root.appendingPathComponent("yerel.torrent")
        try makeTorrent(name: "yerel.bin", data: Data(repeating: 9, count: 40_000)).write(to: torrent)
        open([try #require(URL(string: "magnet:?xt=urn:btih:\(hash)&dn=Acilan")), torrent])
        #expect(await waitUntil(model) {
            model.transfer(TransferID(engine: .transmission, native: hash)) != nil && model.transfers.contains { $0.name == "yerel.bin" }
        })
        #expect(model.addLinksRequest == nil && model.addTorrentRequest == nil)
    }
}

// MARK: - Düzen

/// Başka bir uygulamadan gelen bağlantılarla Bağlantı Ekle sayfası (not satırı, alınmayanlar, 1 000 bağlantı) her dilde,
/// üç küçük ekran yüksekliğinde ve üç ana pencere genişliğinde; Ayarlar › Genel › Tarayıcı eklentisi her durumda 520 ve
/// 600 noktada. Genişlikler çerçevesiz ölçülür ve ölçümün fazla geniş bir satırı yakaladığı da sınanır (sabit çerçeve ve
/// gruplu Form taşan satırı gizlerdi; yansıma 96). Her dil tek alt süreçte.
@Suite struct IncomingLinksLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func addLinksSheetWithReceivedLinksFitsSmallScreens(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runReceivedLinksSheet(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    @Test(arguments: ["tr", "en", "ro"])
    func browserExtensionSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runBrowserExtensionSettings(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// Gruplu Form'da bir satırın içeriğine kalan genişlikten dar: satırlar burada taşmıyorsa 520 noktalık Ayarlar'da da taşmaz.
    static let settingsRowWidth: CGFloat = 440

    /// - Returns: 0 başarı; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek; 6 sayfa ya da içeriği sabit genişliğinden geniş; 7 ölçüm
    ///   fazla geniş bir satırı göremiyor; 8 düzen çok yavaş; 42 not satırının metni yanlış.
    static func runReceivedLinksSheet(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let long = (0..<30).map { "https://downloads.example-mirror-with-a-very-long-host-name.org/releases/2026/10/\($0)/descarcator-universal-build-\($0).dmg" }
            let thousand = (0..<LinkClassifier.maxLinks).map { "https://mirror\($0 % 9).example.org/pub/\($0)/file-\($0).bin" }
            let folder = URL(fileURLWithPath: "/Users/someone/Downloads/A very long folder name for downloads that keeps going on and on", isDirectory: true)
            // En küçük ekran (560 nk) sayfanın yüksekliğini sınar; öbür iki yükseklik yalnızca not satırsız uzun listeyle denenir
            // (paket çalışmasında düzen süreçleri makineyi paylaşır, iş az tutulur).
            let cases: [(name: String, links: [String], leftOut: Int, screens: [Int])] = [
                ("received", long, 0, [560, 640, 760]), ("leftout", long, 12, [560]), ("thousand", thousand, 1_000, [560]),
                // Madde 514: numaralı kalıp satırı (not satırıyla birlikte) en küçük ekrana sığar; sınırı aşan kalıp da.
                ("pattern", long + ["https://downloads.example-mirror-with-a-very-long-host-name.org/releases/part[001-200].bin"], 12, [560]),
                ("patternover", long + ["https://downloads.example-mirror-with-a-very-long-host-name.org/releases/part[1-5000].bin"], 0, [560]),
            ]
            @MainActor func request(_ item: (name: String, links: [String], leftOut: Int, screens: [Int])) -> AddLinksRequest {
                let request = AddLinksRequest(text: item.links.joined(separator: "\n"), directory: folder, followsRules: true)
                request.draft.receivedFromOtherApp = true
                request.draft.leftOut = item.leftOut
                return request
            }
            // Ölçümün kendisi sınanır: sayfanın içeriğiyle aynı biçimde ölçülen, bilerek fazla geniş bir satır yakalanmalı.
            let probe = NSHostingController(rootView: VStack(spacing: 0) {
                AddLinksSheet(request: request(cases[0]), fixedWidth: false)
                Color.clear.frame(width: AddLinksSheet.width + 80, height: 1)
            }.environment(model).environment(settings))
            guard probe.sizeThatFits(in: CGSize(width: AddLinksSheet.width, height: 10_000)).width > AddLinksSheet.width + 0.5 else { return 7 }
            for item in cases {
                let expected = settings.t(.addLinksReceived) + (item.leftOut > 0 ? " " + settings.t(.addLinksLeftOut, item.leftOut, LinkClassifier.maxLinks) : "")
                guard AddLinksSheet.receivedNote(leftOut: item.leftOut, settings: settings) == expected, !expected.contains("addLinks") else { return 42 }
                let started = Date()
                let measuring = NSHostingController(rootView: AddLinksSheet(request: request(item), fixedWidth: false).environment(model).environment(settings))
                let natural = measuring.sizeThatFits(in: CGSize(width: AddLinksSheet.width, height: 10_000))
                guard natural.width <= AddLinksSheet.width + 0.5 else {
                    FileHandle.standardError.write(Data("\(language) \(item.name): content wants \(Int(natural.width)) pt\n".utf8))
                    return 6
                }
                for screenHeight in item.screens {
                    let code = presentAddLinksSheet(request(item), model: model, settings: settings, screenHeight: CGFloat(screenHeight),
                                                    name: "\(language)-addlinks-received-\(item.name)-\(screenHeight)")
                    if code != 0 { return code }
                }
                // Yalnızca kareli zamanlı bir gerilemeyi yakalar (1 000 bağlantı); yük altında birkaç saniye olağandır.
                if Date().timeIntervalSince(started) > 30 {
                    FileHandle.standardError.write(Data("\(language) \(item.name): layout took \(Int(Date().timeIntervalSince(started))) s\n".utf8))
                    return 8
                }
            }
            // Madde 518: kaynak sayfa penceresi boşken ve geçersiz adresle kendi genişliğine sığar.
            for (name, text) in [("empty", ""), ("invalid", "ftp://not-a-web-address.example.org/a-long-path/that-keeps-going/page.html")] {
                let code = fitsWidth(AnyView(RefererPopover(text: .constant(text), settings: settings)), width: Int(RefererPopover.width),
                                     minimumHeight: 60, name: "\(language)-referer-\(name)")
                if code != 0 { return code }
            }
            return 0
        }
    }

    /// Sayfayı ana pencerede açar (Bağlantı Ekle sayfası `ContentView`'e bağlıdır) ve üç pencere genişliğinde düzenler.
    static func presentAddLinksSheet(_ request: AddLinksRequest, model: AppModel, settings: AppSettings, screenHeight: CGFloat, name: String) -> Int32 {
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, screenHeight)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer {
            model.addLinksRequest = nil
            window.close()
        }
        layOut(window, width: 1120)
        model.addLinksRequest = request
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let sheet = window.attachedSheet else { return 3 }
        for width in [860, 1120, 1400] { layOut(window, width: width) }
        guard sheet.frame.width <= AddLinksSheet.width + 1 else {
            FileHandle.standardError.write(Data("\(name): sheet \(Int(sheet.frame.width)) wide\n".utf8))
            return 6
        }
        guard sheet.frame.height <= screenHeight else {
            FileHandle.standardError.write(Data("\(name): sheet \(Int(sheet.frame.height)) > screen \(Int(screenHeight))\n".utf8))
            return 4
        }
        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = sheet.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return 0
    }

    /// - Returns: 0 başarı; 6 bir satır ya da Form genişliği aşıyor ya da boş; 7 ölçüm fazla geniş bir satırı göremiyor; 42 durum
    ///   satırının metni yanlış.
    static func runBrowserExtensionSettings(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let probe = NSHostingController(rootView: VStack(alignment: .leading, spacing: 0) {
                BrowserExtensionSection(model: model, settings: settings, inForm: false)
                Color.clear.frame(width: settingsRowWidth + 80, height: 1)
            })
            guard probe.sizeThatFits(in: CGSize(width: settingsRowWidth, height: 10_000)).width > settingsRowWidth + 0.5 else { return 7 }
            let message = "The operation couldn’t be completed. (NSCocoaErrorDomain error 513: you don’t have permission) " + String(repeating: "and it goes on ", count: 12)
            let states: [(String, BrowserExtensionState?)] = [
                ("none", nil), ("ready", .ready(.copied(version: "1.0.0"))), ("current", .ready(.upToDate(version: "1.0.0"))),
                ("updated", .ready(.updated(from: "1.0.0", to: "12.345.6789"))), ("failed", .failed(message)), ("missing", .missing),
            ]
            for (name, state) in states {
                model.browserExtensionState = state
                let status = BrowserExtensionSection.status(state, folder: model.browserExtensionFolder, settings: settings)
                guard (status == nil) == (state == nil), !(status?.text.contains("settingsBrowser") ?? false) else { return 42 }
                let rows = NSHostingController(rootView: BrowserExtensionSection(model: model, settings: settings, inForm: false))
                let size = rows.sizeThatFits(in: CGSize(width: settingsRowWidth, height: 10_000))
                guard size.width <= settingsRowWidth + 0.5, size.height > 60 else {
                    FileHandle.standardError.write(Data("\(language) \(name): rows want \(Int(size.width)) × \(Int(size.height))\n".utf8))
                    return 6
                }
                for width in [520, 600] {
                    let code = fitsWidth(AnyView(GeneralSettings().environment(model).environment(settings)), width: width,
                                         height: Int(generalSettingsHeight), name: "\(language)-settings-general-browserExtension-\(name)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}
