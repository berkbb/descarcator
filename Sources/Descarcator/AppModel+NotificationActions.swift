// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore

/// Bildirime ve düğmelerine tıklama (madde 68, Copiator'daki gibi). Bildirim yalnızca aktarımın kimliğini taşır; aktarım
/// burada yeniden aranır ve güncel durumuna bakılır: liste dışına çıkmış, taşınmış ya da artık başarısız olmayan bir aktarımda
/// hiçbir şey yapılmaz, ana pencere kısa bir bildirimle açılır. Açma, uygulamanın biten indirmeyi açtığı yoldan geçer
/// (`openAfterDownload`: riskli türler açılmaz, karantina işareti olduğu gibi kalır); öğe `TransferItems`'tan çözülür.
extension AppModel {
    func handleNotificationTap(_ tap: NotificationTap) async {
        switch tap {
        case .body(let transfer, let volume):
            // Birim bildirimi: bağlıysa birim Finder'da açılır.
            if let volume, isMounted(volume) {
                showVolume(volume)
                return
            }
            presentMainWindow()
            if let transfer, self.transfer(transfer) != nil { select(transfer) }
        case .syncNow(let pairs):
            appLog.info(.app, "Notification button: sync now (\(pairs.count) pair(s))")
            syncOverduePairs(pairs)
        case .button(let button, let id):
            logNotificationButton(button, id)
            // Gizlilik ayarları (madde 447) aktarımın durumundan bağımsızdır.
            if button == .privacySettings {
                openPrivacySettings()
                return
            }
            guard let transfer = transfer(id) else {
                presentMainWindow()
                showToast(settings.t(.toastNoticeGone), systemImage: "questionmark.circle")
                return
            }
            switch button {
            case .open, .showInFinder: await showFinishedItem(transfer, opening: button == .open)
            case .retry: await retryFromNotification(transfer)
            case .privacySettings, .syncNow: break
            }
        }
    }

    /// Aç ya da Finder'da Göster: yalnızca yerinde duran, biten bir indirmenin kendi öğesi.
    private func showFinishedItem(_ transfer: Transfer, opening: Bool) async {
        // Madde 330: disk "USB 1" olarak bağlandıysa öğe oradadır; aynı adlı başka bir diske bakılmaz.
        switch itemState(of: transfer) {
        case .available(let url):
            guard opening else {
                revealInFinder(url)
                return
            }
            // Karantina işaretlemesi sürüyorsa önce o biter: dosya hiçbir zaman işaretsiz açılmaz.
            await quarantineTasks[transfer.id]?.value
            // Riskli öğe açılmaz; söyleyen kısa bildirim ana pencerededir.
            if !(await openAfterDownload(url)) { presentMainWindow() }
        case .missing:
            presentMainWindow()
            reportMissingItems([transfer])
        case .notEligible:
            presentMainWindow()
            select(transfer.id)
            showToast(settings.t(.toastNoticeNotFinished, OpenSafety.visibleName(transfer.name)), systemImage: "questionmark.circle")
        }
    }

    /// Yeniden Dene: satırdaki Yeniden Dene ile aynı kurallar ve aynı yol (`resumeTransfers`; disk, klasör izni, aria2'de
    /// aynı bağlantıyla yeniden ekleme).
    private func retryFromNotification(_ transfer: Transfer) async {
        guard transfer.status == .failed else {
            presentMainWindow()
            select(transfer.id)
            showToast(settings.t(.toastNoticeNotFailed, OpenSafety.visibleName(transfer.name)), systemImage: "checkmark.circle")
            return
        }
        guard Self.rowActions(for: transfer).toggle == .retry else {
            presentMainWindow()
            select(transfer.id)
            showToast(settings.t(.toastNoticeCannotRetry, OpenSafety.visibleName(transfer.name)), systemImage: "exclamationmark.triangle")
            return
        }
        await resumeTransfers([transfer.id])
    }

    /// Bildirimin aktarımı listede seçilir ("Tümü" süzgecinde).
    private func select(_ id: TransferID) {
        sidebarSelection = .filter(.all)
        selection = [id]
    }
}

extension NotificationButton {
    /// Uygulama günlüğündeki adı (dilden bağımsız).
    var logName: String {
        switch self {
        case .open: "open"
        case .showInFinder: "show in Finder"
        case .retry: "retry"
        case .privacySettings: "privacy settings"
        case .syncNow: "sync now"
        }
    }
}
