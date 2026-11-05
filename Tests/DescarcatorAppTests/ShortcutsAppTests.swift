// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Kestirmeler ve Siri (madde 6) ile Finder hizmeti, paketteki gerçek motorlarla (geçici klasörler, testin kendi
/// sunucuları, ağa çıkılmaz). Eylemlerin `perform()`'u Kestirmeler'in çağırdığı gibi çağrılır; yanıt metni
/// `ShortcutActions`'tan okunur (IntentDialog'un metni dışarıdan okunamaz). Sıralı `TransferActionsAppTests` içinde
/// çalışır: ayrı bir takım üç motoru daha öbür motor testlerinin yanında açardı (bkz. yansıma 75).
extension TransferActionsAppTests {
    static let shortcutPayload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    /// `perform()` hatasının kullanıcıya gösterilen iletisi.
    static func intentFailure(_ body: () async throws -> Void) async -> String? {
        do {
            try await body()
            return nil
        } catch let error as ShortcutIntentError {
            return error.message
        } catch {
            Issue.record("beklenmeyen hata: \(error)")
            return "\(error)"
        }
    }

    /// Bağlantı Ekle: uygulama kapalıyken bile açılışı bekler, bağlantıyı Bağlantı Ekle penceresinin yoluyla ekler (aria2'ye
    /// indirilir, karantinaya alınır), verilen klasörü yalnızca denetimden geçerse kullanır, desteklenmeyen şemaları ve
    /// yerel yolları reddeder, yanıtında kimlik bilgisini söylemez. Magnet bağlantıları "ekleme penceresi" açıkken
    /// pencereye gider (Finder'dan açılmış gibi), kapalıyken Transmission'a eklenir; ikinci kez eklenen "zaten listede"dir.
    @Test func addLinkShortcutUsesTheAppsAddPath() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        ShortcutActions.modelOverride = model
        defer { ShortcutActions.modelOverride = nil }
        try bindAppTransmissionToLoopback(fixture)
        let www = try Self.folder(fixture, "www", files: [:])
        for name in ["kestirme.bin", "ikinci.bin", "klasör.bin"] { try Self.shortcutPayload.write(to: www.appendingPathComponent(name)) }
        try makeTorrent(name: "adresten.bin", data: Data(repeating: 6, count: 90_000)).write(to: www.appendingPathComponent("adresten.torrent"))
        let (_, port) = try await fixture.serve(www)

        // Uygulama henüz açılmadı: eylem açılışı başlatır ve bekler; parola ve belirteç bağlantıyla motora gider, yanıtta yok.
        #expect(!model.launchFinished)
        let intent = AddLinkIntent()
        intent.link = "http://kullanici:gizli-parola-77@127.0.0.1:\(port)/kestirme.bin?token=gizli-belirtec"
        _ = try await intent.perform()
        #expect(model.launchFinished)
        let first = try Self.id(model, "kestirme.bin")
        #expect(first.engine == .aria2)
        #expect(await waitUntil(model) { model.transfer(first)?.status == .completed })
        let downloaded = fixture.downloads.appendingPathComponent("kestirme.bin")
        #expect(try Data(contentsOf: downloaded) == Self.shortcutPayload)
        #expect(getxattr(downloaded.path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "karantina")
        #expect(model.records[first]?.quarantined == true)

        let message = try await ShortcutActions.addLink("  http://kullanici:gizli-parola-77@127.0.0.1:\(port)/ikinci.bin?token=gizli-belirtec#x ",
                                                        folder: nil, model: model)
        #expect(message == settings.t(.intentAdded, "ikinci.bin"))
        for secret in ["gizli", "kullanici", "token", "127.0.0.1"] { #expect(!message.contains(secret), "\(message)") }

        // Klasör: varsayılan klasörün içindeki bir klasör kabul edilir; korunan, olmayan ya da kök dışı klasör reddedilir.
        let chosen = fixture.downloads.appendingPathComponent("Kestirme Klasörü", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        intent.link = "http://127.0.0.1:\(port)/klasör.bin"
        intent.folder = IntentFile(fileURL: chosen)
        _ = try await intent.perform()
        let inFolder = try Self.id(model, "klasör.bin")
        #expect(await waitUntil(model) { model.transfer(inFolder)?.status == .completed })
        #expect(try Data(contentsOf: chosen.appendingPathComponent("klasör.bin")) == Self.shortcutPayload)
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let refusedFolders = [library.deletingLastPathComponent(), library, fixture.root.appendingPathComponent("yok"),
                              fixture.root.appendingPathComponent("support")]
        let countBefore = model.transfers.count
        for folder in refusedFolders {
            intent.folder = IntentFile(fileURL: folder)
            #expect(await Self.intentFailure { _ = try await intent.perform() } == settings.t(.intentErrorFolder), "\(folder.path)")
        }
        intent.folder = nil

        // Uygulamanın bağlantı olarak eklemediği her şey reddedilir; hiçbir şey eklenmez.
        let torrentPath = try Self.torrentFile(fixture, "yerel.bin", seeded: false).path
        for text in ["sftp://127.0.0.1/x.bin", "file://\(torrentPath)", torrentPath, "javascript:alert(1)", ShortcutInputTestsHash.hash,
                     "http://127.0.0.1:\(port)/a\nhttp://127.0.0.1:\(port)/b", "smb://127.0.0.1/paylaşım"] {
            intent.link = text
            #expect(await Self.intentFailure { _ = try await intent.perform() } == settings.t(.intentErrorUnsupportedLink), "\(text)")
        }
        intent.link = "   "
        #expect(await Self.intentFailure { _ = try await intent.perform() } == settings.t(.intentErrorEmptyLink))
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.transfers.count == countBefore, "reddedilenler eklenmez")

        // Magnet, ekleme penceresi açıkken: pencereye, verilen klasörle; izleyicinin anahtarı yanıtta yok.
        settings.showAddTorrentWindow = true
        let magnet = "magnet:?xt=urn:btih:\(ShortcutInputTestsHash.hash)&dn=Kestirme%20Filmi&tr=http://127.0.0.1:1/announce?passkey=gizli-anahtar"
        let windowed = try await ShortcutActions.addLink(magnet, folder: chosen, model: model)
        #expect(windowed == settings.t(.intentInAddWindow, "Kestirme Filmi") && !windowed.contains("gizli"))
        let pending = try #require(model.addTorrentRequest?.items.first)
        #expect(model.addTorrentRequest?.items.count == 1 && pending.displayName == "Kestirme Filmi")
        #expect(EngineSandbox.resolved(pending.destination) == EngineSandbox.resolved(chosen))
        model.cancelAddTorrents()
        #expect(!model.transfers.contains { $0.engine == .transmission }, "pencere eklemeden kapandı")

        // Ekleme penceresi kapalıyken: Transmission'a eklenir; ikinci kez "zaten listede".
        settings.showAddTorrentWindow = false
        intent.link = magnet
        _ = try await intent.perform()
        let hash = ShortcutInputTestsHash.hash
        #expect(await waitUntil(model) { model.transfers.contains { $0.id == TransferID(engine: .transmission, native: hash) } })
        #expect(await Self.engineHas(model, TransferID(engine: .transmission, native: hash)))
        #expect(try await ShortcutActions.addLink(magnet, folder: nil, model: model) == settings.t(.intentDuplicate, "Kestirme Filmi"))
        #expect(model.transfers.filter { $0.engine == .transmission }.count == 1)

        // http adresindeki .torrent dosyası da Transmission'a gider (daemon dosyayı yerel sunucudan indirir).
        let fromURL = try await ShortcutActions.addLink("http://127.0.0.1:\(port)/adresten.torrent", folder: nil, model: model)
        #expect(fromURL == settings.t(.intentAdded, "adresten.torrent"))
        #expect(await waitUntil(model) { model.transfers.contains { $0.engine == .transmission && $0.name == "adresten.bin" } })
    }

    /// Tümünü Duraklat ve Tümünü Sürdür, üç motorda: aria2 indirmesi, Transmission indirmesi ve gönderimi, rclone indirmesi.
    /// Eylemler arka planda çalışır (uygulamayı öne getirmez) ve Aktarımlar menüsünün işini yapar; motorlar çalışmıyorsa söyler.
    @Test func pauseAndResumeAllShortcutsReachEveryEngine() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        settings.downloadLimitKB = 100
        settings.uploadLimitKB = 100
        let model = fixture.model
        ShortcutActions.modelOverride = model
        defer { ShortcutActions.modelOverride = nil }
        #expect(AddLinkIntent.supportedModes == .foreground)
        #expect(PauseAllIntent.supportedModes == .background && ResumeAllIntent.supportedModes == .background)
        await model.launch()
        for kind in EngineKind.allCases {
            try #require(model.engineStates[kind]?.isRunning == true, "\(kind): \(String(describing: model.engineStates[kind]))")
        }
        let www = try Self.folder(fixture, "www", files: ["a1.bin": 20_000_000])
        let (_, port) = try await fixture.serve(www)
        _ = await model.add([try Self.link(port, "a1.bin")], directory: fixture.downloads)
        try await addSeeding(model, try Self.torrentFile(fixture, "seed.bin", seeded: true), directory: fixture.downloads)
        _ = await model.add([try Self.torrent(fixture, "t1.bin", seeded: false)], directory: fixture.downloads)
        let served = try Self.folder(fixture, "server", files: ["r1.bin": 12_000_000])
        try await Self.browse(fixture, served, count: 1)
        model.download(try #require(model.mainBrowser.browser?.entries))
        let running = {
            Self.status(model, "a1.bin") == .downloading && Self.status(model, "t1.bin") == .downloading
                && Self.status(model, "r1.bin") == .downloading && Self.status(model, "seed.bin") == .seeding
        }
        try #require(await waitUntil(model, timeout: 40, running))
        let paused = {
            Self.status(model, "a1.bin") == .paused && Self.status(model, "t1.bin") == .paused
                && Self.status(model, "r1.bin") == .paused && Self.status(model, "seed.bin") == .completed
        }

        _ = try await PauseAllIntent().perform()
        #expect(await waitUntil(model, paused))
        #expect(await Self.rcloneBecomesIdle(model))
        let pausedBytes = model.transfers.first { $0.name == "a1.bin" }?.completedBytes ?? 0
        try await Task.sleep(for: .seconds(1))
        await model.refresh()
        #expect(model.transfers.first { $0.name == "a1.bin" }?.completedBytes == pausedBytes, "aria2 gerçekten durdu")

        #expect(try await ShortcutActions.resumeAll(model: model) == settings.t(.intentResumed, 4))
        #expect(await waitUntil(model, timeout: 40, running))
        #expect(try await ShortcutActions.pauseAll(model: model) == settings.t(.intentPaused, 4))
        #expect(await waitUntil(model, paused))
        _ = try await ResumeAllIntent().perform()
        #expect(await waitUntil(model, timeout: 40, running))
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("a1.bin").path), "yarım veri yerinde")

        // Uygulama kapanırken (motorlar durdu) eylem söyler.
        await fixture.shutdown()
        #expect(await Self.intentFailure { _ = try await PauseAllIntent().perform() } == settings.t(.intentErrorNotRunning))
    }
}

/// Çekirdek testlerindeki bilgi özeti (40 onaltılık karakter).
enum ShortcutInputTestsHash {
    static let hash = "0123456789abcdef0123456789abcdef01234567"
}
