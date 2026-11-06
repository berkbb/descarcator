// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Descarcator
@testable import DescarcatorCore

/// Launch Services'in sahtesi (madde 70): türler uzantılarıyla tanınır (Arhivar'ın bildirdiği türler onsuz bir Mac'te
/// dinamiktir). Hiçbir gerçek arama yapılmaz, hiçbir uygulama başlatılmaz.
final class ArchiveLookupStub: ArchiveAppLookup {
    static let arhivar = URL(fileURLWithPath: "/Applications/Arhivar.app")
    static let archiveUtility = URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Archive Utility.app")
    static let vlc = URL(fileURLWithPath: "/Applications/VLC.app")

    var arhivarInstalled: Bool
    /// Kurulu Arhivar'ın kimliği (1.5.2'den beri yenisi; ≤ 1.5.1 `net.babadogan.arhivar`, madde 440).
    var arhivarIdentifier: String
    var arhivarHandles: Set<String>
    var defaults: [String: URL]
    var names: [URL: String]
    private(set) var queries = 0

    init(arhivar: Bool = true, arhivarIdentifier: String = ArchiveApps.arhivarBundleIdentifier,
         arhivarHandles: Set<String> = ["zip", "gz", "7z", "rar"],
         defaults: [String: URL] = ["zip": archiveUtility, "gz": archiveUtility, "7z": archiveUtility, "rar": vlc],
         utilityName: String = "Archive Utility") {
        arhivarInstalled = arhivar
        self.arhivarIdentifier = arhivarIdentifier
        self.arhivarHandles = arhivarHandles
        self.defaults = defaults
        names = [Self.arhivar: "Arhivar", Self.archiveUtility: utilityName, Self.vlc: "VLC"]
    }

    func application(bundleIdentifier: String) -> URL? {
        queries += 1
        return bundleIdentifier == arhivarIdentifier && arhivarInstalled ? Self.arhivar : nil
    }

    func applications(toOpen type: UTType) -> [URL] {
        let ext = type.preferredFilenameExtension ?? ""
        return (defaults[ext].map { [$0] } ?? []) + (arhivarInstalled && arhivarHandles.contains(ext) ? [Self.arhivar] : [])
    }

    func defaultApplication(toOpen type: UTType) -> URL? { defaults[type.preferredFilenameExtension ?? ""] }
    func displayName(ofApplication url: URL) -> String { names[url] ?? "?" }

    func bundleIdentifier(ofApplication url: URL) -> String? {
        [Self.arhivar: arhivarIdentifier, Self.archiveUtility: "com.apple.archiveutility", Self.vlc: "org.videolan.vlc"][url]
    }
}

/// Uygulamaya verilenlerin kaydı: hiçbir şey açılmaz. Her çağrıda dosyaların o anki karantina işareti de yazılır.
@MainActor final class ArchiveHandoffRecorder {
    struct Call: Equatable {
        var kind: ArchiveAction.Kind
        var urls: [URL]
        var app: String
        var activates: Bool?
        var quarantined: [Bool]
        /// Madde 76: Arhivar'a penceresiz istekle verildi (Finder hizmeti değil).
        var background = false
    }

    var calls: [Call] = []
    var serviceTakes = true
    var openFails = false
    /// Madde 76: kurulu (sahte) Arhivar penceresiz isteği destekliyor mu; varsayılan hayır (Finder hizmeti sınanır).
    var backgroundSupported = false
    /// Penceresiz isteği alır mı (almazsa Finder hizmeti denenir).
    var backgroundTakes = true
    /// Gönderilen isteklerin kimlikleri, sırayla (sınamalar sonucu bu kimlikle verir).
    var requestIDs: [String] = []

    /// Arhivar'ın tercihi sorulan alanlar (bulunan uygulamanın kimliği).
    var replaceQueries: [String] = []

    func install(on model: AppModel, lookup: ArchiveLookupStub = ArchiveLookupStub(), replaces: Bool = false) {
        model.archiveLookup = lookup
        model.arhivarReplacesExisting = { [unowned self] identifier in
            replaceQueries.append(identifier)
            return replaces
        }
        model.arhivarExtractsInBackground = { [unowned self] app in app.isArhivar && backgroundSupported }
        model.sendArhivarExtractRequest = { [unowned self] urls, app, requestID in
            calls.append(Call(kind: .extractHere, urls: urls, app: app.name, activates: false,
                              quarantined: urls.map { DownloadQuarantine.value(of: $0) != nil }, background: true))
            guard backgroundTakes else { throw CocoaError(.featureUnsupported) }
            requestIDs.append(requestID)
        }
        model.performArchiveService = { [unowned self] urls, app in
            calls.append(Call(kind: .extractHere, urls: urls, app: app.name, activates: nil,
                              quarantined: urls.map { DownloadQuarantine.value(of: $0) != nil }))
            return serviceTakes
        }
        model.openWithApplication = { [unowned self] urls, app, activates in
            calls.append(Call(kind: .open, urls: urls, app: app.lastPathComponent, activates: activates,
                              quarantined: urls.map { DownloadQuarantine.value(of: $0) != nil }))
            if openFails { throw CocoaError(.fileReadNoPermission) }
        }
        model.openDownloaded = { [unowned self] url in
            calls.append(Call(kind: .open, urls: [url], app: "openDownloaded", activates: nil, quarantined: []))
        }
    }
}

/// Gerçek biçimli biten aktarımlar ve dosyaları (geçici klasörde): aria2 zip, gönderilen tek dosyalı torrent (.tar.gz),
/// rclone 7z, adı ".zip" ile biten çok dosyalı torrent klasörü, süren aria2 zip (`.aria2` ile), disk görüntüsü, dosyası
/// silinmiş zip ve adı gerçek uzantısını gizleyen zip.
@MainActor final class ArchiveFixture {
    let root: URL
    let downloads: URL
    let transfers: [Transfer]
    let zip: Transfer, tarball: Transfer, sevenZip: Transfer, folder: Transfer, running: Transfer, image: Transfer, gone: Transfer
    let deceptive: Transfer

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorArchives-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        downloads = root.appendingPathComponent("Descarcari", isDirectory: true)
        let downloads = downloads
        func write(_ name: String) throws {
            let url = downloads.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("PK\u{3}\u{4} not really".utf8).write(to: url)
        }
        for name in ["paket.zip", "kaynak.tar.gz", "yedek.7z", "Arsiv.zip/01.txt", "Arsiv.zip/02.txt", "yarim.zip", "yarim.zip.aria2",
                     "disk.dmg", "belge\u{202E}fdp.zip"] {
            try write(name)
        }
        func aria2(_ gid: String, _ state: String, _ file: String) -> Transfer {
            Aria2Mapper.transfer(from: [
                "gid": .string(gid), "status": .string(state), "totalLength": "16", "completedLength": .string(state == "complete" ? "16" : "4"),
                "downloadSpeed": .string(state == "active" ? "1000" : "0"), "uploadSpeed": "0", "connections": "1", "errorCode": "0",
                "dir": .string(downloads.path),
                "files": [["path": .string(downloads.appendingPathComponent(file).path), "length": "16", "completedLength": "16",
                           "selected": "true", "uris": [["uri": .string("https://example.invalid/\(file)"), "status": "used"]]]],
            ])!
        }
        func torrent(_ hash: String, _ code: Int, _ name: String, files: [String]) -> Transfer {
            TransmissionMapper.transfer(from: [
                "hashString": .string(hash), "name": .string(name), "status": .number(Double(code)), "error": 0, "errorString": "",
                "sizeWhenDone": 32, "leftUntilDone": 0, "percentDone": 1, "metadataPercentComplete": 1, "rateDownload": 0,
                "rateUpload": 0, "eta": -1, "uploadedEver": 0, "uploadRatio": 0, "peersConnected": 0, "downloadDir": .string(downloads.path),
                "addedDate": 1_792_800_000, "doneDate": 1_792_800_100, "downloadedEver": 32,
                "files": .array(files.map { ["name": .string($0), "length": 16, "bytesCompleted": 16] }),
            ])!
        }
        zip = aria2("70a1b2c3d4e5f601", "complete", "paket.zip")
        tarball = torrent("7a0e15763f722f23e98a29decdfae341b98d5301", 6, "kaynak.tar.gz", files: ["kaynak.tar.gz"])
        sevenZip = TransferRecord(id: TransferID(engine: .rclone, native: "7A0C9A35-1B2E-4F44-8C0B-3F7E9A2D1C55"), name: "yedek.7z",
                                  status: .completed, direction: .download, source: "sftp-acasa:/srv/yedek.7z", directory: downloads.path,
                                  localPath: downloads.appendingPathComponent("yedek.7z").path, totalBytes: 16, sawIncomplete: true).transfer
        folder = torrent("7a1b8d2f3e4c6b7a8d9e0f1a2b3c4d5e6f7a8b02", 0, "Arsiv.zip", files: ["Arsiv.zip/01.txt", "Arsiv.zip/02.txt"])
        running = aria2("70a1b2c3d4e5f603", "active", "yarim.zip")
        image = aria2("70a1b2c3d4e5f604", "complete", "disk.dmg")
        gone = aria2("70a1b2c3d4e5f605", "complete", "silindi.zip")
        deceptive = aria2("70a1b2c3d4e5f606", "complete", "belge\u{202E}fdp.zip")
        var list = [zip, tarball, sevenZip, folder, running, image, gone, deceptive]
        for index in list.indices { list[index].addedAt = Date(timeIntervalSince1970: 1_792_800_000 + Double(index)) }
        transfers = list
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ transfer: Transfer) -> URL { transfer.localPath!.standardizedFileURL }

    static func makeModel(_ language: String = "en") throws -> (AppModel, AppSettings, () -> Void) {
        let store = try TestDefaults("DescarcatorArchives")
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        settings.notifyOnFinish = false
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.notificationSink = { _ in }
        return (model, settings, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }
}

// MARK: - Menü

@Suite @MainActor struct ArchiveMenuTests {
    @Test(arguments: ["tr", "en", "ro"])
    func theMenuNamesTheResolvedAppInEveryLanguage(language: String) throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel(language)
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        model.injectForPreview(fixture.transfers)
        let titles: (Set<TransferID>) -> [String] = { model.archiveActions(for: $0).map(model.archiveActionTitle) }
        let expected: [String: (open: String, extract: String, utility: String)] = [
            "tr": ("Arhivar ile Aç", "Arhivar ile Buraya Çıkar", "Archive Utility ile Aç"),
            "en": ("Open in Arhivar", "Extract Here with Arhivar", "Open in Archive Utility"),
            "ro": ("Deschide în Arhivar", "Extrage aici cu Arhivar", "Deschide în Archive Utility"),
        ]
        let words = try #require(expected[language])
        #expect(settings.t(.menuOpenInApp, "Arhivar") == words.open)
        // Tek arşiv: Arhivar ile Aç ve Buraya Çıkar.
        #expect(titles([fixture.zip.id]) == [words.open, words.extract])
        // Seçim (listedeki sırayla): Arhivar'da birden çok arşivle yalnızca Buraya Çıkar; arşiv olmayanlar sayılmaz,
        // dosyası taşınan arşiv sayılır (tıklanınca söylenir).
        let all = Set(fixture.transfers.map(\.id))
        let actions = model.archiveActions(for: all)
        #expect(actions.map(\.kind) == [.extractHere])
        #expect(actions.first?.transfers == [fixture.zip.id, fixture.tarball.id, fixture.sevenZip.id, fixture.gone.id, fixture.deceptive.id])
        // Arşiv olmayan satırlar (disk görüntüsü, adı .zip olan torrent klasörü, süren indirme): menüde arşiv eylemi yok.
        for transfer in [fixture.image, fixture.folder, fixture.running] {
            #expect(model.archiveActions(for: [transfer.id]).isEmpty, "\(transfer.name)")
        }
        // Arhivar yok: türün varsayılan uygulaması, yalnızca Aç (hepsiyle); rar'ın varsayılanı VLC gibi başka bir uygulama da
        // adıyla gösterilir.
        model.archiveLookup = ArchiveLookupStub(arhivar: false)
        #expect(titles([fixture.zip.id]) == [words.utility])
        let fallback = model.archiveActions(for: all)
        #expect(fallback.count == 1 && fallback.first?.kind == .open && fallback.first?.transfers.count == 5)
        // Arhivar kurulu ama bu türü açmıyor: varsayılan uygulama.
        model.archiveLookup = ArchiveLookupStub(arhivarHandles: ["gz"])
        #expect(titles([fixture.zip.id]) == [words.utility])
        #expect(titles([fixture.tarball.id]) == [words.open, words.extract])
        // Hiçbir uygulama açmıyor: eylem gösterilmez.
        model.archiveLookup = ArchiveLookupStub(arhivar: false, defaults: [:])
        #expect(model.archiveActions(for: all).isEmpty)
        // Uygulamanın yerelleştirilmiş adı olduğu gibi konur.
        model.archiveLookup = ArchiveLookupStub(arhivar: false, utilityName: "Arşiv İzlencesi")
        #expect(titles([fixture.zip.id]).first?.contains("Arşiv İzlencesi") == true)
        #expect(recorder.calls.isEmpty)
    }

    @Test func resolutionIsCachedBrieflyAcrossRowsAndRenders() throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let lookup = ArchiveLookupStub()
        model.archiveLookup = lookup
        model.injectForPreview(fixture.transfers)
        for _ in 0..<20 { _ = model.archiveActions(for: [fixture.zip.id]) }
        #expect(lookup.queries == 1)
        // Önbellek eskiyince yeniden çözülür (o anki uygulama).
        model.archiveAppCache = model.archiveAppCache.mapValues { (resolvedAt: $0.resolvedAt.addingTimeInterval(-10), app: $0.app) }
        _ = model.archiveActions(for: [fixture.zip.id])
        #expect(lookup.queries == 2)
    }
}

// MARK: - Menü eylemleri

@Suite @MainActor struct ArchiveActionTests {
    @Test func extractHereHandsTheArchivesToArhivarInListOrderAfterTheQuarantine() async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        model.injectForPreview(fixture.transfers)
        // Karantina işaretlemesi sürerken tıklandı: önce o biter.
        let zipURL = fixture.url(fixture.zip)
        model.quarantineTasks[fixture.zip.id] = Task.detached {
            try? await Task.sleep(for: .milliseconds(300))
            _ = DownloadQuarantine.apply(to: zipURL, agent: "Descarcator", origin: nil)
        }
        let action = try #require(model.archiveActions(for: Set(fixture.transfers.map(\.id))).first)
        await model.performArchiveAction(action)
        #expect(recorder.calls.count == 1)
        let call = try #require(recorder.calls.first)
        #expect(call.kind == .extractHere && call.app == "Arhivar")
        #expect(call.urls == [zipURL, fixture.url(fixture.tarball), fixture.url(fixture.sevenZip)])
        #expect(call.quarantined.first == true, "zip karantinaya alındıktan sonra verildi")
        // Riskli ad (gerçek uzantısını gizleyen karakter) verilmez, Finder'da gösterilmek üzere söylenir; dosyası olmayan
        // arşiv de söylenir (son kısa bildirim riskli adınki).
        #expect(model.shownToasts.last == settings.t(.openAfterRisky, OpenSafety.visibleName(fixture.deceptive.name)))
        #expect(model.toast?.revealURL == fixture.url(fixture.deceptive))
        // Arşivlere dokunulmadı.
        for transfer in [fixture.zip, fixture.tarball, fixture.sevenZip] {
            #expect(try Data(contentsOf: fixture.url(transfer)) == Data("PK\u{3}\u{4} not really".utf8))
        }
        let entry = try #require(model.appLog.entries.last { $0.message.hasPrefix("Archives handed over") })
        #expect(entry.message == "Archives handed over: extract here with Arhivar, 3")
        #expect(!(entry.message + (entry.detail ?? "")).contains(fixture.root.path) && !(entry.detail ?? "").contains("paket"))
    }

    @Test func openUsesTheChosenAppAndReportsMovedItems() async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel("ro")
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        model.injectForPreview(fixture.transfers)
        // Arhivar ile Aç: tek arşiv, uygulama öne gelir.
        let open = try #require(model.archiveActions(for: [fixture.zip.id]).first { $0.kind == .open })
        await model.performArchiveAction(open)
        #expect(recorder.calls == [.init(kind: .open, urls: [fixture.url(fixture.zip)], app: "Arhivar.app", activates: true, quarantined: [false])])
        // Arhivar yok: varsayılan uygulama hepsini açar.
        recorder.calls = []
        model.archiveLookup = ArchiveLookupStub(arhivar: false)
        let fallback = try #require(model.archiveActions(for: [fixture.zip.id, fixture.sevenZip.id]).first)
        #expect(model.archiveActionTitle(fallback) == "Deschide în Archive Utility")
        await model.performArchiveAction(fallback)
        #expect(recorder.calls.map(\.urls) == [[fixture.url(fixture.zip), fixture.url(fixture.sevenZip)]])
        #expect(recorder.calls.first?.app == "Archive Utility.app")
        // Taşınan arşiv: hiçbir şey açılmaz, kısa bildirim.
        recorder.calls = []
        let goneAction = try #require(model.archiveActions(for: [fixture.gone.id]).first)
        await model.performArchiveAction(goneAction)
        #expect(recorder.calls.isEmpty)
        #expect(model.shownToasts.last == settings.t(.toastItemMissing, "silindi.zip"))
        // Menü açıkken dosya taşındı.
        let moving = try #require(model.archiveActions(for: [fixture.sevenZip.id]).first)
        try FileManager.default.moveItem(at: fixture.url(fixture.sevenZip), to: fixture.root.appendingPathComponent("yedek.7z"))
        await model.performArchiveAction(moving)
        #expect(recorder.calls.isEmpty && model.shownToasts.last == settings.t(.toastItemMissing, "yedek.7z"))
    }

    @Test(arguments: ["tr", "en", "ro"])
    func failuresAreToldInTheAppLanguage(language: String) async throws {
        let fixture = try ArchiveFixture()
        let (model, settings, cleanUp) = try ArchiveFixture.makeModel(language)
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        recorder.serviceTakes = false
        recorder.openFails = true
        model.injectForPreview(fixture.transfers)
        let actions = model.archiveActions(for: [fixture.zip.id])
        await model.performArchiveAction(try #require(actions.first { $0.kind == .extractHere }))
        #expect(model.shownToasts.last == settings.t(.toastArchiveServiceFailed, "Arhivar"))
        #expect(model.shownToasts.last?.components(separatedBy: "Arhivar").count == 3, "uygulama adı iki yerde")
        await model.performArchiveAction(try #require(actions.first { $0.kind == .open }))
        #expect(model.shownToasts.last == settings.t(.toastArchiveAppFailed, "Arhivar"))
        #expect(model.appLog.entries.filter { $0.level == .warning && $0.message.hasPrefix("Archives handed over") }.count == 2)
    }

    /// Madde 460: "Buraya Çıkar" hizmetinin ana iş parçacığını tuttuğu süre App Log'a yazılır, yolsuz; eşiğin (500 ms)
    /// üstünde uyarı. Sahte hizmet gerçek çağrı gibi ana iş parçacığını tutar; Arhivar açılmaz.
    @Test func extractHereLogsHowLongTheServiceBlocksWithoutPaths() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        model.injectForPreview(fixture.transfers)
        let action = try #require(model.archiveActions(for: [fixture.zip.id]).first { $0.kind == .extractHere })
        let durations = { model.appLog.entries.filter { $0.message.hasPrefix("Archive service call took") } }
        await model.performArchiveAction(action)
        let quick = try #require(durations().last)
        #expect(quick.level == .info && quick.message.hasSuffix(" ms for 1 archive(s)"))

        let blocking = AppModel.archiveServiceSlowMilliseconds + 50
        model.performArchiveService = { urls, _ in
            Thread.sleep(forTimeInterval: Double(blocking) / 1_000)
            return !urls.isEmpty
        }
        await model.performArchiveAction(action)
        #expect(durations().count == 2)
        let slow = try #require(durations().last)
        let milliseconds = try #require(Int(slow.message.dropFirst("Archive service call took ".count).prefix { $0.isNumber }))
        #expect(slow.level == .warning && milliseconds >= blocking)
        #expect(slow.message.hasSuffix("for 1 archive(s), over 500 ms on the main thread"))
        for entry in durations() {
            let text = entry.message + (entry.detail ?? "")
            #expect(!text.contains(fixture.root.path) && !text.contains("paket") && !text.contains("/"))
        }
    }

    @Test func theRealHandoffNeverRunsOutsideTheAppBundle() async throws {
        // Test süreci uygulama paketi değildir: gerçek çağrılar hiçbir uygulamayı açmadan başarısız olur.
        #expect(!WorkspaceArchiveHandoff.isAppBundle)
        let app = ArchiveApp(url: ArchiveLookupStub.arhivar, name: "Arhivar", bundleIdentifier: ArchiveApps.arhivarBundleIdentifier)
        #expect(!WorkspaceArchiveHandoff.extractHere([URL(fileURLWithPath: "/tmp/none.zip")], with: app))
        await #expect(throws: CocoaError.self) {
            try await WorkspaceArchiveHandoff.open([URL(fileURLWithPath: "/tmp/none.zip")], with: ArchiveLookupStub.arhivar, activates: false)
        }
        #expect(WorkspaceArchiveHandoff.serviceTitles(of: URL(fileURLWithPath: "/nonexistent/Arhivar.app")) == ["Extract Here with Arhivar"])
        // Madde 76: penceresiz istek de test sürecinde Info.plist okunmadan ve Apple olayı gönderilmeden reddedilir.
        #expect(await !WorkspaceArchiveHandoff.supportsBackgroundExtract(app))
        await #expect(throws: CocoaError.self) {
            try await WorkspaceArchiveHandoff.extractInBackground([URL(fileURLWithPath: "/tmp/none.zip")], with: app, requestID: "test")
        }
    }
}

// MARK: - İndirme bitince

@Suite @MainActor struct AutoExtractModelTests {
    /// Biten aktarımın yenilemesi: kayıt indiriliyor görünür, motor bitti der (`merge` → `complete`).
    private static func finish(_ model: AppModel, _ transfer: Transfer, record: ((inout TransferRecord) -> Void)? = nil) async {
        var running = TransferRecord(id: transfer.id, name: transfer.name, status: .downloading, direction: .download,
                                     source: transfer.source, directory: transfer.directory?.path, localPath: transfer.localPath?.path,
                                     totalBytes: transfer.totalBytes, sawIncomplete: true)
        record?(&running)
        model.records[transfer.id] = running
        model.merge(live: [transfer.id: transfer], liveEngines: [transfer.engine])
        // Karantina işaretlemesi ("İndirince aç" da onun içindedir) ve çıkarma biter.
        for task in Array(model.quarantineTasks.values) { await task.value }
        await model.waitForAutoExtractions()
    }

    @Test func aFinishedArchiveIsExtractedOnceAfterItsQuarantine() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        // Kapalıyken (varsayılan) hiçbir şey yapılmaz.
        await Self.finish(model, fixture.sevenZip)
        #expect(recorder.calls.isEmpty && model.records[fixture.sevenZip.id]?.archiveHandled == false)

        model.settings.extractArchivesWhenDone = true
        await Self.finish(model, fixture.zip)
        #expect(recorder.calls == [.init(kind: .extractHere, urls: [fixture.url(fixture.zip)], app: "Arhivar", activates: nil, quarantined: [true])])
        #expect(model.records[fixture.zip.id]?.archiveHandled == true && model.records[fixture.zip.id]?.quarantined == true)
        #expect(model.appLog.entries.contains { $0.message == "Archives extracted automatically: extract here with Arhivar, 1" })
        // Sonraki yenilemeler ve kaydın yeniden okunması (yeniden açılış) bir daha çıkarmaz.
        model.merge(live: [fixture.zip.id: fixture.zip], liveEngines: [.aria2])
        let saved = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(try #require(model.records[fixture.zip.id])))
        model.records[fixture.zip.id] = saved
        model.records[fixture.zip.id]?.status = .downloading
        model.records[fixture.zip.id]?.finishedAt = nil
        model.merge(live: [fixture.zip.id: fixture.zip], liveEngines: [.aria2])
        await model.waitForAutoExtractions()
        #expect(recorder.calls.count == 1)
        #expect(try Data(contentsOf: fixture.url(fixture.zip)) == Data("PK\u{3}\u{4} not really".utf8), "arşive dokunulmadı")
    }

    /// Madde 440: "Arhivar var olan öğelerin yerine yazar" bekçisi, bulunan Arhivar'ın kendi alanını okur (1.5.2'den beri
    /// `com.babadogantech.arhivar`). Alanlar `TestDefaults`'tır: Arhivar'ın gerçek tercihleri okunmaz, yazılmaz.
    @Test func theReplaceGuardReadsThePreferencesOfTheArhivarThatWasFound() async throws {
        let newDomain = try TestDefaults("DescarcatorArhivarNew"), oldDomain = try TestDefaults("DescarcatorArhivarOld")
        defer {
            newDomain.remove()
            oldDomain.remove()
        }
        let domains = ["com.babadogantech.arhivar": newDomain.defaults, "net.babadogan.arhivar": oldDomain.defaults]
        var asked: [String] = []
        let replaces: (String) -> Bool = { identifier in
            WorkspaceArchiveLookup.arhivarReplacesExisting(bundleIdentifier: identifier) { domain in
                asked.append(domain)
                return domains[domain]
            }
        }
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        newDomain.defaults.set("replace", forKey: "overwriteMode")
        oldDomain.defaults.set("rename", forKey: "overwriteMode")

        // Arhivar ≥ 1.5.2: kendi (yeni) alanı Replace diyor; eski alandaki Rename sayılmaz, çıkarılmaz.
        recorder.install(on: model)
        model.arhivarReplacesExisting = replaces
        let first = try ArchiveFixture()
        await Self.finish(model, first.zip)
        #expect(recorder.calls.isEmpty && asked == ["com.babadogantech.arhivar"])
        #expect(model.appLog.entries.contains { $0.message == "Automatic extraction skipped (aria2): Arhivar is set to replace existing items" })

        // Arhivar ≤ 1.5.1: kendi (eski) alanı Rename diyor; çıkarılır.
        asked = []
        recorder.install(on: model, lookup: ArchiveLookupStub(arhivarIdentifier: "net.babadogan.arhivar"))
        model.arhivarReplacesExisting = replaces
        let second = try ArchiveFixture()
        await Self.finish(model, second.zip)
        #expect(recorder.calls.map(\.kind) == [.extractHere] && asked == ["net.babadogan.arhivar"])

        // Yeni Arhivar henüz açılmadı (alanında değer yok): ilk açılışında eski alanın değerini aktaracak, o sayılır.
        newDomain.defaults.removeObject(forKey: "overwriteMode")
        oldDomain.defaults.set("replace", forKey: "overwriteMode")
        asked = []
        #expect(replaces("com.babadogantech.arhivar") && asked == ["com.babadogantech.arhivar", "net.babadogan.arhivar"])
        newDomain.defaults.set("rename", forKey: "overwriteMode")
        #expect(!replaces("com.babadogantech.arhivar"))
        // Eski Arhivar yeni alanı okumaz; Arhivar olmayan bir kimlik hiçbir alanı okumaz.
        newDomain.defaults.set("replace", forKey: "overwriteMode")
        oldDomain.defaults.set("rename", forKey: "overwriteMode")
        asked = []
        #expect(!replaces("net.babadogan.arhivar") && !replaces("com.apple.archiveutility") && asked == ["net.babadogan.arhivar"])
    }

    @Test func aSeedingTorrentIsExtractedOnlyWithArhivarAndNeverChanged() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        let before = try FileManager.default.attributesOfItem(atPath: fixture.url(fixture.tarball).path)
        await Self.finish(model, fixture.tarball)
        #expect(recorder.calls.map(\.kind) == [.extractHere] && recorder.calls.first?.urls == [fixture.url(fixture.tarball)])
        let after = try FileManager.default.attributesOfItem(atPath: fixture.url(fixture.tarball).path)
        #expect(after[.size] as? Int == before[.size] as? Int && after[.modificationDate] as? Date == before[.modificationDate] as? Date)

        // Arhivar yokken torrent varsayılan uygulamaya verilmez (Arşiv İzlencesi arşivi kendi ayarıyla taşıyabilir); aria2
        // indirmesi verilir (uygulama öne gelmez).
        let other = try ArchiveFixture()
        recorder.calls = []
        recorder.install(on: model, lookup: ArchiveLookupStub(arhivar: false))
        await Self.finish(model, other.tarball)
        await Self.finish(model, other.zip)
        #expect(recorder.calls == [.init(kind: .open, urls: [other.url(other.zip)], app: "Archive Utility.app", activates: false, quarantined: [true])])
        #expect(model.appLog.entries.contains { $0.message == "Automatic extraction skipped (transmission): torrents are extracted only with Arhivar" })
    }

    @Test func unsafeOrUnsuitableDownloadsAreNeverExtracted() async throws {
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()

        // Riskli ad, disk görüntüsü, "İndirince aç" istenen arşiv, çok parçalı arşivin ilk parçası.
        let fixture = try ArchiveFixture()
        recorder.install(on: model)
        await Self.finish(model, fixture.deceptive)
        await Self.finish(model, fixture.image)
        await Self.finish(model, fixture.sevenZip) { $0.openWhenDone = true }
        #expect(recorder.calls.map(\.app) == ["openDownloaded"], "yalnızca İndirince aç'ın kendi açması")
        #expect(model.records[fixture.image.id]?.archiveHandled == false && model.records[fixture.sevenZip.id]?.archiveHandled == false)
        #expect(model.appLog.entries.contains { $0.message.hasSuffix("the file could run code or hides its real extension") })

        // Arhivar var olan öğelerin yerine yazıyor: çıkarılmaz.
        recorder.calls = []
        recorder.install(on: model, replaces: true)
        let second = try ArchiveFixture()
        await Self.finish(model, second.zip)
        #expect(recorder.calls.isEmpty && model.records[second.zip.id]?.archiveHandled == true)
        #expect(model.appLog.entries.contains { $0.message == "Automatic extraction skipped (aria2): Arhivar is set to replace existing items" })
        #expect(recorder.replaceQueries == [ArchiveApps.arhivarBundleIdentifier])

        // Varsayılan uygulama arşivleri çıkaran bir uygulama değil (rar için VLC): çıkarılmaz.
        recorder.install(on: model, lookup: ArchiveLookupStub(arhivar: false))
        let rar = second.downloads.appendingPathComponent("film.rar")
        try Data("Rar!".utf8).write(to: rar)
        let film = TransferRecord(id: TransferID(engine: .rclone, native: "7A0C9A35-1B2E-4F44-8C0B-3F7E9A2D1C99"), name: "film.rar",
                                  status: .completed, direction: .download, directory: second.downloads.path, localPath: rar.path,
                                  totalBytes: 4, sawIncomplete: true).transfer
        await Self.finish(model, film)
        #expect(recorder.calls.isEmpty)
        #expect(model.appLog.entries.contains { $0.message.hasSuffix("the default app for this type is not one that extracts archives") })
    }

    @Test func checksumMismatchMovedItemsAndMissingQuarantineAreSkipped() async throws {
        let first = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)

        // Özeti uymayan aria2 indirmesi hatalı biter: `complete` hiç çalışmaz, çıkarılmaz (karantina yine yapılır).
        var mismatch = first.zip
        mismatch.status = .failed
        mismatch.noteKey = .checksumMismatch
        await Self.finish(model, mismatch) { $0.expectedChecksum = ExpectedChecksum(algorithm: .sha256, digest: String(repeating: "a", count: 64)) }
        #expect(recorder.calls.isEmpty && model.records[mismatch.id]?.archiveHandled == false)
        #expect(model.records[mismatch.id]?.note == .checksumMismatch)

        // Doğrudan karar: aynı kurallar her durumda (dosyaları henüz işaretlenmemiş yeni bir klasörde).
        let fixture = try ArchiveFixture()
        model.injectForPreview(fixture.transfers)
        model.records[fixture.zip.id] = TransferRecord(id: fixture.zip.id, name: "paket.zip", status: .completed, localPath: fixture.url(fixture.zip).path,
                                                       quarantined: true, sawIncomplete: true)
        #expect(model.autoExtractTarget(fixture.zip.id) == .failure(.notQuarantined), "işaret dosyada gerçekten yok")
        _ = DownloadQuarantine.apply(to: fixture.url(fixture.zip), agent: "Descarcator", origin: nil)
        #expect(model.autoExtractTarget(fixture.zip.id) == .success(.init(url: fixture.url(fixture.zip), app: try #require(model.archiveApp(for: fixture.url(fixture.zip))))))
        model.records[fixture.zip.id]?.note = .checksumMismatch
        #expect(model.autoExtractTarget(fixture.zip.id) == .failure(.checksumMismatch))
        model.records[fixture.zip.id]?.note = nil
        try FileManager.default.moveItem(at: fixture.url(fixture.zip), to: fixture.root.appendingPathComponent("paket.zip"))
        #expect(model.autoExtractTarget(fixture.zip.id) == .failure(.itemMissing))
        model.records[fixture.running.id] = TransferRecord(id: fixture.running.id, name: "yarim.zip", status: .downloading, quarantined: true)
        #expect(model.autoExtractTarget(fixture.running.id) == .failure(.notFinished))
        #expect(model.autoExtractTarget(TransferID(engine: .aria2, native: "ffffffffffffffff")) == .failure(.transferGone))
        model.records[fixture.tarball.id] = TransferRecord(id: fixture.tarball.id, name: "kaynak.tar.gz", status: .seeding, quarantined: true)
        model.archiveLookup = ArchiveLookupStub(arhivar: false, defaults: [:])
        _ = DownloadQuarantine.apply(to: fixture.url(fixture.tarball), agent: "Descarcator", origin: nil)
        #expect(model.autoExtractTarget(fixture.tarball.id) == .failure(.noApp))
        model.settings.extractArchivesWhenDone = false
        #expect(model.autoExtractTarget(fixture.tarball.id) == .failure(.settingOff))
        #expect(recorder.calls.isEmpty)
    }

    @Test func extractionWaitsForTheQuarantineTask() async throws {
        let fixture = try ArchiveFixture()
        let (model, _, cleanUp) = try ArchiveFixture.makeModel()
        defer { cleanUp() }
        model.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        model.injectForPreview(fixture.transfers)
        model.records[fixture.sevenZip.id] = TransferRecord(id: fixture.sevenZip.id, name: "yedek.7z", status: .completed,
                                                            localPath: fixture.url(fixture.sevenZip).path, quarantined: true, sawIncomplete: true)
        let url = fixture.url(fixture.sevenZip)
        model.quarantineTasks[fixture.sevenZip.id] = Task.detached {
            try? await Task.sleep(for: .milliseconds(400))
            _ = DownloadQuarantine.apply(to: url, agent: "Descarcator", origin: nil)
        }
        await model.autoExtract(fixture.sevenZip.id)
        #expect(recorder.calls.map(\.quarantined) == [[true]])
    }
}

// MARK: - Düzen

/// Ayarlar › Aktarımlar › İndirme bitince, yeni "Arşivleri çıkar" satırıyla: her dilde Ayarlar penceresinin genişliğinde ve
/// daha darda (gruplu Form'a yükseklik verilir; her dil tek alt süreçte, reflexion episode 45).
@Suite struct ArchiveLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func finishActionsWithTheArchiveSwitchLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runFinishActions(language: language, widths: [460, 520, 600]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    static func runFinishActions(language: String, widths: [Int]) -> Int32 {
        withLogModel(language: language) { _, settings in
            for enabled in [false, true] {
                settings.extractArchivesWhenDone = enabled
                settings.notifyOnFinish = enabled
                for width in widths {
                    let view = AnyView(Form { FinishActionsSection(settings: settings) }.formStyle(.grouped))
                    let code = fitsWidth(view, width: width, height: 700, minimumHeight: 200,
                                         name: "\(language)-settings-finish-archives-\(enabled)-\(width)")
                    if code != 0 { return code }
                }
            }
            return 0
        }
    }
}

// MARK: - Gerçek aria2 ile

extension AppModelTests {
    /// Madde 70, gerçek aria2 ve yerel sunucuyla: biten zip bir kez, karantina işaretinden sonra Arhivar'ın Buraya Çıkar'ına
    /// verilir (kayıt edilir, hiçbir uygulama açılmaz); sonraki yenilemelerde ve yeniden açılışta bir daha verilmez; arşivin
    /// baytları değişmez. Aynı oturumda inen disk görüntüsü verilmez.
    @Test func aRealDownloadIsExtractedOnceAlsoAcrossRelaunch() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.extractArchivesWhenDone = true
        let recorder = ArchiveHandoffRecorder()
        recorder.install(on: model)
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let bytes = Self.pseudoRandom(count: 900_000, seed: 701)
        try bytes.write(to: served.appendingPathComponent("pachet.zip"))
        try bytes.write(to: served.appendingPathComponent("imagine.dmg"))
        let (_, port) = try await fixture.serve(served)
        for name in ["pachet.zip", "imagine.dmg"] {
            #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/\(name)"))], directory: fixture.downloads).isEmpty)
        }
        let zipID = try #require(model.transfers.first { $0.name == "pachet.zip" }?.id)
        let dmgID = try #require(model.transfers.first { $0.name == "imagine.dmg" }?.id)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfer(zipID)?.status == .completed && model.transfer(dmgID)?.status == .completed
        })
        await model.waitForAutoExtractions()
        let zip = fixture.downloads.appendingPathComponent("pachet.zip").standardizedFileURL
        #expect(recorder.calls == [.init(kind: .extractHere, urls: [zip], app: "Arhivar", activates: nil, quarantined: [true])])
        #expect(model.records[zipID]?.archiveHandled == true && model.records[dmgID]?.archiveHandled == false)
        for _ in 0..<3 { await model.refresh() }
        await model.waitForAutoExtractions()
        #expect(recorder.calls.count == 1)
        #expect(try Data(contentsOf: zip) == bytes)
        #expect(!FileManager.default.fileExists(atPath: zip.path + ".aria2"))
        await model.prepareForTermination()

        // Yeniden açılış: kayıt bitmiş, çıkarma kararı kayıtla saklanmış; bir daha verilmez.
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        let again = ArchiveHandoffRecorder()
        again.install(on: second)
        await second.launch()
        #expect(second.records[zipID]?.archiveHandled == true && second.transfer(zipID)?.status == .completed)
        for _ in 0..<3 { await second.refresh() }
        await second.waitForAutoExtractions()
        #expect(again.calls.isEmpty)
        #expect(try Data(contentsOf: zip) == bytes)
    }
}
