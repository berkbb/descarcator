// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 450: bildirim izni okuyucusu sahtedir (bildirim merkezi hiç açılmaz, izin hiç istenmez); Sistem Ayarları ve Finder
/// uygulamanın açma kancalarından geçer, gerçek NSWorkspace çağrılmaz. Ayarlar yalnızca `TestDefaults` ile.
@Suite @MainActor struct NotificationPermissionModelTests {
    /// Okuyucunun verdiği durum ve okumanın ana iş parçacığında yapılıp yapılmadığı.
    final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var value: NotificationAuthorization?
        private var reads = 0
        private var readsOnMain = 0

        func set(_ authorization: NotificationAuthorization?) { lock.withLock { value = authorization } }

        func read() -> NotificationAuthorization? {
            let main = Thread.isMainThread
            return lock.withLock {
                reads += 1
                if main { readsOnMain += 1 }
                return value
            }
        }

        var counts: (all: Int, onMain: Int) { lock.withLock { (reads, readsOnMain) } }
    }

    final class Opened {
        var urls: [URL] = []
        var revealed: [URL] = []
    }

    static func model(language: String = "tr") throws -> (AppModel, AppSettings, Reader, Opened, () -> Void) {
        let store = try TestDefaults("DescarcatorNotificationPermission")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let reader = Reader()
        let opened = Opened()
        model.notificationAuthorizationReader = { reader.read() }
        model.openURL = { opened.urls.append($0) }
        model.revealInFinder = { opened.revealed.append($0) }
        model.appBundleURL = URL(fileURLWithPath: "/Applications/Descarcator.app")
        return (model, settings, reader, opened, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    static let allowed = NotificationAuthorization(status: .allowed, alerts: true, badges: true)
    static let denied = NotificationAuthorization(status: .denied, alerts: false, badges: false)
    static let notAsked = NotificationAuthorization(status: .notDetermined, alerts: false, badges: false)
    static let badgesOff = NotificationAuthorization(status: .allowed, alerts: true, badges: false)

    @Test func bannerAppearsOnlyWhenNotAllowedAndANotificationOptionIsOn() async throws {
        let (model, settings, reader, _, cleanUp) = try Self.model()
        defer { cleanUp() }
        #expect(model.notificationPermissionState == .unknown && !model.showsNotificationPermissionBanner, "okunmadı")
        await model.refreshNotificationPermission()
        #expect(model.notificationAuthorization == nil && !model.showsNotificationPermissionBanner)

        for (authorization, state) in [(Self.allowed, NotificationPermissionState.allowed), (Self.notAsked, .notAsked)] {
            reader.set(authorization)
            await model.refreshNotificationPermission()
            #expect(model.notificationPermissionState == state)
            #expect(!model.showsNotificationPermissionBanner, "\(state)")
        }
        // Henüz sorulmadı → istendi ama verilmedi (macOS soruyu göstermedi): artık izin yok sayılır.
        await model.notificationRequestAnswered(granted: true)
        #expect(model.notificationPermissionState == .notAsked)
        await model.notificationRequestAnswered(granted: false)
        #expect(model.notificationPermissionState == .notAllowed && model.showsNotificationPermissionBanner)
        #expect(!model.notificationDependentFeatures.contains(.permissionAffectsDock), "kaydolmamış uygulamanın Dock'u kısıtlanmaz")

        // Reddedildi ya da izin var ama uyarılar kapalı.
        for authorization in [Self.denied, NotificationAuthorization(status: .allowed, alerts: false, badges: true)] {
            reader.set(authorization)
            await model.refreshNotificationPermission()
            #expect(model.notificationPermissionState == .notAllowed && model.showsNotificationPermissionBanner)
        }
        reader.set(Self.denied)
        await model.refreshNotificationPermission()
        #expect(model.notificationDependentFeatures == [.permissionAffectsTransfers, .permissionAffectsVolumes, .permissionAffectsDock])
        settings.finishSound = true
        #expect(model.notificationDependentFeatures
                == [.permissionAffectsTransfers, .permissionAffectsSound, .permissionAffectsVolumes, .permissionAffectsDock])

        // Bildirime bağlı hiçbir ayar açık değilse bant yok; biri açılınca gelir.
        settings.notifyOnFinish = false
        settings.notifyVolumes = false
        settings.showDockProgress = false
        #expect(model.notificationDependentFeatures.isEmpty && !model.showsNotificationPermissionBanner)
        settings.showDockProgress = true
        #expect(model.notificationDependentFeatures == [.permissionAffectsDock] && model.showsNotificationPermissionBanner)

        // "Sonra" bu oturum için gizler; durum değişmez, Ayarlar yine "izin verilmedi" der.
        model.dismissNotificationPermissionBanner()
        #expect(!model.showsNotificationPermissionBanner && model.notificationPermissionState == .notAllowed)
        reader.set(Self.allowed)
        await model.refreshNotificationPermission()
        #expect(model.notificationPermissionState == .allowed)
        #expect(reader.counts.all == 8 && reader.counts.onMain == 0, "okuma ana aktörün dışında: \(reader.counts)")
    }

    @Test func actionsGoThroughTheOpenSeams() async throws {
        let (model, settings, reader, opened, cleanUp) = try Self.model(language: "en")
        defer { cleanUp() }
        reader.set(Self.denied)
        await model.refreshNotificationPermission()
        #expect(model.notificationPermissionAction == .openSettings)
        #expect(model.notificationBannerDetail.hasSuffix(settings.t(.permissionNotificationsAllow)))
        #expect(model.notificationBannerDetail.hasPrefix("Not working: finished and failed transfer notifications, volume notifications"))
        model.performNotificationPermissionAction()
        #expect(opened.urls == [AppLinks.notificationSettings] && opened.revealed.isEmpty)
        #expect(AppLinks.notificationSettings.absoluteString
                == "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.babadogantech.descarcator")

        // Uygulamalar klasörü dışında ve izin belirlenmemiş: macOS sormaz, uygulama Finder'da gösterilir (taşınsın diye).
        let outside = URL(fileURLWithPath: "/private/tmp/Build/Descarcator.app")
        model.appBundleURL = outside
        reader.set(Self.notAsked)
        await model.refreshNotificationPermission()
        await model.notificationRequestAnswered(granted: false)
        #expect(model.notificationPermissionAction == .showInFinder && model.showsNotificationPermissionBanner)
        #expect(model.notificationBannerDetail.hasSuffix(settings.t(.permissionNotificationsMoveApp)))
        #expect(NotificationPermissionButton.title(model.notificationPermissionAction) == .buttonShowInFinder)
        model.performNotificationPermissionAction()
        #expect(opened.revealed == [outside] && opened.urls.count == 1)
        // Reddedildiyse Sistem Ayarları'nda değiştirilebilir (uygulama orada listelenir).
        reader.set(Self.denied)
        await model.refreshNotificationPermission()
        #expect(model.notificationPermissionAction == .openSettings)
        #expect(NotificationPermissionButton.title(.openSettings) == .permissionOpenSettings)
    }

    /// Madde 484: uyarılara izin var ama rozetler kapalı: macOS Dock ilerlemesini gizler. Ayarlar › Genel › İzinler bunu her
    /// zaman söyler, bant yalnızca Dock ilerlemesi açıkken (başlığı "rozetler kapalı", açıklaması Dock ilerlemesi). Eski
    /// kodda bant hiç görünmüyordu.
    @Test func badgesOffHideDockProgressAndTheAppSaysSo() async throws {
        let (model, settings, reader, opened, cleanUp) = try Self.model(language: "en")
        defer { cleanUp() }
        settings.showDockProgress = true
        reader.set(Self.badgesOff)
        await model.refreshNotificationPermission()
        #expect(model.notificationPermissionState == .allowed && model.badgesHideDockProgress)
        #expect(model.showsNotificationPermissionBanner)
        #expect(model.notificationBannerTitle == .permissionBadgesOffTitle)
        #expect(model.notificationBannerDetail == settings.t(.permissionDockHiddenByBadges))
        model.performNotificationPermissionAction()
        #expect(opened.urls == [AppLinks.notificationSettings] && opened.revealed.isEmpty)
        // Dock ilerlemesi kapalı: bant yok, Ayarlar yine söyler.
        settings.showDockProgress = false
        #expect(!model.showsNotificationPermissionBanner && model.badgesHideDockProgress)
        // Rozetler açık ya da izin henüz sorulmadı (uygulama kayıtlı değil): söylenmez.
        settings.showDockProgress = true
        for authorization in [Self.allowed, Self.notAsked] {
            reader.set(authorization)
            await model.refreshNotificationPermission()
            #expect(!model.badgesHideDockProgress && !model.showsNotificationPermissionBanner)
        }
        // Uyarılara da izin yok: eski bant, listesinde Dock ilerlemesi.
        reader.set(Self.denied)
        await model.refreshNotificationPermission()
        #expect(model.notificationBannerTitle == .permissionNotificationsTitle)
        #expect(model.notificationDependentFeatures.contains(.permissionAffectsDock))
        // "Sonra" bu oturumda gizler.
        reader.set(Self.badgesOff)
        await model.refreshNotificationPermission()
        model.dismissNotificationPermissionBanner()
        #expect(!model.showsNotificationPermissionBanner && model.badgesHideDockProgress)
    }

    @Test func applicationsFolderIsRecognized() {
        #expect(AppModel.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Descarcator.app")))
        #expect(AppModel.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Araçlar/Descarcator.app")))
        #expect(!AppModel.isInApplicationsFolder(URL(fileURLWithPath: "/ApplicationsX/Descarcator.app")))
        #expect(!AppModel.isInApplicationsFolder(URL(fileURLWithPath: "/private/tmp/Descarcator.app")))
        #expect(!AppModel.isInApplicationsFolder(URL(fileURLWithPath: "/Users/test/Applications/Descarcator.app")))
    }
}

/// Bant en dar içerik genişliğine (290 nk) sığar ve yüksekliği genişliğe bağlı değildir (UI kuralları §6); Ayarlar › Genel'in
/// İzinler satırı her durumda 520 ve 600 nk'de düzenlenir. Her dil tek alt süreçte (reflexion episode 45).
@Suite struct NotificationPermissionLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func bannerAndSettingsRowLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await WindowLayoutHarness.runNotificationPermission(language: language)
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 görünüm genişliği aşıyor ya da boş; 50 bant görünmüyor; 51 bant en dar içeriğe sığmıyor;
    ///   52 bandın yüksekliği genişlikle değişiyor.
    static func runNotificationPermission(language: String) async -> Int32 {
        guard let store = try? TestDefaults("DescarcatorPermissionLayout") else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        settings.finishSound = true
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        _ = NSApplication.shared
        let states: [(String, NotificationAuthorization, URL, Bool)] = [
            ("denied", NotificationPermissionModelTests.denied, URL(fileURLWithPath: "/Applications/Descarcator.app"), false),
            ("outside", NotificationPermissionModelTests.notAsked, URL(fileURLWithPath: "/private/tmp/Build/Descarcator.app"), true),
            ("allowed", NotificationPermissionModelTests.allowed, URL(fileURLWithPath: "/Applications/Descarcator.app"), false),
            ("notAsked", NotificationPermissionModelTests.notAsked, URL(fileURLWithPath: "/Applications/Descarcator.app"), false),
            ("badgesOff", NotificationPermissionModelTests.badgesOff, URL(fileURLWithPath: "/Applications/Descarcator.app"), false),
        ]
        for (name, authorization, bundle, refused) in states {
            model.notificationAuthorizationReader = { authorization }
            model.appBundleURL = bundle
            model.notificationAskRefused = refused
            await model.refreshNotificationPermission()
            // Madde 484: rozetler kapalıyken (uyarılara izin varken de) bant Dock ilerlemesini söyler.
            if model.notificationPermissionState == .notAllowed || model.badgesHideDockProgress {
                guard model.showsNotificationPermissionBanner else { return 50 }
                let banner = AnyView(NotificationPermissionBanner(model: model, settings: settings))
                let host = NSHostingController(rootView: banner)
                let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 10_000)).width
                guard minimum <= MainWindowLayout.narrowestContentWidth else {
                    FileHandle.standardError.write(Data("\(language) banner \(name) needs \(minimum)\n".utf8))
                    return 51
                }
                let heights = [MainWindowLayout.narrowestContentWidth, 600, 1200].map {
                    host.sizeThatFits(in: CGSize(width: $0, height: 10_000)).height
                }
                guard Set(heights).count == 1 else {
                    FileHandle.standardError.write(Data("\(language) banner \(name) heights \(heights)\n".utf8))
                    return 52
                }
                for width in [Int(MainWindowLayout.narrowestContentWidth), 600] {
                    let code = fitsWidth(banner, width: width, height: Int(heights[0]), minimumHeight: 40,
                                         name: "\(language)-permission-banner-\(name)-\(width)")
                    if code != 0 { return code }
                }
            }
            for width in [520, 600] {
                let view = AnyView(GeneralSettings().environment(model).environment(settings))
                let code = fitsWidth(view, width: width, height: Int(generalSettingsHeight),
                                     name: "\(language)-settings-general-permission-\(name)-\(width)")
                if code != 0 { return code }
            }
        }
        return 0
    }
}
