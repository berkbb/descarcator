// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Eşitlenmeyen çiftlerin hatırlatması (madde 116; Copiator 1.1.0'daki eski yedek hatırlatması)

/// Yalnızca "Şimdi Eşitle" ile çalışan bir çift Ayarlar › Genel'deki gün sayısı kadar başarıyla eşitlenmediyse (0 kapalı,
/// varsayılan 7) menü çubuğu penceresinde bir satır görünür ve bir bildirim (Şimdi Eşitle düğmesiyle) gelir. Bildirim aynı
/// çift için günde en çok bir kezdir (`SyncPair.lastReminded`) ve yalnızca klasörü erişilebilen çiftler içindir: diski
/// takılı olmayan çiftin hatırlatması disk takıldığı görülünce gelir. Çalışması süren (sırada, diski bekleyen) çift
/// hatırlatılmaz; duraklatılmış çalışmanınki hatırlatılır (madde 527). Hiçbir şey kendiliğinden çalışmaz.
extension AppModel {
    /// Yenilemede: menü çubuğu satırının çiftleri yazılır, hatırlatılacak çiftler varsa tek bir bildirim gönderilir.
    func remindOverdueSyncPairs() {
        let now = clock()
        let days = settings.syncReminderDays
        // Madde 527: duraklatılmış çalışmanın çifti hatırlatılır (Şimdi Eşitle o çalışmayı sürdürür).
        let overdue = syncPairs.filter {
            SyncReminder.isOverdue($0, days: days, now: now) && (activeSyncRun($0.id) == nil || pausedSyncRun($0.id) != nil)
        }
        let ids = overdue.map(\.id)
        if overdueSyncPairs != ids { overdueSyncPairs = ids }
        // Şimdi Eşitle'nin çalışabileceği an: rclone çalışıyor, çıkılmıyor.
        guard !overdue.isEmpty, engineStates[.rclone]?.isRunning == true, !isTerminating else { return }
        let due = overdue.filter { pair in
            guard SyncReminder.canRemind(pair, now: now) else { return false }
            if case .missing = syncDiskState(pair) { return false }
            return true
        }
        guard !due.isEmpty else { return }
        let dueIDs = Set(due.map(\.id))
        for index in syncPairs.indices where dueIDs.contains(syncPairs[index].id) { syncPairs[index].lastReminded = now }
        saveSyncPairs()
        appLog.info(.transfer, "Folder sync reminder: \(due.count) pair(s) not synced for \(days)+ days")
        notifySyncReminder(title: settings.t(.notifySyncReminderTitle), body: syncReminderBody(due, now: now), pairs: due.map(\.id))
    }

    func syncReminderBody(_ pairs: [SyncPair], now: Date) -> String {
        if pairs.count == 1, let pair = pairs.first {
            let name = syncRunName(pair)
            return SyncReminder.neverSucceeded(pair) ? settings.t(.notifySyncReminderNever, name)
                : settings.t(.notifySyncReminderOne, name, SyncReminder.daysSinceSuccess(pair, now: now))
        }
        let names = pairs.prefix(3).map(syncRunName).joined(separator: ", ") + (pairs.count > 3 ? "…" : "")
        return settings.t(.notifySyncReminderMany, pairs.count, names)
    }

    /// Menü çubuğu penceresindeki satır; hatırlatılacak çift yoksa nil.
    var overdueSyncText: String? {
        let pairs = overdueSyncPairs.compactMap(syncPair)
        guard let first = pairs.first else { return nil }
        return pairs.count == 1 ? settings.t(.menuBarSyncOverdueOne, syncRunName(first)) : settings.t(.menuBarSyncOverdueMany, pairs.count)
    }

    /// Bildirimin ya da menü çubuğu satırının Şimdi Eşitle'si: çiftler yeniden aranır, "Şimdi Eşitle" ile aynı yoldan geçer
    /// (hazır çift sıraya girer; karşılaştırılmamış çiftte önce karşılaştırma gösterilir, ana pencerede).
    func syncOverduePairs(_ ids: [UUID]) {
        let pairs = ids.compactMap(syncPair)
        guard !pairs.isEmpty else {
            presentMainWindow()
            showToast(settings.t(.toastNoticeSyncPairGone), systemImage: "questionmark.circle")
            return
        }
        for pair in pairs where pair.isReady { syncNow(pair.id) }
        if let unready = pairs.first(where: { !$0.isReady }) {
            presentMainWindow()
            syncNow(unready.id)
        }
    }
}
