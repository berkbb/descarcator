// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 534: tarayıcıdaki sunucu işlerinin ilerleme kartı ve bitiş bildirimi. Uygulama modeli, gerçek rclone ve yerel
/// `rclone serve ftp`. `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// FTP sunucusunda silinen klasör iş sürerken ilerleme kartında görünür (kaçıncı öğe, silinen dosya sayısı); bitince liste
    /// yenilenir, balon çıkar ve iş uzun sürdüyse macOS bildirimi gelir. Kısa işte yalnızca balon çıkar. Eskiden silme
    /// sessizdi: ne ilerleme ne bitiş haberi vardı.
    @Test func deletingOnAServerShowsProgressAndReportsWhenDone() async throws {
        try #require(allEnginesAvailable)
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        // Kart hemen görünsün ve her iş "uzun" sayılsın.
        model.browserActivityDelay = .zero
        model.browserActivityNotifyAfter = .zero
        await model.launch()

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        let folder = served.appendingPathComponent("eski/alt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileCount = 120
        for index in 0..<fileCount {
            try Data("x".utf8).write(to: (index % 2 == 0 ? folder : folder.deletingLastPathComponent()).appendingPathComponent("dosya-\(index).txt"))
        }
        for name in ["tek.txt", "kalan.txt", "son.txt"] { try Data(name.utf8).write(to: served.appendingPathComponent(name)) }
        let port = try await fixture.serveFTP(served, keepsFolderCache: true).port
        try await model.saveConnection(ConnectionDraft(name: "sunucu", profile: .ftp, values: [.host: "127.0.0.1", .port: String(port)],
                                                       isAnonymous: true), mode: .new)
        #expect(await Self.browse(model, "sunucu", path: "") { model.mainBrowser.browser?.entries.count == 4 })
        func entry(_ name: String) throws -> RemoteEntry { try #require(model.mainBrowser.browser?.entries.first { $0.name == name }) }
        func names() -> [String] { (model.mainBrowser.browser?.entries.map(\.name) ?? []).sorted() }

        // İş sürerken kartta görünen iş (testin yenileme aralığı onu kaçırabilir; ayrı bir görev sık bakar).
        var shown: BrowserActivity?
        let sampler = Task {
            while !Task.isCancelled {
                if shown == nil { shown = model.mainBrowser.activities.first }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { sampler.cancel() }

        // Bir klasör ve bir dosya: iki öğe.
        model.requestDeleteRemote([try entry("eski"), try entry("tek.txt")])
        let confirm = try #require(model.alert?.action)
        model.alert = nil
        confirm()
        #expect(await waitUntil(model, timeout: 60) { names() == ["kalan.txt", "son.txt"] && model.mainBrowser.activities.isEmpty })
        let activity = try #require(shown, "iş sürerken ilerleme kartında görünmeli")
        #expect(activity.kind == .deleting && activity.total == 2 && activity.done == 2)
        // rclone FTP'de klasörün dosyalarını tek tek siler ve sayar.
        #expect(activity.files == fileCount)
        #expect(!FileManager.default.fileExists(atPath: served.appendingPathComponent("eski").path))
        let deletedTwo = settings.t(.toastDeletedRemote, 2)
        #expect(model.shownToasts.last == deletedTwo)
        #expect(notifications.map(\.body) == [deletedTwo] && notifications.first?.title == "sunucu")

        // Kısa iş: balon çıkar, macOS bildirimi gelmez.
        model.browserActivityNotifyAfter = .seconds(600)
        model.requestDeleteRemote([try entry("son.txt")])
        let confirmAgain = try #require(model.alert?.action)
        model.alert = nil
        confirmAgain()
        #expect(await waitUntil(model, timeout: 30) { names() == ["kalan.txt"] })
        #expect(model.shownToasts.last == settings.t(.toastDeletedRemote, 1))
        #expect(notifications.count == 1)
        #expect(model.alert == nil, "hata yok")

        // Kartın metinleri.
        let sample = BrowserActivity(kind: .deleting, total: 3, item: "eski")
        sample.done = 1
        sample.files = 5
        #expect(BrowserActivityCard.title(sample, settings: settings) == settings.t(.activityDeleting, "eski"))
        #expect(BrowserActivityCard.detail(sample, settings: settings)
            == settings.t(.activityItems, 2, 3) + " · " + settings.t(.activityDeletedFiles, 5))
        #expect(sample.fraction == 1.0 / 3.0)
        let single = BrowserActivity(kind: .renaming, total: 1, item: "a.txt")
        #expect(single.fraction == nil && BrowserActivityCard.detail(single, settings: settings) == nil)
    }

    /// Büyük bir klasör silinirken tarayıcı kilitlenmez: başka bir klasöre girilir ve listesi, silme bitmeden gelir.
    @Test func theBrowserStaysUsableWhileAFolderIsBeingDeleted() async throws {
        try #require(allEnginesAvailable)
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        model.browserActivityDelay = .zero
        await model.launch()

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        let big = served.appendingPathComponent("buyuk", isDirectory: true)
        let other = served.appendingPathComponent("oteki", isDirectory: true)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for index in 0..<3_000 { try Data("x".utf8).write(to: big.appendingPathComponent("dosya-\(index).txt")) }
        try Data("y".utf8).write(to: other.appendingPathComponent("not.txt"))
        let port = try await fixture.serveFTP(served, keepsFolderCache: true).port
        try await model.saveConnection(ConnectionDraft(name: "sunucu", profile: .ftp, values: [.host: "127.0.0.1", .port: String(port)],
                                                       isAnonymous: true), mode: .new)
        #expect(await Self.browse(model, "sunucu", path: "") { model.mainBrowser.browser?.entries.count == 2 })

        model.requestDeleteRemote([try #require(model.mainBrowser.browser?.entries.first { $0.name == "buyuk" })])
        let confirm = try #require(model.alert?.action)
        model.alert = nil
        confirm()
        // Silme başladı (kartta); şimdi öteki klasöre girilir.
        var deleting = false
        for _ in 0..<2_000 where !deleting {
            deleting = model.mainBrowser.activities.first?.kind == .deleting
            if !deleting { try await Task.sleep(for: .milliseconds(5)) }
        }
        try #require(deleting, "silme sürerken yakalanmalı")
        model.navigate(to: "oteki")
        var listedWhileDeleting = false
        for _ in 0..<4_000 where !model.mainBrowser.activities.isEmpty {
            if model.mainBrowser.browser?.path == "oteki", model.mainBrowser.browser?.entries.map(\.name) == ["not.txt"] {
                listedWhileDeleting = true
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(listedWhileDeleting, "öteki klasörün listesi silme bitmeden gelmeli")
        #expect(await waitUntil(model, timeout: 120) { model.mainBrowser.activities.isEmpty })
        #expect(!FileManager.default.fileExists(atPath: big.path))
        #expect(model.alert == nil, "hata yok")
    }

    /// Yükleme sürerken tarayıcının kartı bu bağlantının aktarımını ilerlemesiyle gösterir; bitince kalkar. Eskiden yükleme
    /// yalnızca aktarım listesinde görünüyordu: tarayıcıda bitiş bildirimine kadar hiçbir şey yoktu.
    @Test func theBrowserShowsTransfersRunningOnItsConnection() async throws {
        try #require(allEnginesAvailable)
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        // Yavaş yükleme: sürerken görülebilsin.
        fixture.settings.uploadLimitKB = 300
        await model.launch()

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let port = try await fixture.serveFTP(served, keepsFolderCache: true).port
        try await model.saveConnection(ConnectionDraft(name: "sunucu", profile: .ftp, values: [.host: "127.0.0.1", .port: String(port)],
                                                       isAnonymous: true), mode: .new)
        #expect(await Self.browse(model, "sunucu", path: "") { model.mainBrowser.browser != nil })
        #expect(model.browserTransferProgress(on: "sunucu") == nil)

        let local = fixture.root.appendingPathComponent("yuk.bin")
        let payload = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        try payload.write(to: local)
        _ = await model.requestUpload([local])?.value
        #expect(await waitUntil(model, timeout: 30) {
            guard let progress = model.browserTransferProgress(on: "sunucu"), let fraction = progress.fraction else { return false }
            return progress.count == 1 && fraction > 0 && fraction < 1
        })
        #expect(model.browserTransferProgress(on: "baska") == nil)
        #expect(await waitUntil(model, timeout: 90) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(model.browserTransferProgress(on: "sunucu") == nil)
        #expect(try Data(contentsOf: served.appendingPathComponent("yuk.bin")) == payload)
    }
}
