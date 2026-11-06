// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation
@preconcurrency import UserNotifications

/// Bildirim izninin okunan durumu (madde 450): uyarılar ve rozet ("simge göstergesi").
nonisolated struct NotificationAuthorization: Equatable, Sendable {
    nonisolated enum Status: Equatable, Sendable {
        case allowed
        case denied
        /// Kullanıcı henüz yanıtlamadı ya da macOS soruyu hiç göstermedi (Uygulamalar klasörü dışından açılan uygulama).
        case notDetermined
    }

    var status: Status
    /// Uyarılar (afiş ya da uyarı) gösterilebilir mi.
    var alerts: Bool
    /// Rozet açık mı: bildirimlere kaydolmuş uygulamanın Dock ilerlemesi buna bağlıdır (bkz. `AppModel.notificationOptions`).
    var badges: Bool

    init(status: Status, alerts: Bool, badges: Bool) {
        self.status = status
        self.alerts = alerts
        self.badges = badges
    }

    init(_ settings: UNNotificationSettings) {
        status = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
        alerts = settings.alertSetting == .enabled
        badges = settings.badgeSetting == .enabled
    }

    /// Bildirim merkezinden okur; yalnızca gerçek uygulama paketinde (testlerde ve `swift run`'da nil, merkez hiç açılmaz).
    static func readFromSystem() async -> NotificationAuthorization? {
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return nil }
        return NotificationAuthorization(await UNUserNotificationCenter.current().notificationSettings())
    }
}

/// Ayarlar › Genel › İzinler'deki bildirim durumu.
nonisolated enum NotificationPermissionState: Equatable, Sendable {
    /// Okunmadı (testler, `swift run`).
    case unknown
    case allowed
    /// Reddedildi, uyarılar kapalı ya da istendi ama verilmedi.
    case notAllowed
    case notAsked
}

/// Bant ve Ayarlar düğmesinin işi.
nonisolated enum NotificationPermissionAction: Equatable, Sendable {
    /// Sistem Ayarları › Bildirimler › Descarcator.
    case openSettings
    /// Uygulama Uygulamalar klasörü dışında ve izin sorulamadı: paket Finder'da gösterilir (taşınsın diye).
    case showInFinder
}

extension AppLinks {
    /// Sistem Ayarları › Bildirimler › Descarcator.
    static let notificationSettings =
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(AppInfo.bundleIdentifier)")!
}

// MARK: - Bildirim izni (madde 450)

extension AppModel {
    /// Bildirim izni ana aktörün dışında okunur (açılışta ve uygulama öne gelince: kullanıcı Sistem Ayarları'ndan dönmüş
    /// olabilir). Üst üste gelen okumalarda yalnızca sonuncunun sonucu yazılır. İzin burada hiç istenmez.
    func refreshNotificationPermission() async {
        notificationReadGeneration += 1
        let generation = notificationReadGeneration
        let reader = notificationAuthorizationReader
        let read = await Task.detached(priority: .utility) { await reader() }.value
        guard generation == notificationReadGeneration, read != notificationAuthorization else { return }
        notificationAuthorization = read
    }

    /// Bir bildirimin izin isteği yanıtlandı (`postNotification`): verilmediyse durum yeniden okunur; izin "sorulmadı"
    /// görünse de (macOS soruyu göstermedi) artık istenmiş sayılır.
    func notificationRequestAnswered(granted: Bool) async {
        guard !granted else { return }
        notificationAskRefused = true
        await refreshNotificationPermission()
    }

    var notificationPermissionState: NotificationPermissionState {
        guard let authorization = notificationAuthorization else { return .unknown }
        switch authorization.status {
        case .allowed: return authorization.alerts ? .allowed : .notAllowed
        case .denied: return .notAllowed
        case .notDetermined: return notificationAskRefused ? .notAllowed : .notAsked
        }
    }

    /// Bildirim iznine bağlı, açık olan ayarlar: bant bunları "çalışmayan" diye sayar. Dock ilerlemesi yalnızca uygulama
    /// bildirimlere kaydolmuşken (yanıt verilmişken) ve rozet kapalıyken sayılır.
    var notificationDependentFeatures: [LKey] {
        var features: [LKey] = []
        if settings.notifyOnFinish {
            features.append(.permissionAffectsTransfers)
            if settings.finishSound { features.append(.permissionAffectsSound) }
        }
        if settings.notifyVolumes { features.append(.permissionAffectsVolumes) }
        if settings.showDockProgress, badgesHideDockProgress { features.append(.permissionAffectsDock) }
        return features
    }

    /// Uygulama bildirimlere kayıtlı (izin yanıtlandı) ve rozetler kapalı: macOS Dock simgesindeki ilerlemeyi gizler (madde
    /// 484). Ayarlar › Genel › İzinler bunu her zaman söyler; bant yalnızca Dock ilerlemesi açıkken.
    var badgesHideDockProgress: Bool {
        guard let authorization = notificationAuthorization else { return false }
        return authorization.status != .notDetermined && !authorization.badges
    }

    /// Ana penceredeki turuncu bant: uyarılara izin yok ve bildirime bağlı bir ayar açık, ya da uyarılara izin var ama
    /// rozetler kapalı ve Dock ilerlemesi açık (madde 484); bu oturumda "Sonra" denmedi.
    var showsNotificationPermissionBanner: Bool {
        guard !notificationBannerDismissed else { return false }
        switch notificationPermissionState {
        case .notAllowed: return !notificationDependentFeatures.isEmpty
        case .allowed: return settings.showDockProgress && badgesHideDockProgress
        case .notAsked, .unknown: return false
        }
    }

    /// Bandın başlığı: uyarılara izin varken (madde 484) yalnızca rozetler kapalıdır.
    var notificationBannerTitle: LKey {
        notificationPermissionState == .allowed ? .permissionBadgesOffTitle : .permissionNotificationsTitle
    }

    /// Bandın açıklaması: çalışmayanlar ve yapılacak iş; uyarılara izin varken gizlenen Dock ilerlemesi (madde 484).
    var notificationBannerDetail: String {
        if notificationPermissionState == .allowed { return settings.t(.permissionDockHiddenByBadges) }
        let items = notificationDependentFeatures.map { settings.t($0) }
        let formatter = ListFormatter()
        formatter.locale = settings.locale
        let list = formatter.string(from: items) ?? items.joined(separator: ", ")
        let hint: LKey = notificationPermissionAction == .showInFinder ? .permissionNotificationsMoveApp : .permissionNotificationsAllow
        return settings.t(.permissionNotificationsAffected, list) + " " + settings.t(hint)
    }

    /// macOS Uygulamalar klasörü dışından açılan uygulamaya bildirim iznini sormaz (Copiator'ın 2026-11-04 denemesi): izin
    /// belirlenmemişken ve paket oradayken düğme uygulamayı Finder'da gösterir.
    var notificationPermissionAction: NotificationPermissionAction {
        notificationAuthorization?.status == .notDetermined && !Self.isInApplicationsFolder(appBundleURL) ? .showInFinder : .openSettings
    }

    /// Bandın ve Ayarlar'ın düğmesi; uygulamanın açma kancalarından geçer (testler Sistem Ayarları'nı ya da Finder'ı açmaz).
    func performNotificationPermissionAction() {
        switch notificationPermissionAction {
        case .openSettings:
            appLog.info(.app, "Notification permission: System Settings › Notifications opened")
            openURL(AppLinks.notificationSettings)
        case .showInFinder:
            appLog.info(.app, "Notification permission: the app is shown in Finder to be moved to Applications")
            revealInFinder(appBundleURL)
        }
    }

    /// "Sonra": bant bu oturumda gizlenir (sonraki açılışta gerekiyorsa yeniden görünür).
    func dismissNotificationPermissionBanner() {
        notificationBannerDismissed = true
    }

    /// Paket Uygulamalar klasöründe (ya da bir alt klasöründe) mi?
    nonisolated static func isInApplicationsFolder(_ bundleURL: URL) -> Bool {
        let folder = bundleURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
        return folder == "/Applications" || folder.hasPrefix("/Applications/")
    }
}
