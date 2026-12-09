// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 116 modelde, motor olmadan ve donmuş saatle: elle çalışan çiftlerin hatırlatması (bir bildirim, günde bir kez,
/// diski takılınca), menü çubuğu satırının çiftleri ve Şimdi Eşitle düğmesinin çözümü. Gerçek bildirim gönderilmez
/// (`notificationSink`); "disk" sahte bağlama tablosundaki bir yoldur (`FakeDiskProbe`), gerçek bir birime dokunulmaz.
@Suite @MainActor struct SyncReminderModelTests {
    static let day: TimeInterval = 86_400

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_793_000_000)
    }

    @Test func overduePairsAreRemindedOnceADayAndWhenTheirDiskIsConnected() async throws {
        let store = try TestDefaults("DescarcatorSyncReminder")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        #expect(settings.syncReminderDays == 7, "7 days by default")
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let clock = Clock()
        model.clock = { clock.now }
        model.activateApp = {}
        let probe = FakeDiskProbe()
        let disk = "/Volumes/DescFakeSync-\(UUID().uuidString.prefix(6))"
        model.diskProbe = probe
        model.refreshDiskMounts()
        let box = NotificationBox()
        model.notificationSink = { box.items.append($0) }
        model.engineStates[.rclone] = .running(version: "v1.75.2")

        func pair(_ local: String, interval: Int? = nil, daysAgo: Double) -> SyncPair {
            var pair = SyncPair(localPath: local, remote: "sftp-acasa", remotePath: "site", mode: .upload, intervalMinutes: interval,
                                hasBaseline: true, confirmed: true, createdAt: clock.now.addingTimeInterval(-90 * Self.day))
            pair.lastSuccess = clock.now.addingTimeInterval(-daysAgo * Self.day)
            return pair
        }
        let onMac = pair(support.appendingPathComponent("Site").path, daysAgo: 8)
        let onDisk = pair(disk + "/Foto", daysAgo: 10)
        let scheduled = pair(support.appendingPathComponent("Timed").path, interval: 60, daysAgo: 30)
        let recent = pair(support.appendingPathComponent("Recent").path, daysAgo: 2)
        model.syncPairs = [onMac, onDisk, scheduled, recent]

        // The disk is not connected: the pair on it is listed in the menu bar but notified only when the disk comes.
        model.remindOverdueSyncPairs()
        #expect(model.overdueSyncPairs == [onMac.id, onDisk.id])
        #expect(model.overdueSyncText == settings.t(.menuBarSyncOverdueMany, 2))
        try #require(box.items.count == 1)
        let first = box.items[0]
        #expect(first.category == NotificationActions.syncReminderCategory)
        #expect(first.title == settings.t(.notifySyncReminderTitle))
        #expect(first.body == settings.t(.notifySyncReminderOne, model.syncRunName(onMac), 8))
        #expect(first.userInfo == [NotificationActions.syncPairsKey: onMac.id.uuidString], "only identities, no paths")
        #expect(model.syncPair(onMac.id)?.lastReminded == clock.now && model.syncPair(onDisk.id)?.lastReminded == nil)
        #expect(model.syncPairStore.load().first { $0.id == onMac.id }?.lastReminded == clock.now, "saved with the pair")
        // The notification's Sync Now button resolves to the pair.
        let info: [AnyHashable: Any] = first.userInfo
        #expect(NotificationTap(actionIdentifier: NotificationButton.syncNow.rawValue, category: first.category ?? "", userInfo: info)
            == .syncNow([onMac.id]))
        #expect(NotificationTap(actionIdentifier: NotificationButton.syncNow.rawValue, category: NotificationActions.failedCategory,
                                userInfo: info) == nil)

        // Not twice the same day.
        model.remindOverdueSyncPairs()
        clock.now.addTimeInterval(23 * 3_600)
        model.remindOverdueSyncPairs()
        #expect(box.items.count == 1)

        // The disk is connected: its pair is reminded at once; the other waits for its day.
        probe.attach(disk, name: "Foto USB", uuid: "SYNC-REMINDER-UUID")
        model.refreshDiskMounts()
        model.remindOverdueSyncPairs()
        try #require(box.items.count == 2)
        #expect(box.items[1].userInfo == [NotificationActions.syncPairsKey: onDisk.id.uuidString])
        #expect(box.items[1].body == settings.t(.notifySyncReminderOne, model.syncRunName(onDisk), 10))

        // A day after its first reminder the pair on the Mac is due again; the disk's pair, reminded an hour ago, is not.
        clock.now.addTimeInterval(3_600)
        model.remindOverdueSyncPairs()
        try #require(box.items.count == 3)
        #expect(box.items[2].userInfo == [NotificationActions.syncPairsKey: onMac.id.uuidString])
        // Two days later both are due: one notification for the two.
        clock.now.addTimeInterval(2 * Self.day)
        model.remindOverdueSyncPairs()
        try #require(box.items.count == 4)
        #expect(box.items[3].body == settings.t(.notifySyncReminderMany, 2, model.syncRunName(onMac) + ", " + model.syncRunName(onDisk)))
        #expect(box.items[3].userInfo == [NotificationActions.syncPairsKey: onMac.id.uuidString + "," + onDisk.id.uuidString])

        // A pair that is gone: Sync Now says so and starts nothing.
        await model.handleNotificationTap(.syncNow([UUID()]))
        #expect(model.shownToasts.last == settings.t(.toastNoticeSyncPairGone))
        #expect(model.records.isEmpty)

        // Off: no line, no reminder.
        settings.syncReminderDays = 0
        clock.now.addTimeInterval(3 * Self.day)
        model.remindOverdueSyncPairs()
        #expect(model.overdueSyncPairs.isEmpty && model.overdueSyncText == nil && box.items.count == 4)
    }

    /// Madde 527: çalışması duraklatılmış çift "duraklatıldı" görünür, hatırlatılır, kendiliğinden yeni çalışma almaz ve
    /// kaldırılmaz (nedeni söylenir); Şimdi Eşitle o çalışmayı sürdürür, ikinci bir çalışma başlatmaz. Motor yok: rclone
    /// "çalışıyor" görünür ama istemcisi yoktur, sıradaki çalışma başlamaz.
    @Test func pausedRunKeepsItsPairUsableAndSyncNowResumesIt() async throws {
        let store = try TestDefaults("DescarcatorPausedSyncRun")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let clock = Clock()
        model.clock = { clock.now }
        model.activateApp = {}
        let box = NotificationBox()
        model.notificationSink = { box.items.append($0) }
        model.engineStates[.rclone] = .running(version: "v1.75.2")

        let local = support.appendingPathComponent("Site", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        var pair = SyncPair(localPath: local.path, remote: "sftp-acasa", remotePath: "site", mode: .upload, intervalMinutes: nil,
                            hasBaseline: true, confirmed: true, createdAt: clock.now.addingTimeInterval(-90 * Self.day))
        pair.lastSuccess = clock.now.addingTimeInterval(-8 * Self.day)
        model.syncPairs = [pair]
        let run = SyncRun.make(pair, backups: support.appendingPathComponent("Backups"), links: support.appendingPathComponent("Links"),
                               workdir: support.appendingPathComponent("Work"))
        let id = TransferID(engine: .rclone, native: UUID().uuidString)
        model.insertRecord(TransferRecord(
            id: id, name: model.syncRunName(pair), status: .paused, direction: .upload, source: pair.remoteFs, directory: pair.localPath,
            rclone: RcloneSpec(srcFs: pair.localPath, srcRemote: nil, dstFs: pair.remoteFs, dstRemote: nil, isDirectory: true, sync: run)))
        model.rebuildTransfers()

        // Duraklatılmış görünür ve hatırlatılır.
        #expect(model.pausedSyncRun(pair.id) == id && model.activeSyncRun(pair.id) == id)
        #expect(model.syncStatusText(pair) == settings.t(.syncStatusPaused))
        model.remindOverdueSyncPairs()
        #expect(model.overdueSyncPairs == [pair.id])
        #expect(box.items.count == 1 && box.items.first?.userInfo == [NotificationActions.syncPairsKey: pair.id.uuidString])

        // Kendiliğinden yeni çalışma yok; çift kaldırılmaz, nedeni söylenir.
        await model.enqueueSyncRun(pair.id)
        #expect(model.records.count == 1)
        model.requestRemoveSyncPair(pair.id)
        #expect(model.alert?.message == settings.t(.syncErrorPausedRun) && model.alert?.action == nil)
        model.alert = nil
        #expect(model.syncPair(pair.id) != nil)

        // Şimdi Eşitle duraklatılmış çalışmayı sürdürür (sıraya girer); ikinci basış yeni çalışma başlatmaz.
        model.syncNow(pair.id)
        #expect(await waitUntil(model, timeout: 10) { model.records[id]?.status == .queued })
        #expect(model.pausedSyncRun(pair.id) == nil && model.syncStatusText(pair) == settings.t(.syncStatusRunning))
        model.syncNow(pair.id)
        #expect(model.shownToasts.last == settings.t(.syncErrorRunning))
        #expect(model.records.count == 1 && model.activeSyncRun(pair.id) == id)
    }
}

/// Yeni ayar satırları ve menü çubuğu satırı (madde 116, 119) tr/en/ro'da: Ayarlar › Genel'in hatırlatma seçicisi (açık ve
/// kapalı) ve Ayarlar › Motorlar'ın arka plan önceliği anahtarı (açık ve kapalı) 520 ve 600 nk'de, menü çubuğu penceresi
/// (320 nk) uzun adlı tek çiftle ve birkaç çiftle taşmadan düzenlenir. Her dil tek alt süreçte (reflexion episode 45).
@Suite struct SyncReminderLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func newSettingRowsAndTheMenuBarLineLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runSyncReminderLayouts(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 görünüm genişliği aşıyor ya da boş; 50 menü çubuğu satırının metni yok.
    static func runSyncReminderLayouts(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            for days in [SyncReminder.defaultDays, 0] {
                settings.syncReminderDays = days
                for width in [520, 600] {
                    let view = AnyView(GeneralSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, height: Int(generalSettingsHeight), name: "\(language)-settings-general-syncReminder-\(days)-\(width)")
                    if code != 0 { return code }
                }
            }
            for background in [true, false] {
                settings.engineBackgroundPriority = background
                for width in [520, 600] {
                    let view = AnyView(EngineSettings().environment(model).environment(settings))
                    let code = fitsWidth(view, width: width, name: "\(language)-settings-engines-backgroundPriority-\(background)-\(width)")
                    if code != 0 { return code }
                }
            }
            let long = "Fotoğraflar ve belgeler — çok uzun bir klasör adı, menü çubuğu penceresine sığmayacak kadar uzun"
            model.syncPairs = (0..<3).map { index in
                SyncPair(localPath: "/Users/test/\(long) \(index)", remote: "sftp-acasa-uzun-bir-baglanti-adi", remotePath: "yedekler/\(long)",
                         mode: .twoWay, hasBaseline: true, confirmed: true)
            }
            for count in [1, 3] {
                model.overdueSyncPairs = model.syncPairs.prefix(count).map(\.id)
                guard model.overdueSyncText != nil else { return 50 }
                let code = fitsWidth(AnyView(MenuBarContent().environment(model).environment(settings)), width: 320, height: 760,
                                     minimumHeight: 200, name: "\(language)-menubar-syncReminder-\(count)")
                if code != 0 { return code }
            }
            return 0
        }
    }
}
