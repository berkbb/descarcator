// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Network
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Yalnızca 127.0.0.1'de, adını sunucunun verdiği indirmeler için (madde 71): `/get/<ad>` başka bir ada yönlendirir (302),
/// `/files/<ad>` dosyayı verir, `/dl?id=<n>` dosyayı `Content-Disposition` adıyla verir. Range istekleri 206 ile yanıtlanır.
final class NamingHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "descarcator.tests.naming-http")
    private(set) var port: UInt16 = 0
    /// Ad → içerik (yönlendirmenin hedefi ve Content-Disposition'ın verdiği dosyalar).
    let files: [String: Data]
    /// `/get/<ad>` → hedef ad; `/dl?id=<n>` → verilen ad.
    let redirects: [String: String]
    let dispositions: [String: String]
    /// Her yanıt bu kadar geç gönderilir (madde 75: indirme eklendikten sonra hata versin). `start`'tan önce verilir.
    var responseDelay: TimeInterval = 0
    /// `/files/<ad>` yanıtının bildirdiği boyut (madde 202): gövde yalnızca `files`'taki veridir, aralık desteği bildirilmez ve
    /// GET bağlantısı `stop`'a kadar açık kalır (indirme hiç bitmez). `start`'tan önce verilir.
    var claimedLengths: [String: Int64] = [:]
    /// `/ml/<ad>` → `Content-Type: application/metalink4+xml` ile verilen Metalink belgesi (madde 482). `start`'tan sonra,
    /// ilk istekten önce verilir (belge sunucunun kapısını adlandırır).
    var metalinks: [String: Data] = [:]
    /// `/dl` için HEAD 405 ile reddedilir ya da adsız yanıtlanır (madde 391). `start`'tan önce verilir.
    var refusesHead = false
    var namesOnlyOnGet = false
    /// Madde 498: `/files/<ad>` GET'i 0'dan başlıyorsa tam boyut ve aralık desteği bildirilir, yalnızca bu kadar bayt
    /// gönderilir ve bağlantı açık kalır (indirme yarım veriyle sürer). Boşaltılınca dosya aralıklarla tam verilir.
    var heldBytes: [String: Int] {
        get { requestLock.withLock { held } }
        set { requestLock.withLock { held = newValue } }
    }
    private var held: [String: Int] = [:]
    private var openConnections: [NWConnection] = []

    init(files: [String: Data], redirects: [String: String], dispositions: [String: String]) throws {
        self.files = files
        self.redirects = redirects
        self.dispositions = dispositions
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        let queue = self.queue
        listener.newConnectionHandler = { [self] connection in self.serve(connection, queue: queue) }
        port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = Counter()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if resumed.next() == 0 { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if resumed.next() == 0 { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        for connection in requestLock.withLock({ openConnections }) { connection.cancel() }
    }

    func url(_ path: String) -> String { "http://127.0.0.1:\(port)/\(path)" }

    private final class Buffer: @unchecked Sendable { var data = Data() }

    private func serve(_ connection: NWConnection, queue: DispatchQueue) {
        requestLock.withLock { accepted += 1 }
        connection.start(queue: queue)
        let buffer = Buffer()
        @Sendable func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
                if let data { buffer.data.append(data) }
                if let response = respond(to: buffer.data) {
                    let staysOpen = claimsLength(buffer.data)
                    if staysOpen { requestLock.withLock { openConnections.append(connection) } }
                    queue.asyncAfter(deadline: .now() + responseDelay) {
                        connection.send(content: response, completion: .contentProcessed { _ in if !staysOpen { connection.cancel() } })
                    }
                } else if complete || error != nil {
                    connection.cancel()
                } else {
                    receive()
                }
            }
        }
        receive()
    }

    /// Yanıtlanan istekler (madde 8: başka uygulamadan gelen bağlantılar onaylanmadan hiçbir sunucuya gidilmez).
    private let requestLock = NSLock()
    private var answered = 0
    var requestCount: Int { requestLock.withLock { answered } }
    /// Kabul edilen TCP bağlantıları, HTTP konuşmayanlar dahil (madde 140: https ve ftp istemcileri de aynı kapıya gelir; tam
    /// bir HTTP isteği göndermeseler de sayılırlar).
    private var accepted = 0
    var connectionCount: Int { requestLock.withLock { accepted } }

    private func respond(to request: Data) -> Data? {
        guard let headerEnd = request.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        requestLock.withLock { answered += 1 }
        let lines = String(decoding: request[..<headerEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let words = (lines.first ?? "").split(separator: " ")
        let method = words.first.map(String.init) ?? "GET"
        let components = URLComponents(string: "http://127.0.0.1" + (words.count > 1 ? String(words[1]) : "/"))
        let path = components?.path ?? "/"
        let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
        if path.hasPrefix("/get/"), let target = redirects[String(path.dropFirst(5))] {
            return reply(302, Data(), method: method, extra: "Location: /files/\(target)\r\n")
        }
        if path.hasPrefix("/files/"), let claimed = claimedLengths[String(path.dropFirst(7))], let body = files[String(path.dropFirst(7))] {
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(claimed)\r\nConnection: close\r\n\r\n"
            return Data(head.utf8) + (method == "HEAD" ? Data() : body)
        }
        if method == "GET", path.hasPrefix("/files/"), let hold = heldBytes[String(path.dropFirst(7))], Self.rangeStart(range) == 0,
           let body = files[String(path.dropFirst(7))] {
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
            return Data(head.utf8) + body.prefix(hold)
        }
        if path.hasPrefix("/files/"), let body = files[String(path.dropFirst(7))] {
            return content(body, method: method, range: range, extra: "")
        }
        if path == "/dl", let id = components?.queryItems?.first(where: { $0.name == "id" })?.value, let name = dispositions[id],
           let body = files[name] {
            if method == "HEAD", refusesHead { return reply(405, Data(), method: method, extra: "") }
            if method == "HEAD", namesOnlyOnGet { return content(body, method: method, range: range, extra: "") }
            return content(body, method: method, range: range, extra: "Content-Disposition: attachment; filename=\"\(name)\"\r\n")
        }
        if path.hasPrefix("/ml/"), let body = metalinks[String(path.dropFirst(4))] {
            return reply(200, body, method: method, extra: "", type: "application/metalink4+xml")
        }
        return reply(404, Data("not found".utf8), method: method, extra: "")
    }

    /// GET `/files/<ad>` ve ad `claimedLengths`'te: bağlantı açık kalır.
    private func claimsLength(_ request: Data) -> Bool {
        guard let headerEnd = request.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let words = String(decoding: request[..<headerEnd.lowerBound], as: UTF8.self).prefix { $0 != "\r" }.split(separator: " ")
        guard words.first == "GET", words.count > 1, let path = URLComponents(string: "http://127.0.0.1" + words[1])?.path,
              path.hasPrefix("/files/") else { return false }
        let range = String(decoding: request[..<headerEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n").dropFirst()
            .first { $0.lowercased().hasPrefix("range:") }
        return claimedLengths[String(path.dropFirst(7))] != nil || (heldBytes[String(path.dropFirst(7))] != nil && Self.rangeStart(range) == 0)
    }

    /// "Range: bytes=a-b" başlığının başı; başlık yoksa 0.
    static func rangeStart(_ range: String?) -> Int? {
        guard let range else { return 0 }
        return range.split(separator: "=").last.flatMap { Int($0.split(separator: "-", omittingEmptySubsequences: false).first ?? "") }
    }

    private func content(_ body: Data, method: String, range: String?, extra: String) -> Data {
        // "Range: bytes=a-b" (b isteğe bağlı).
        if let range, let spec = range.split(separator: "=").last {
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
            if let start = Int(parts.first ?? ""), start < body.count {
                let end = min(body.count - 1, parts.count > 1 ? Int(parts[1]) ?? body.count - 1 : body.count - 1)
                let slice = body.subdata(in: start..<(end + 1))
                return reply(206, slice, method: method, extra: extra + "Content-Range: bytes \(start)-\(end)/\(body.count)\r\nAccept-Ranges: bytes\r\n")
            }
        }
        return reply(200, body, method: method, extra: extra + "Accept-Ranges: bytes\r\n")
    }

    private func reply(_ status: Int, _ body: Data, method: String, extra: String, type: String = "application/octet-stream") -> Data {
        let reason = [200: "OK", 206: "Partial Content", 302: "Found", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(extra)Connection: close\r\n\r\n"
        return Data(head.utf8) + (method == "HEAD" ? Data() : body)
    }
}

/// Madde 71: ayarlar, Bağlantı Ekle sayfasının özeti ve önceliği (motorsuz).
@Suite @MainActor struct FolderRuleModelTests {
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

    private func makeModel() throws -> Setup {
        let store = try TestDefaults("DescarcatorRules")
        let defaults = store.defaults
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        return Setup(model: model, settings: settings, store: store, root: root)
    }

    @Test func rulesAreOffByDefaultPersistAndSurviveAReset() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let settings = setup.settings
        #expect(!settings.folderRulesEnabled && settings.folderRules.isEmpty && settings.activeFolderRules.isEmpty)
        let movies = setup.root.appendingPathComponent("Movies", isDirectory: true)
        let video = try #require(setup.model.addFolderRule(kind: .video, folder: movies))
        let images = try #require(setup.model.addFolderRule(kind: nil, extensions: ["iso", "img"], folder: setup.root.appendingPathComponent("Images")))
        #expect(settings.activeFolderRules.isEmpty, "kapalıyken hiçbir kural uygulanmaz")
        settings.folderRulesEnabled = true
        #expect(settings.activeFolderRules.map(\.id) == [video.id, images.id])
        setup.model.moveFolderRule(images.id, by: -1)
        setup.model.moveFolderRule(images.id, by: -1)
        setup.model.updateFolderRule(video.id) { $0.isEnabled = false }
        #expect(settings.folderRules.map(\.id) == [images.id, video.id])

        // Aynı ayarlarla yeni bir AppSettings (yeniden açılış).
        let reopened = AppSettings(defaults: setup.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        #expect(reopened.folderRulesEnabled && reopened.folderRules == settings.folderRules)
        #expect(reopened.folderRules.last?.isEnabled == false && reopened.folderRules.first?.extensions == ["iso", "img"])

        // Sıfırlama kuralları kapatır ama listeyi silmez (etiket grupları gibi).
        settings.resetAll()
        let afterReset = AppSettings(defaults: setup.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        #expect(!afterReset.folderRulesEnabled && afterReset.folderRules.count == 2)
        setup.model.removeFolderRule(video.id)
        #expect(settings.folderRules.map(\.id) == [images.id])
    }

    @Test func theAddSheetSaysWhichFolderIsUsedAndWhy() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let downloads = settings.downloadDirectory
        let movies = setup.root.appendingPathComponent("Movies", isDirectory: true)
        let images = setup.root.appendingPathComponent("Disk Images", isDirectory: true)
        model.addFolderRule(kind: .video, folder: movies)
        model.addFolderRule(kind: .diskImage, folder: images)
        let links = { (text: String) in LinkClassifier.classify(text: text).filter { $0.kind != .unsupported } }

        // Kapalıyken kural yok.
        var plan = model.folderRulePlan(for: links("https://example.org/a/film.mkv"), directory: downloads, followsRules: true)
        #expect(plan == FolderRulePlan(folder: downloads))
        settings.folderRulesEnabled = true

        // Tek bağlantı: kuralın klasörü ve adı.
        plan = model.folderRulePlan(for: links("https://example.org/a/film.mkv?x=1"), directory: downloads, followsRules: true)
        #expect(plan.folder == movies && plan.rule?.kind == .video && plan.ruled == 1 && plan.known == 1)
        var hint = try #require(AddLinksSheet.folderRuleHint(plan, model: model, settings: settings))
        #expect(hint.tag == "rule: Videos")
        #expect(hint.help == "The rule “Videos” sends this download to \(movies.path). Click Choose… to use another folder.")
        // Seçilen klasör (ya da etiketin klasörü) kurallardan önce gelir.
        plan = model.folderRulePlan(for: links("https://example.org/a/film.mkv"), directory: downloads, followsRules: false)
        #expect(plan == FolderRulePlan(folder: downloads) && AddLinksSheet.folderRuleHint(plan, model: model, settings: settings) == nil)

        // Bağlantıların bir kısmı: sayfanın klasörü ve sayı.
        plan = model.folderRulePlan(for: links("https://example.org/film.mkv\nhttps://example.org/kitap.pdf\nftp://example.org/u.iso"),
                                    directory: downloads, followsRules: true)
        #expect(plan.folder == downloads && plan.rule == nil && plan.ruled == 2 && plan.known == 3)
        hint = try #require(AddLinksSheet.folderRuleHint(plan, model: model, settings: settings))
        #expect(hint.tag == "rules: 2 of 3")
        // İki bağlantı, iki ayrı kural: tek klasör gösterilemez.
        plan = model.folderRulePlan(for: links("https://example.org/film.mkv\nftp://example.org/u.iso"), directory: downloads, followsRules: true)
        #expect(plan.folder == downloads && plan.ruled == 2)
        // Aynı kural: onun klasörü.
        plan = model.folderRulePlan(for: links("https://example.org/film.mkv\nhttps://example.org/klip.mp4"), directory: downloads, followsRules: true)
        #expect(plan.folder == movies)

        // Torrentler: dosya listesi gelince.
        plan = model.folderRulePlan(for: links("magnet:?xt=urn:btih:00112233445566778899aabbccddeeff00112233&dn=a.mkv"),
                                    directory: downloads, followsRules: true)
        #expect(plan.folder == downloads && plan.later == 1)
        hint = try #require(AddLinksSheet.folderRuleHint(plan, model: model, settings: settings))
        #expect(hint.tag == "rules: once the file list is known")
        // Uyan kural yok, torrent yok: etiket yok.
        plan = model.folderRulePlan(for: links("https://example.org/kitap.pdf"), directory: downloads, followsRules: true)
        #expect(AddLinksSheet.folderRuleHint(plan, model: model, settings: settings) == nil)

        // Uzantı kuralının adı ve bilinmeyen tür.
        let custom = DownloadFolderRule(kind: nil, extensions: ["mkv", "tar.gz"], folder: "/k")
        #expect(model.folderRuleTitle(custom) == ".mkv, .tar.gz")
        var future = custom
        future.kindName = "hologram"
        #expect(model.folderRuleTitle(future) == "Unknown kind (from a newer version)")
        #expect(model.folderRuleTitle(DownloadFolderRule(kind: nil, folder: "/k")) == "Extensions")
    }

    @Test func requestsFollowRulesOnlyForTheDefaultFolderAndRuleFoldersAreGrantedLikeIt() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let movies = setup.root.appendingPathComponent("Movies", isDirectory: true)
        let off = setup.root.appendingPathComponent("Off", isDirectory: true)
        model.addFolderRule(kind: .video, folder: movies)
        let disabled = try #require(model.addFolderRule(kind: .audio, folder: off))
        model.updateFolderRule(disabled.id) { $0.isEnabled = false }

        model.beginAddLinks("https://example.org/film.mkv")
        #expect(model.addLinksRequest?.followsRules == true && model.addLinksRequest?.directory == settings.downloadDirectory)
        // Kenar çubuğundaki etiketin klasörü varsa kurallar uygulanmaz.
        let labelled = setup.root.appendingPathComponent("Etiket", isDirectory: true)
        model.setDownloadFolder(labelled, forLabel: "Diziler")
        model.sidebarSelection = .label("Diziler")
        model.addLinksRequest = nil  // Sayfa kapandı (madde 250: açık sayfaya yalnızca eklenir).
        model.beginAddLinks("https://example.org/film.mkv")
        #expect(model.addLinksRequest?.followsRules == false && model.addLinksRequest?.directory == labelled)
        // Klasörsüz etiket: kurallar uygulanır.
        model.setDownloadFolder(nil, forLabel: "Diziler")
        model.addLinksRequest = nil  // Sayfa kapandı (madde 250: açık sayfaya yalnızca eklenir).
        model.beginAddLinks("https://example.org/film.mkv")
        #expect(model.addLinksRequest?.followsRules == true)

        // Kum havuzu: açık kuralların klasörleri varsayılan klasör gibi önceden verilir (ayar açıkken).
        let path = { (folders: [URL]) in Set(folders.map(\.standardizedFileURL.path)) }
        #expect(!path(model.requiredWritableFolders(for: .aria2)).contains(movies.path))
        settings.folderRulesEnabled = true
        for kind in EngineKind.allCases {
            let folders = path(model.requiredWritableFolders(for: kind))
            #expect(folders.contains(movies.standardizedFileURL.path) && !folders.contains(off.standardizedFileURL.path), "\(kind)")
        }
        // Kestirmelerin güvendiği klasörler kuralların klasörlerini de kapsar.
        #expect(model.trustedDownloadFolders.contains(movies))
    }

    @Test func aTorrentFileInTheAddWindowGoesToTheRulesFolderUntilAFolderIsChosen() throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        settings.folderRulesEnabled = true
        let movies = setup.root.appendingPathComponent("Movies", isDirectory: true)
        let images = setup.root.appendingPathComponent("Images", isDirectory: true)
        model.addFolderRule(kind: .video, folder: movies)
        model.addFolderRule(kind: .diskImage, folder: images)
        try FileManager.default.createDirectory(at: setup.root, withIntermediateDirectories: true)
        let (torrent, _) = makeMultiFileTorrent(name: "Paket", files: [("film.mkv", Data(repeating: 1, count: 60_000)),
                                                                        ("kurulum.iso", Data(repeating: 2, count: 40_000))])
        let file = setup.root.appendingPathComponent("paket.torrent")
        try torrent.write(to: file)
        let magnet = "magnet:?xt=urn:btih:00112233445566778899aabbccddeeff00112233&dn=a.mkv"
        model.beginAddTorrents([try #require(LinkClassifier.classify(file.path)), try #require(LinkClassifier.classify(magnet))])
        var item = try #require(model.currentPendingTorrent)
        #expect(item.destination == movies && item.folderRule?.kind == .video && item.automaticFolder == settings.downloadDirectory)
        // Film seçilmezse çoğunluk disk görüntüsündedir.
        model.updateCurrentPendingTorrent { $0.wanted = [false, true] }
        item = try #require(model.currentPendingTorrent)
        #expect(item.destination == images && item.folderRule?.kind == .diskImage)
        // Klasör seçilince (hedefi değiştiren her değişiklik) kurallar bu torrent için kapanır.
        let chosen = setup.root.appendingPathComponent("Seçilen", isDirectory: true)
        model.updateCurrentPendingTorrent { $0.destination = chosen }
        item = try #require(model.currentPendingTorrent)
        #expect(item.destination == chosen && item.folderRule == nil && item.automaticFolder == nil)
        model.updateCurrentPendingTorrent { $0.wanted = [true, true] }
        item = try #require(model.currentPendingTorrent)
        #expect(item.destination == chosen && item.folderRule == nil)
        // Kurallar kapalıyken de seçilen klasör kalır (kurallar varsayılana döndürmez).
        settings.folderRulesEnabled = false
        model.beginAddTorrents([try #require(LinkClassifier.classify(file.path))])
        model.skipCurrentPendingTorrent()
        model.skipCurrentPendingTorrent()
        model.updateCurrentPendingTorrent { $0.destination = chosen }
        #expect(model.currentPendingTorrent?.destination == chosen)
        model.cancelAddTorrents()
        settings.folderRulesEnabled = true
        model.beginAddTorrents([try #require(LinkClassifier.classify(file.path)), try #require(LinkClassifier.classify(magnet))])
        // Magnet: klasör dosya listesi gelince seçilecek; şimdilik varsayılan.
        model.skipCurrentPendingTorrent()
        item = try #require(model.currentPendingTorrent)
        #expect(item.isMagnet && item.destination == settings.downloadDirectory && item.automaticFolder != nil && item.folderRule == nil)
        // Etiketin klasörü kuralların yerine geçer.
        let labelled = setup.root.appendingPathComponent("Etiket", isDirectory: true)
        model.setDownloadFolder(labelled, forLabel: "Filmler")
        model.choosePendingLabel("Filmler")
        item = try #require(model.currentPendingTorrent)
        #expect(item.destination == labelled && item.automaticFolder == nil)
        model.cancelAddTorrents()

        // Kestirmeden verilen klasör de kuralların önüne geçer.
        model.beginAddTorrents([try #require(LinkClassifier.classify(file.path))], folder: chosen)
        #expect(model.currentPendingTorrent?.destination == chosen && model.currentPendingTorrent?.automaticFolder == nil)
        model.cancelAddTorrents()
    }
}

// MARK: - Gerçek motorlarla

extension AppModelTests {
    /// Madde 71, gerçek aria2 ile: kurala uyan bağlantı kuralın klasörüne (kum havuzu onu açılışta varsayılan klasör gibi
    /// verir), uymayan varsayılan klasöre, seçilen klasörle eklenen bağlantı kurala bakmadan iner; Metalink dosyalarının
    /// adlarıyla; sonradan eklenen kuralın klasörü aria2 boşken izinle verilir. Adı sunucunun verdiği indirmelerde kural
    /// bağlantıdaki ada bakar (yönlendirme ve Content-Disposition; aria2'nin verdiği ad ölçülür). Diski takılı olmayan
    /// kural klasörü oluşturulmaz, indirme diski bekler. Bütün dosyalar bayt bayt karşılaştırılır.
    @Test func aria2LinksLandInTheirRuleFoldersByteForByte() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        let movies = fixture.root.appendingPathComponent("Movies", isDirectory: true)
        let images = fixture.root.appendingPathComponent("Disk Images", isDirectory: true)
        let explicit = fixture.root.appendingPathComponent("Seçilen", isDirectory: true)
        try FileManager.default.createDirectory(at: explicit, withIntermediateDirectories: true)
        settings.folderRulesEnabled = true
        model.addFolderRule(kind: .video, folder: movies)
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        #expect(model.activeSandboxes[.aria2]?.allowsWriting(into: movies) == true, "kural klasörü açılışta verildi")

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let clip = Self.pseudoRandom(count: 700_000, seed: 711)
        let notes = Self.pseudoRandom(count: 200_000, seed: 712)
        let other = Self.pseudoRandom(count: 300_000, seed: 713)
        let iso = Self.pseudoRandom(count: 900_000, seed: 714)
        try clip.write(to: served.appendingPathComponent("klip.mp4"))
        try notes.write(to: served.appendingPathComponent("notlar.pdf"))
        try other.write(to: served.appendingPathComponent("baska.mp4"))
        try iso.write(to: served.appendingPathComponent("kurulum.iso"))
        let (_, port) = try await fixture.serve(served)
        let url = { (name: String) in "http://127.0.0.1:\(port)/\(name)" }
        func link(_ text: String) throws -> ClassifiedLink { try #require(LinkClassifier.classify(text)) }
        func finished(_ name: String) async -> Bool {
            await waitUntil(model, timeout: 60) { model.transfers.contains { $0.name == name && $0.status == .completed } }
        }

        // Varsayılan klasörle eklenen iki bağlantı: biri kurala uyar.
        #expect(await model.add([try link(url("klip.mp4")), try link(url("notlar.pdf"))], directory: fixture.downloads,
                                followsRules: true).isEmpty)
        #expect(await finished("klip.mp4"))
        #expect(await finished("notlar.pdf"))
        #expect(try Data(contentsOf: movies.appendingPathComponent("klip.mp4")) == clip)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("notlar.pdf")) == notes)
        #expect(model.transfers.first { $0.name == "klip.mp4" }?.directory?.standardizedFileURL.path == movies.standardizedFileURL.path)
        #expect(model.appLog.entries.contains { $0.message == "Folder rule chose the download folder (aria2): video" })

        // Seçilen klasör kuralın önüne geçer.
        #expect(await model.add([try link(url("baska.mp4"))], directory: explicit, followsRules: false).isEmpty)
        #expect(await finished("baska.mp4"))
        #expect(try Data(contentsOf: explicit.appendingPathComponent("baska.mp4")) == other)
        #expect(!FileManager.default.fileExists(atPath: movies.appendingPathComponent("baska.mp4").path))

        // Sonradan eklenen kural ve Metalink: klasör eklemeden önce aria2'ye verilir (aria2 boşta).
        model.addFolderRule(kind: .diskImage, folder: images)
        let metalink = """
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
          <file name="kurulum.iso"><size>\(iso.count)</size><url>\(url("kurulum.iso"))</url></file>
        </metalink>
        """
        let metalinkFile = fixture.root.appendingPathComponent("kurulum.meta4")
        try Data(metalink.utf8).write(to: metalinkFile)
        #expect(await model.add([try link(metalinkFile.path)], directory: fixture.downloads, followsRules: true).isEmpty)
        #expect(await waitUntil(model, timeout: 60) { model.transfers.contains { $0.localPath?.lastPathComponent == "kurulum.iso" && $0.status == .completed } })
        #expect(try Data(contentsOf: images.appendingPathComponent("kurulum.iso")) == iso)

        // Adı sunucunun verdiği indirmeler.
        let redirected = Self.pseudoRandom(count: 400_000, seed: 715)
        let disposed = Self.pseudoRandom(count: 500_000, seed: 716)
        let naming = try NamingHTTPServer(files: ["gercek.iso": redirected, "film.mkv": disposed], redirects: ["video.mp4": "gercek.iso"],
                                          dispositions: ["7": "film.mkv"])
        try await naming.start()
        defer { naming.stop() }
        #expect(await model.add([try link(naming.url("get/video.mp4")), try link(naming.url("dl?id=7"))], directory: fixture.downloads,
                                followsRules: true).isEmpty)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.filter { $0.source?.hasPrefix("http://127.0.0.1:\(naming.port)") == true && $0.status == .completed }.count == 2
        })
        // Ölçüldü (aria2 1.37.0): yönlendirilen indirme hedefin adını alır ("gercek.iso"), ama kural eklenirken bilinen adla
        // ("video.mp4") seçildi: dosya Movies'e iner. Madde 78: bağlantıda ad yok ("dl"), kural eklemeden önce sunucunun
        // verdiği ada ("film.mkv", Content-Disposition) bakar: dosya Movies'e iner. Hiçbir dosya sonradan taşınmaz.
        #expect(try Data(contentsOf: movies.appendingPathComponent("gercek.iso")) == redirected)
        #expect(try Data(contentsOf: movies.appendingPathComponent("film.mkv")) == disposed)
        #expect(Self.names(movies) == ["film.mkv", "gercek.iso", "klip.mp4"])
        #expect(!Self.names(images).contains("gercek.iso") && !Self.names(fixture.downloads).contains("film.mkv"))

        // Diski takılı olmayan kural klasörü (sınamanın bağlama tablosu; gerçek bir diske dokunulmaz): klasör oluşturulmaz,
        // indirme duraklatılmış eklenir ve diski bekler (madde 67).
        let probe = FakeDiskProbe()
        let fakeDisk = "/Volumes/DescFakeRule-\(UUID().uuidString.prefix(6))"
        probe.attach(fakeDisk, name: "Rule Fake", uuid: "RULE-UUID-1")
        model.diskProbe = probe
        model.refreshDiskMounts()
        probe.eject(fakeDisk)
        model.refreshDiskMounts()
        let onDisk = URL(fileURLWithPath: fakeDisk + "/Görüntüler", isDirectory: true)
        model.updateFolderRule(try #require(settings.folderRules.last?.id)) { $0.folder = onDisk.path }
        #expect(!model.requiredWritableFolders(for: .aria2).contains(onDisk), "takılı olmayan disk önceden istenmez")
        try iso.write(to: served.appendingPathComponent("bekleyen.iso"))
        #expect(await model.add([try link(url("bekleyen.iso"))], directory: fixture.downloads, followsRules: true).isEmpty)
        let waiting = try #require(model.transfers.first { $0.name == "bekleyen.iso" })
        #expect(await waitUntil(model, timeout: 10) { model.transfer(waiting.id)?.status == .waitingForDisk })
        #expect(model.records[waiting.id]?.directory == onDisk.path)
        #expect(!FileManager.default.fileExists(atPath: onDisk.path) && !FileManager.default.fileExists(atPath: fakeDisk))
        #expect(!Self.names(fixture.downloads).contains("bekleyen.iso"))
    }

    /// 2026-12-01, gerçek aria2 ile: App Transport Security alan adlı düz `http://` sunucusuna giden ad sorusunu (HEAD) hiç
    /// göndermez; bağlantı sessizce varsayılan klasöre inerdi. 127.0.0.1 bu kuralın dışında kaldığı için hata burada
    /// `load` ile verilir (`RemoteMetalinkEngineTests` gibi). Soruyu paketteki aria2 sorar (`dry-run`): bağlantı başına tek
    /// istek, gövde inmez, geride dosya ya da kum havuzu profili kalmaz; kural sunucunun verdiği adla seçilir ve dosya
    /// kuralın klasörüne bayt bayt iner. HEAD'i reddeden ya da adı vermeyen sunucuda ve başka hatalarda bugünkü gibi ad yoktur.
    @Test func aPlainHTTPLinkBlockedByTransportSecurityStillFollowsItsFolderRule() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let movies = fixture.root.appendingPathComponent("Movies", isDirectory: true)
        fixture.settings.folderRulesEnabled = true
        model.addFolderRule(kind: .video, folder: movies)
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let film = Self.pseudoRandom(count: 500_000, seed: 1201)
        let paper = Self.pseudoRandom(count: 100_000, seed: 1202)
        let naming = try NamingHTTPServer(files: ["film a.mkv": film, "belge.pdf": paper], redirects: [:],
                                          dispositions: ["7": "film a.mkv", "8": "belge.pdf"])
        try await naming.start()
        defer { naming.stop() }
        let blocked: ServerFileName.Load = { _, _ in throw URLError(.appTransportSecurityRequiresSecureConnection) }
        let (movie, document) = (naming.url("dl?id=7"), naming.url("dl?id=8"))
        let engine = try #require(model.serverNameEngine)
        #expect(engine.sandbox != nil, "ad sorusu aria2'nin kum havuzu ayarıyla çalışır")

        // Önceki davranış (motor verilmezse bugün de): ad bilinmez, hiçbir istek gitmez.
        #expect(await ServerFileName.names(for: [movie], proxy: nil, load: blocked).isEmpty)
        #expect(naming.requestCount == 0)
        // Kum havuzunda ve kum havuzu kapalıyken: bağlantı başına tek istek (HEAD), adlar aria2'nin vereceği adlar.
        for (round, probe) in [engine, RemoteMetalink.EngineFetch(executable: engine.executable, folder: engine.folder, sandbox: nil)].enumerated() {
            let names = await ServerFileName.names(for: [movie, document], proxy: nil, engine: probe, load: blocked)
            #expect(names == [movie: "film a.mkv", document: "belge.pdf"], "\(names)")
            #expect(naming.requestCount == 2 * (round + 1))
            #expect(try FileManager.default.contentsOfDirectory(atPath: engine.folder.path).isEmpty)
            let mode = (try FileManager.default.attributesOfItem(atPath: engine.folder.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o700)
        }
        if let profiles = engine.sandbox?.profileDirectory {
            let left = ((try? FileManager.default.contentsOfDirectory(atPath: profiles.path)) ?? []).filter { $0.contains("aria2-name") }
            #expect(left.isEmpty, "\(left)")
        }
        // Başka bir hata motora devredilmez; olmayan dosyada ad yoktur.
        #expect(await ServerFileName.names(for: [movie], proxy: nil, engine: engine,
                                           load: { _, _ in throw URLError(.cannotConnectToHost) }).isEmpty)
        #expect(naming.requestCount == 4)
        #expect(await ServerFileName.names(for: [naming.url("dl?id=404")], proxy: nil, engine: engine, load: blocked).isEmpty)
        // HEAD'i reddeden (405) ve adı HEAD'de vermeyen sunucu: ad yok, ikinci istek (GET) yok.
        for refusesHead in [true, false] {
            let silent = try NamingHTTPServer(files: ["film a.mkv": film], redirects: [:], dispositions: ["7": "film a.mkv"])
            silent.refusesHead = refusesHead
            silent.namesOnlyOnGet = !refusesHead
            try await silent.start()
            defer { silent.stop() }
            #expect(await ServerFileName.names(for: [silent.url("dl?id=7")], proxy: nil, engine: engine, load: blocked).isEmpty)
            #expect(silent.requestCount == 1, "HEAD 405: \(refusesHead)")
        }

        // Uygulamada: kural sunucunun verdiği adla seçilir; uymayan ad varsayılan klasöre iner.
        model.serverNameLoad = blocked
        let links = [try #require(LinkClassifier.classify(movie)), try #require(LinkClassifier.classify(document))]
        #expect(await model.add(links, directory: fixture.downloads, followsRules: true).isEmpty)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.filter { $0.source?.hasPrefix("http://127.0.0.1:\(naming.port)") == true && $0.status == .completed }.count == 2
        })
        #expect(try Data(contentsOf: movies.appendingPathComponent("film a.mkv")) == film)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("belge.pdf")) == paper)
        #expect(Self.names(movies) == ["film a.mkv"] && !Self.names(fixture.downloads).contains("film a.mkv"))
        #expect(model.appLog.entries.contains { $0.message == "Folder rule chose the download folder (aria2): video" })
    }

    static func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// Madde 71, gerçek transmission-daemon ve 127.0.0.1'deki bir gönderenle: .torrent dosyası (doğrudan eklemede) kuralın
    /// klasörüne iner ve oradaki aynı adlı dosyaya dokunulmaz ("ikisini de tut"); ekleme penceresindeki çok dosyalı torrent
    /// verisinin çoğunu tutan türün klasörüne; magnet, bilgisi gelince (veri yalnızca hazırlık klasörüne inmişken) kuralın
    /// klasörüne alınır. Eşi olmayan magnetin kaydı kararı saklar. Bütün dosyalar bayt bayt karşılaştırılır.
    @Test func torrentsAndMagnetsLandInTheirRuleFoldersByteForByte() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        let movies = fixture.root.appendingPathComponent("Movies", isDirectory: true)
        let images = fixture.root.appendingPathComponent("Disk Images", isDirectory: true)
        settings.folderRulesEnabled = true
        model.addFolderRule(kind: .video, folder: movies)
        model.addFolderRule(kind: .diskImage, folder: images)
        try bindAppTransmissionToLoopback(fixture)
        await model.launch()
        #expect(model.activeSandboxes[.transmission]?.allowsWriting(into: images) == true, "kural klasörü açılışta verildi")
        let seeder = try await LocalSeeder(root: fixture.root)
        defer { await seeder.stop() }

        // .torrent dosyası, doğrudan ekleme: kuralın klasöründe aynı adlı başka bir dosya var.
        let film = Self.pseudoRandom(count: 300_000, seed: 721)
        let users = Self.pseudoRandom(count: 300_000, seed: 722)
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        try users.write(to: movies.appendingPathComponent("film.mkv"))
        let filmTorrent = makeTorrent(name: "film.mkv", data: film)
        let filmHash = try TorrentNameAppTests.hash(of: filmTorrent)
        try await seeder.seed(filmTorrent, files: [("film.mkv", film)])
        try seeder.introduce(filmHash, to: model)
        let filmFile = fixture.root.appendingPathComponent("film.torrent")
        try filmTorrent.write(to: filmFile)
        #expect(await model.add([try #require(LinkClassifier.classify(filmFile.path))], directory: fixture.downloads, followsRules: true).isEmpty)
        let filmID = TransferID(engine: .transmission, native: filmHash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(filmID)?.status == .seeding })
        #expect(try Data(contentsOf: movies.appendingPathComponent("film 2.mkv")) == film)
        #expect(try Data(contentsOf: movies.appendingPathComponent("film.mkv")) == users, "kullanıcının dosyası olduğu gibi")
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("film.mkv").path))

        // Ekleme penceresi, çok dosyalı torrent: verinin çoğu disk görüntüsünde.
        let isoData = Self.pseudoRandom(count: 400_000, seed: 723)
        let readme = Data("Kurulum notları".utf8)
        let poster = Self.pseudoRandom(count: 50_000, seed: 724)
        let files = [("kurulum.iso", isoData), ("beni-oku.txt", readme), ("kapak.jpg", poster)]
        let (packTorrent, packHash) = makeMultiFileTorrent(name: "Paket", files: files)
        try await seeder.seed(packTorrent, files: files.map { ("Paket/" + $0.0, $0.1) })
        try seeder.introduce(packHash, to: model)
        let packFile = fixture.root.appendingPathComponent("paket.torrent")
        try packTorrent.write(to: packFile)
        model.beginAddTorrents([try #require(LinkClassifier.classify(packFile.path))])
        let pending = try #require(model.currentPendingTorrent)
        #expect(pending.destination == images && pending.folderRule?.kind == .diskImage)
        await model.addCurrentPendingTorrent()
        let packID = TransferID(engine: .transmission, native: packHash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(packID)?.status == .seeding })
        for (path, data) in files { #expect(try Data(contentsOf: images.appendingPathComponent("Paket/" + path)) == data, "\(path)") }

        // Magnet, ekleme penceresinden: klasör dosya listesi gelince seçilir.
        let clip = Self.pseudoRandom(count: 300_000, seed: 725)
        let clipTorrent = makeTorrent(name: "klip.mp4", data: clip)
        let clipHash = try TorrentNameAppTests.hash(of: clipTorrent)
        try await seeder.seed(clipTorrent, files: [("klip.mp4", clip)])
        try seeder.introduce(clipHash, to: model)
        model.open([try #require(URL(string: "magnet:?xt=urn:btih:\(clipHash)&dn=klip.mp4"))])
        let magnet = try #require(model.currentPendingTorrent)
        #expect(magnet.isMagnet && magnet.destination == fixture.downloads && magnet.automaticFolder != nil)
        await model.addCurrentPendingTorrent()
        let clipID = TransferID(engine: .transmission, native: clipHash)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(clipID)?.status == .seeding })
        #expect(try Data(contentsOf: movies.appendingPathComponent("klip.mp4")) == clip)
        #expect(model.records[clipID]?.directory.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == movies.standardizedFileURL.path)
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("klip.mp4").path))
        #expect(model.appLog.entries.contains { $0.message == "Folder rule chose the download folder (transmission): video" })
        #expect(await waitUntil(model, timeout: 5) { TorrentNameAppTests.names(model.torrentStagingDirectory).isEmpty })

        // Eşi olmayan magnet (doğrudan ekleme): karar dosya listesine kadar kayıtta saklanır (yeniden açılışta da).
        let lonely = "magnet:?xt=urn:btih:00112233445566778899aabbccddeeff00112233&dn=yalniz.mkv"
        #expect(await model.add([try #require(LinkClassifier.classify(lonely))], directory: fixture.downloads, followsRules: true).isEmpty)
        let lonelyID = TransferID(engine: .transmission, native: "00112233445566778899aabbccddeeff00112233")
        #expect(model.records[lonelyID]?.nameCheck?.followsFolderRules == true)
        // Seçilen klasörle eklenen magnet kurala bakmaz.
        let chosen = "magnet:?xt=urn:btih:ffeeddccbbaa99887766554433221100ffeeddcc&dn=secilen.mkv"
        #expect(await model.add([try #require(LinkClassifier.classify(chosen))], directory: fixture.downloads, followsRules: false).isEmpty)
        #expect(model.records[TransferID(engine: .transmission, native: "ffeeddccbbaa99887766554433221100ffeeddcc")]?.nameCheck?.followsFolderRules == false)
    }

    /// Madde 71, gerçek rclone ve yerel bir `alias` sunucusuyla: tarayıcıdan İndir, dosyaları adlarıyla kuralın klasörüne,
    /// öbürlerini ve klasörleri varsayılan klasöre indirir; kural klasöründe aynı adlı dosya varsa sorulur ve "ikisini de
    /// tut" orada uygulanır; Şuraya İndir… kurala bakmaz. Bütün dosyalar bayt bayt karşılaştırılır.
    @Test func serverDownloadsFollowRulesByTheFileName() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        let movies = fixture.root.appendingPathComponent("Movies", isDirectory: true)
        settings.folderRulesEnabled = true
        model.addFolderRule(kind: .video, folder: movies)
        await model.launch()
        let server = fixture.root.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Dizi"), withIntermediateDirectories: true)
        let film = Self.pseudoRandom(count: 250_000, seed: 731)
        let book = Self.pseudoRandom(count: 120_000, seed: 732)
        let episode = Self.pseudoRandom(count: 90_000, seed: 733)
        try film.write(to: server.appendingPathComponent("film.mkv"))
        try book.write(to: server.appendingPathComponent("kitap.pdf"))
        try episode.write(to: server.appendingPathComponent("Dizi/bolum.mkv"))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 3 })

        model.download(try #require(model.mainBrowser.browser?.entries))
        #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.engine == .rclone && $0.status == .completed }.count == 3 })
        #expect(try Data(contentsOf: movies.appendingPathComponent("film.mkv")) == film)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("kitap.pdf")) == book)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("Dizi/bolum.mkv")) == episode, "klasörler varsayılan klasöre")
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("film.mkv").path))
        #expect(model.appLog.entries.contains { $0.message == "Folder rule chose the download folder (rclone): video" })

        // Aynı ad kuralın klasöründe: sorulur, "ikisini de tut" orada.
        let filmEntry = try #require(model.mainBrowser.browser?.entries.first { $0.name == "film.mkv" })
        model.download([filmEntry])
        let request = try #require(model.mainBrowser.sameNameRequest)
        #expect(request.conflicts == ["film.mkv"] && request.ruleFolders[filmEntry.path] == movies.standardizedFileURL)
        model.resolveSameName(request, choice: .keepBoth)
        #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.engine == .rclone && $0.status == .completed }.count == 4 })
        #expect(try Data(contentsOf: movies.appendingPathComponent("film 2.mkv")) == film)
        #expect(try Data(contentsOf: movies.appendingPathComponent("film.mkv")) == film)

        // Şuraya İndir… (seçilen klasör) kurala bakmaz.
        let chosen = fixture.root.appendingPathComponent("Seçilen", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        model.download([filmEntry], to: chosen)
        #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.engine == .rclone && $0.status == .completed }.count == 5 })
        #expect(try Data(contentsOf: chosen.appendingPathComponent("film.mkv")) == film)
        #expect(Self.names(movies) == ["film 2.mkv", "film.mkv"])
    }
}
