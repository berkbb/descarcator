// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation
import UserNotifications

/// Bildirimdeki düğme (madde 68, Copiator'daki gibi): "İndirme bitti" bildiriminde Aç ve Finder'da Göster, "Aktarım
/// başarısız" bildiriminde Yeniden Dene.
nonisolated enum NotificationButton: String, CaseIterable, Equatable, Sendable {
    case open = "descarcator.open"
    case showInFinder = "descarcator.showInFinder"
    case retry = "descarcator.retry"

    var titleKey: LKey {
        switch self {
        case .open: .notifyActionOpen
        case .showInFinder: .notifyActionShowInFinder
        case .retry: .notifyActionRetry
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
    static let transferKey = "transfer"
    static let volumeKey = "volume"

    static func buttons(in category: String) -> [NotificationButton] {
        switch category {
        case finishedCategory: [.open, .showInFinder]
        case failedCategory: [.retry]
        default: []
        }
    }

    /// Kategoriler ve düğmeler, uygulamanın dilinde (dil değişince yeniden başlatma gerekir; açılışta kurulur). Düğmeler
    /// uygulamayı öne getirmez: dosya kendi uygulamasında, öğe Finder'da açılır, yeniden deneme arka planda başlar;
    /// söylenecek bir şey varsa (aktarım yok, öğe taşınmış) ana pencere kısa bildirimle açılır.
    static func categories(_ title: (LKey) -> String) -> Set<UNNotificationCategory> {
        Set([finishedCategory, failedCategory].map { category in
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
                  NotificationActions.buttons(in: category).contains(button), let transfer else { return nil }
            self = .button(button, transfer)
        }
    }
}
