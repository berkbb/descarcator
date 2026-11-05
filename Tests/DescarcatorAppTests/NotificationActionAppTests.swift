// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
import UserNotifications
@testable import Descarcator
@testable import DescarcatorCore

/// Bildirim düğmeleri (madde 68): kategoriler, tıklamanın çözümü ve modeldeki işleri. Hiçbir test gerçek bildirim
/// göndermez ya da bildirim merkezine dokunmaz (`notificationSink`, `NotificationTap` doğrudan kurulur); dosyalar gerçek
/// uygulamalarda açılmaz ve Finder açılmaz (`openDownloaded`, `revealInFinder` kaydedilir).
@Suite @MainActor struct NotificationActionsTests {
    private static func settings(_ language: String) throws -> (AppSettings, () -> Void) {
        let store = try TestDefaults("DescarcatorNotificationActions")
        let defaults = store.defaults
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        return (settings, { store.remove() })
    }

    @Test(arguments: ["tr", "en", "ro"])
    func categoriesCarryTheLocalizedButtonsInTheBackground(language: String) throws {
        let (settings, cleanUp) = try Self.settings(language)
        defer { cleanUp() }
        let categories = NotificationActions.categories { settings.t($0) }
        #expect(Set(categories.map(\.identifier)) == ["descarcator.finished", "descarcator.failed", "descarcator.blocked", "descarcator.syncReminder"])
        let finished = try #require(categories.first { $0.identifier == NotificationActions.finishedCategory })
        let failed = try #require(categories.first { $0.identifier == NotificationActions.failedCategory })
        let blocked = try #require(categories.first { $0.identifier == NotificationActions.blockedCategory })
        // Madde 116: eşitlenmeyen çiftlerin hatırlatmasında Şimdi Eşitle.
        let reminder = try #require(categories.first { $0.identifier == NotificationActions.syncReminderCategory })
        #expect(reminder.actions.map(\.identifier) == ["descarcator.syncNow"] && reminder.actions.map(\.title) == [settings.t(.syncNow)])
        #expect(finished.actions.map(\.identifier) == ["descarcator.open", "descarcator.showInFinder"])
        #expect(finished.actions.map(\.title) == [settings.t(.notifyActionOpen), settings.t(.notifyActionShowInFinder)])
        #expect(failed.actions.map(\.identifier) == ["descarcator.retry"])
        #expect(failed.actions.map(\.title) == [settings.t(.notifyActionRetry)])
        // macOS klasöre yazdırmadı (madde 447): önce Gizlilik ayarları, sonra Yeniden Dene.
        #expect(blocked.actions.map(\.identifier) == ["descarcator.privacySettings", "descarcator.retry"])
        #expect(blocked.actions.map(\.title) == [settings.t(.openPrivacySettings), settings.t(.notifyActionRetry)])
        // Düğmeler uygulamayı öne getirmez, yıkıcı değildir, kilit gerektirmez; kapatma uygulamaya bildirilmez.
        for action in finished.actions + failed.actions + blocked.actions + reminder.actions {
            #expect(action.options == [])
            #expect(!action.title.isEmpty && !action.title.hasPrefix("notify") && !action.title.hasPrefix("open"))
        }
        #expect(finished.options == [] && failed.options == [] && blocked.options == [])
        if language == "en" {
            #expect(finished.actions.map(\.title) == ["Open", "Show in Finder"] && failed.actions.map(\.title) == ["Retry"])
            #expect(blocked.actions.map(\.title) == ["Open Privacy Settings", "Retry"])
        }
    }

    @Test func tapsResolveOnlyKnownButtonsOfTheirOwnCategory() {
        let id = TransferID(engine: .aria2, native: "2089b05ecca3d829")
        let info: [AnyHashable: Any] = ["transfer": id.description]
        let finished = NotificationActions.finishedCategory
        let failed = NotificationActions.failedCategory
        #expect(NotificationTap(actionIdentifier: UNNotificationDefaultActionIdentifier, category: finished, userInfo: info)
            == .body(transfer: id, volume: nil))
        #expect(NotificationTap(actionIdentifier: UNNotificationDefaultActionIdentifier, category: "", userInfo: ["volume": "sftp-acasa"])
            == .body(transfer: nil, volume: "sftp-acasa"))
        #expect(NotificationTap(actionIdentifier: UNNotificationDismissActionIdentifier, category: finished, userInfo: info) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: finished, userInfo: info) == .button(.open, id))
        #expect(NotificationTap(actionIdentifier: "descarcator.showInFinder", category: finished, userInfo: info) == .button(.showInFinder, id))
        #expect(NotificationTap(actionIdentifier: "descarcator.retry", category: failed, userInfo: info) == .button(.retry, id))
        #expect(NotificationTap(actionIdentifier: "descarcator.privacySettings", category: NotificationActions.blockedCategory, userInfo: info)
            == .button(.privacySettings, id))
        #expect(NotificationTap(actionIdentifier: "descarcator.privacySettings", category: failed, userInfo: info) == nil)
        // Kategorisine ait olmayan düğme, bilinmeyen düğme, kimliksiz ya da bozuk kimlikli bildirim: hiçbir şey yapılmaz.
        #expect(NotificationTap(actionIdentifier: "descarcator.retry", category: finished, userInfo: info) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: failed, userInfo: info) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: "", userInfo: info) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.delete", category: finished, userInfo: info) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: finished, userInfo: [:]) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: finished, userInfo: ["transfer": "aria2"]) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: finished, userInfo: ["transfer": 42]) == nil)
        #expect(NotificationTap(actionIdentifier: "descarcator.open", category: finished,
                                userInfo: ["path": "/Users/test/Downloads/a.bin"]) == nil)
    }
}

/// Modeldeki işler, motor olmadan (Hızlı Bakış'ın gerçek biçimli aktarımları ve dosyaları, `QuickLookFixture`).
@Suite @MainActor struct NotificationActionModelTests {
    private final class Seams {
        var opened: [URL] = []
        var revealed: [URL] = []
    }

    private static func model(_ fixture: QuickLookFixture, language: String = "tr", extra: [Transfer] = [])
        throws -> (AppModel, AppSettings, Seams, () -> Void) {
        let store = try TestDefaults("DescarcatorNotificationModel")
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        // Kendi günlüğü: paralel testlerin kayıtları karışmaz.
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let cleanUp = {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let seams = Seams()
        model.openDownloaded = { seams.opened.append($0) }
        model.revealInFinder = { seams.revealed.append($0) }
        model.injectForPreview(fixture.transfers + extra)
        return (model, settings, seams, cleanUp)
    }

    private func transfer(_ fixture: QuickLookFixture, _ name: String) throws -> Transfer {
        try #require(fixture.transfers.first { $0.name == name })
    }

    @Test func openAndShowInFinderUseTheFinishedItemOnly() async throws {
        let fixture = try QuickLookFixture()
        let (model, _, seams, cleanUp) = try Self.model(fixture)
        defer { cleanUp() }
        let report = try transfer(fixture, "raport.pdf")
        let film = try transfer(fixture, "film.mkv")
        let album = try transfer(fixture, "Album 2026")
        await model.handleNotificationTap(.button(.open, report.id))
        await model.handleNotificationTap(.button(.open, album.id))
        await model.handleNotificationTap(.button(.showInFinder, film.id))
        #expect(seams.opened == [fixture.items[report.id], fixture.items[album.id]])
        #expect(seams.revealed == [fixture.items[film.id]])
        #expect(model.toast == nil && model.selection.isEmpty)
        #expect(model.appLog.entries.filter { $0.message.hasPrefix("Notification button: ") }.map(\.message)
            == ["Notification button: open (rclone)", "Notification button: open (transmission)", "Notification button: show in Finder (transmission)"])
        // Günlükte yol ya da ad yok.
        for entry in model.appLog.entries where entry.message.hasPrefix("Notification button: ") {
            #expect(!(entry.message + (entry.detail ?? "")).contains(fixture.root.path) && !(entry.detail ?? "").contains("raport"))
        }
    }

    /// Açma, "İndirince aç"ın yolundan geçer: kod çalıştırabilen ya da riskli tür açılmaz, Finder'da gösterilmek üzere
    /// kısa bildirimle söylenir.
    @Test func openRefusesRiskyItemsLikeOpenAfterDownload() async throws {
        let fixture = try QuickLookFixture()
        let script = fixture.root.appendingPathComponent("Descarcari/kur.command")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        let risky = TransferRecord(id: TransferID(engine: .rclone, native: "0F7E4C1B-2D3A-4B5C-8D9E-1A2B3C4D5E6F"), name: "kur.command",
                                   status: .completed, direction: .download, source: "sftp-acasa:/srv/kur.command",
                                   directory: script.deletingLastPathComponent().path, localPath: script.path, totalBytes: 10,
                                   sawIncomplete: true).transfer
        let (model, settings, seams, cleanUp) = try Self.model(fixture, extra: [risky])
        defer { cleanUp() }
        #expect(OpenSafety.executableKind(of: script) != nil)
        await model.handleNotificationTap(.button(.open, risky.id))
        #expect(seams.opened.isEmpty)
        #expect(model.shownToasts.last == settings.t(.openAfterRisky, "kur.command"))
        #expect(model.toast?.revealURL == script.standardizedFileURL)
        // Finder'da Göster riskli öğeyi de gösterir (açmaz).
        await model.handleNotificationTap(.button(.showInFinder, risky.id))
        #expect(seams.revealed == [script.standardizedFileURL])
    }

    @Test(arguments: ["tr", "en", "ro"])
    func goneMovedAndUnfinishedTransfersOnlyShowAToast(language: String) async throws {
        let fixture = try QuickLookFixture()
        let (model, settings, seams, cleanUp) = try Self.model(fixture, language: language)
        defer { cleanUp() }
        // Silinen dosya: Hızlı Bakış'taki kısa bildirim.
        await model.handleNotificationTap(.button(.open, fixture.gone.id))
        #expect(model.shownToasts.last == settings.t(.toastItemMissing, "sters.iso"))
        model.toast = nil; model.shownToasts.removeAll()
        await model.handleNotificationTap(.button(.showInFinder, fixture.gone.id))
        #expect(model.shownToasts.last == settings.t(.toastItemMissing, "sters.iso"))
        // Süren indirme ve yükleme: bitmiş indirme değil; aktarım listede seçilir.
        await model.handleNotificationTap(.button(.open, fixture.running.id))
        #expect(model.shownToasts.last == settings.t(.toastNoticeNotFinished, "partial.iso"))
        #expect(model.selection == [fixture.running.id] && model.sidebarSelection == .filter(.all))
        await model.handleNotificationTap(.button(.showInFinder, fixture.upload.id))
        #expect(model.shownToasts.last == settings.t(.toastNoticeNotFinished, "prezentare.key"))
        // Listeden çıkmış aktarım.
        await model.handleNotificationTap(.button(.open, TransferID(engine: .aria2, native: "ffffffffffffffff")))
        #expect(model.shownToasts.last == settings.t(.toastNoticeGone))
        await model.handleNotificationTap(.button(.retry, TransferID(engine: .transmission, native: "0000000000000000000000000000000000000000")))
        #expect(model.shownToasts.last == settings.t(.toastNoticeGone))
        #expect(seams.opened.isEmpty && seams.revealed.isEmpty)
        #expect(settings.t(.toastNoticeGone) != "toastNoticeGone")
    }

    @Test func retryChecksTheCurrentStateFirst() async throws {
        let fixture = try QuickLookFixture()
        // Satırın Yeniden Dene göstermediği hatalı torrent (uygulamanın notuyla).
        let held = Transfer(id: TransferID(engine: .transmission, native: "7d2e9f1a3b4c5d6e7f8091a2b3c4d5e6f7a8b9c0"), name: "tutulan.iso",
                            status: .failed, errorMessage: "Permission denied (13)", noteKey: .waitingForFolderAccess)
        let (model, settings, seams, cleanUp) = try Self.model(fixture, extra: [held])
        defer { cleanUp() }
        #expect(AppModel.rowActions(for: held).toggle != .retry)
        let done = try transfer(fixture, "ubuntu-26.04.iso")
        await model.handleNotificationTap(.button(.retry, done.id))
        #expect(model.shownToasts.last == settings.t(.toastNoticeNotFailed, "ubuntu-26.04.iso"))
        #expect(model.selection == [done.id])
        await model.handleNotificationTap(.button(.retry, held.id))
        #expect(model.shownToasts.last == settings.t(.toastNoticeCannotRetry, "tutulan.iso"))
        #expect(model.selection == [held.id])
        // Hiçbir şey yeniden eklenmedi.
        #expect(model.transfers.count == fixture.transfers.count + 1 && model.records.isEmpty)
        #expect(seams.opened.isEmpty)
    }

    /// Bildirimin kendisine tıklamak eskisi gibidir: ana pencere, aktarım listedeyse seçili.
    @Test func tappingTheBodyKeepsSelectingTheTransfer() async throws {
        let fixture = try QuickLookFixture()
        let (model, _, seams, cleanUp) = try Self.model(fixture)
        defer { cleanUp() }
        let report = try transfer(fixture, "raport.pdf")
        model.sidebarSelection = .filter(.completed)
        await model.handleNotificationTap(.body(transfer: report.id, volume: nil))
        #expect(model.selection == [report.id] && model.sidebarSelection == .filter(.all))
        model.selection = []
        await model.handleNotificationTap(.body(transfer: TransferID(engine: .aria2, native: "ffffffffffffffff"), volume: nil))
        #expect(model.selection.isEmpty)
        // Bağlı olmayan birimin bildirimi ana pencereyi açar, başka bir şey yapmaz.
        await model.handleNotificationTap(.body(transfer: nil, volume: "sftp-acasa"))
        #expect(model.selection.isEmpty && model.toast == nil && seams.opened.isEmpty && seams.revealed.isEmpty)
    }

    /// Karantina işaretlemesi sürerken Aç önce onun bitmesini bekler: dosya hiçbir zaman işaretsiz açılmaz.
    @Test func openWaitsForThePendingQuarantine() async throws {
        let fixture = try QuickLookFixture()
        let (model, _, _, cleanUp) = try Self.model(fixture)
        defer { cleanUp() }
        let report = try transfer(fixture, "raport.pdf")
        var marked = false
        var markedWhenOpened: Bool?
        model.openDownloaded = { _ in markedWhenOpened = marked }
        model.quarantineTasks[report.id] = Task {
            try? await Task.sleep(for: .milliseconds(300))
            marked = true
        }
        await model.handleNotificationTap(.button(.open, report.id))
        #expect(markedWhenOpened == true)
    }
}

extension AppModelTests {
    /// Gerçek aria2 ve yerel sunucuyla (madde 68): bulunamayan dosya "başarısız" bildirimini Yeniden Dene ile gönderir,
    /// düğme aynı bağlantıyı yeniden ekler ve dosya baytı baytına iner; "bitti" bildirimi Aç ve Finder'da Göster taşır, Aç
    /// karantinadan sonra açar; taşınan dosya, artık başarısız olmayan ve listeden çıkmış aktarım yalnızca kısa bildirim
    /// verir. Bildirimler yalnızca aktarımın kimliğini taşır.
    @Test func notificationButtonsRetryOpenAndRevealARealDownload() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        var opened: [(url: URL, quarantined: Bool)] = []
        model.openDownloaded = { opened.append(($0, DownloadQuarantine.value(of: $0) != nil)) }
        var revealed: [URL] = []
        model.revealInFinder = { revealed.append($0) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        // Klasör önbelleği yok: sonradan yazılan dosya hemen sunulur.
        let (_, port) = try await fixture.serve(served, extra: ["--dir-cache-time", "0s"])
        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/belge.pdf"))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        let first = try #require(model.transfers.first { $0.engine == .aria2 })
        #expect(await waitUntil(model, timeout: 60) { model.transfer(first.id)?.status == .failed })
        let failure = try #require(notifications.last)
        #expect(failure == AppNotification(title: settings.t(.notifyFailedTitle), body: "belge.pdf", userInfo: ["transfer": first.id.description],
                                           playsSound: false, category: NotificationActions.failedCategory))

        // Dosya artık sunucuda: Yeniden Dene aynı bağlantıyı aynı klasöre yeniden ekler.
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        try payload.write(to: served.appendingPathComponent("belge.pdf"))
        await model.handleNotificationTap(.button(.retry, first.id))
        #expect(model.transfer(first.id) == nil)
        let retried = try #require(model.transfers.first { $0.engine == .aria2 && $0.name == "belge.pdf" })
        #expect(retried.source == link.text)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(retried.id)?.status == .completed })
        let file = fixture.downloads.appendingPathComponent("belge.pdf")
        #expect(try Data(contentsOf: file) == payload)
        let finished = try #require(notifications.last)
        #expect(finished == AppNotification(title: settings.t(.notifyFinishedTitle), body: "belge.pdf", userInfo: ["transfer": retried.id.description],
                                            playsSound: false, category: NotificationActions.finishedCategory))
        // Bildirimlerde yol, adres ya da gizli bilgi yok.
        for notification in notifications {
            #expect(Set(notification.userInfo.keys) == ["transfer"])
            #expect(!notification.userInfo.values.contains { $0.contains("/") || $0.contains("127.0.0.1") })
        }

        // Aç: karantinadan sonra; Finder'da Göster: dosyanın kendisi.
        model.toast = nil
        await model.handleNotificationTap(.button(.open, retried.id))
        #expect(opened.map(\.url) == [file.standardizedFileURL] && opened.first?.quarantined == true)
        await model.handleNotificationTap(.button(.showInFinder, retried.id))
        #expect(revealed == [file.standardizedFileURL])
        #expect(model.toast == nil)
        // Artık başarısız değil: Yeniden Dene bir şey eklemez.
        let count = model.transfers.count
        await model.handleNotificationTap(.button(.retry, retried.id))
        #expect(model.shownToasts.last == settings.t(.toastNoticeNotFailed, "belge.pdf"))
        #expect(model.transfers.count == count)
        // İlk bildirimin aktarımı yeniden eklenince listeden çıktı.
        await model.handleNotificationTap(.button(.retry, first.id))
        #expect(model.shownToasts.last == settings.t(.toastNoticeGone))

        // Taşınan dosya: açılmaz, gösterilmez, adıyla söylenir.
        let elsewhere = fixture.root.appendingPathComponent("baska", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: elsewhere.appendingPathComponent("belge.pdf"))
        model.toast = nil; model.shownToasts.removeAll()
        await model.handleNotificationTap(.button(.open, retried.id))
        #expect(model.shownToasts.last == settings.t(.toastItemMissing, "belge.pdf"))
        model.toast = nil; model.shownToasts.removeAll()
        await model.handleNotificationTap(.button(.showInFinder, retried.id))
        #expect(model.shownToasts.last == settings.t(.toastItemMissing, "belge.pdf"))
        #expect(opened.count == 1 && revealed.count == 1)
        #expect(model.records.values.filter { $0.name == "belge.pdf" }.count == 1)
    }
}
