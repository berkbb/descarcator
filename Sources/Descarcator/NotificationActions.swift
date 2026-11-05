// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation
import UserNotifications

/// Bildirimdeki düğme (madde 68, Copiator'daki gibi): "İndirme bitti" bildiriminde Aç ve Finder'da Göster, "Aktarım
/// başarısız" bildiriminde Yeniden Dene; macOS klasöre yazdırmadıysa (madde 447) önce Gizlilik Ayarlarını Aç.
nonisolated enum NotificationButton: String, CaseIterable, Equatable, Sendable {
    case open = "descarcator.open"
    case showInFinder = "descarcator.showInFinder"
    case retry = "descarcator.retry"
    case privacySettings = "descarcator.privacySettings"
    /// Madde 116: eşitlenmeyen çiftlerin hatırlatmasında Şimdi Eşitle.
    case syncNow = "descarcator.syncNow"

    var titleKey: LKey {
        switch self {
        case .open: .notifyActionOpen
        case .showInFinder: .notifyActionShowInFinder
        case .retry: .notifyActionRetry
        case .privacySettings: .openPrivacySettings
        case .syncNow: .syncNow
        }
    }
}

/// Bildirim kategorileri ve bildirime tıklamanın çözümü. Bildirim yalnızca aktarımın kimliğini taşır (`userInfo`
/// "transfer"; yol, ad ya da gizli bilgi taşımaz); uygulama tıklamayı alınca aktarımı yeniden arar ve güncel durumuna
/// bakar. Toplu bildirimler (disk bekleme, madde 67) ve öbür bildirimler düğmesizdir.
nonisolated enum NotificationActions {
    /// Biten indirme (yüklemeler, gönderimi biten torrentler ve eşitlemeler değil).
    static let finishedCategory = "descarcator.finished"
    /// Başarısız aktarım (gönderildiği anda yeniden denenebiliyorsa).
    static let failedCategory = "descarcator.failed"
    /// macOS'un engellediği klasöre yazamayan aktarım (madde 447): Gizlilik ayarları ve Yeniden Dene.
    static let blockedCategory = "descarcator.blocked"
    /// Eşitlenmeyen elle çalışan çiftler (madde 116): Şimdi Eşitle.
    static let syncReminderCategory = "descarcator.syncReminder"
    static let transferKey = "transfer"
    static let volumeKey = "volume"
    /// Hatırlatılan çiftlerin kimlikleri, virgülle (madde 116).
    static let syncPairsKey = "syncPairs"

    static func buttons(in category: String) -> [NotificationButton] {
        switch category {
        case finishedCategory: [.open, .showInFinder]
        case failedCategory: [.retry]
        case blockedCategory: [.privacySettings, .retry]
        case syncReminderCategory: [.syncNow]
        default: []
        }
    }

    /// Kategoriler ve düğmeler, uygulamanın dilinde (dil değişince yeniden başlatma gerekir; açılışta kurulur). Düğmeler
    /// uygulamayı öne getirmez: dosya kendi uygulamasında, öğe Finder'da açılır, yeniden deneme arka planda başlar;
    /// söylenecek bir şey varsa (aktarım yok, öğe taşınmış) ana pencere kısa bildirimle açılır.
    static func categories(_ title: (LKey) -> String) -> Set<UNNotificationCategory> {
        Set([finishedCategory, failedCategory, blockedCategory, syncReminderCategory].map { category in
            UNNotificationCategory(identifier: category,
                                   actions: buttons(in: category).map { UNNotificationAction(identifier: $0.rawValue, title: title($0.titleKey), options: []) },
                                   intentIdentifiers: [])
        })
    }
}

/// Bildirime ya da düğmesine tıklama (`UNNotificationResponse`'tan çözülür; testler doğrudan kurar).
nonisolated enum NotificationTap: Equatable, Sendable {
    /// Bildirimin kendisi: eskisi gibi birim Finder'da ya da ana pencere aktarım seçili açılır.
    case body(transfer: TransferID?, volume: String?)
    /// Düğme: aktarım yeniden aranır, durumu denetlenir.
    case button(NotificationButton, TransferID)
    /// Hatırlatmanın Şimdi Eşitle düğmesi (madde 116): çiftler yeniden aranır.
    case syncNow([UUID])

    /// Düğmeler uygulamanın açılışını (kayıtlar, motorlar) bekler; bildirimin kendisi beklemez.
    var waitsForLaunch: Bool {
        if case .body = self { false } else { true }
    }

    /// - Returns: nil: kapatma ya da tanınmayan düğme (kategorisine ait olmayan, kimliksiz); hiçbir şey yapılmaz.
    init?(actionIdentifier: String, category: String, userInfo: [AnyHashable: Any]) {
        let transfer = (userInfo[NotificationActions.transferKey] as? String).flatMap(TransferID.init(string:))
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            self = .body(transfer: transfer, volume: userInfo[NotificationActions.volumeKey] as? String)
        case UNNotificationDismissActionIdentifier:
            return nil
        default:
            guard let button = NotificationButton(rawValue: actionIdentifier),
                  NotificationActions.buttons(in: category).contains(button) else { return nil }
            if button == .syncNow {
                let pairs = ((userInfo[NotificationActions.syncPairsKey] as? String) ?? "").split(separator: ",")
                    .compactMap { UUID(uuidString: String($0)) }
                guard !pairs.isEmpty else { return nil }
                self = .syncNow(pairs)
                return
            }
            guard let transfer else { return nil }
            self = .button(button, transfer)
        }
    }
}
