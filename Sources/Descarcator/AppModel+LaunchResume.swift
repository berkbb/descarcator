// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Yarıda kalan sunucu aktarımlarını açılışta sürdürme (madde 108)

/// rclone işleri motorla birlikte kaybolur: çıkışta ya da rclone dururken süren aktarımlar duraklatılmış ve "yarıda kaldı"
/// notuyla kalır. aria2 ve Transmission kendi oturumlarından sürer; rclone aktarımları yalnızca "Yarıda kalan sunucu
/// aktarımlarını açılışta sürdür" açıksa (varsayılan kapalı, Copiator `resumeInterruptedAtLaunch`) rclone başlayınca sıraya
/// geri girer. Sıranın kuralları geçerlidir: en çok etkin aktarım sınırı, pil beklemesi (madde 445; "Hemen Sürdür" gibi
/// atlanmaz), klasör izni ve diski beklemesi (madde 67). Klasör eşitleme çalışmaları kendi zamanlamasıyla çalışır.
extension AppModel {
    /// Kayıtlardaki yarıda kalmış sunucu aktarımları (eşitleme çalışmaları hariç).
    func interruptedServerTransfers() -> Set<TransferID> {
        Set(records.values.filter { record in
            record.id.engine == .rclone && record.status == .paused && record.note == .interrupted && record.rclone?.sync == nil
        }.map(\.id))
    }

    /// Ayar açıksa yarıda kalanları sıraya geri koyar (yenileme başlatır) ve kısa bildirimle söyler: sessizce sürmez.
    /// - Returns: Sıraya giren aktarımların sayısı (diski bekleyenler hariç).
    @discardableResult
    func resumeInterruptedAtLaunch(_ ids: Set<TransferID>) -> Int {
        guard settings.resumeInterruptedAtLaunch, !ids.isEmpty else { return 0 }
        refreshDiskMounts()
        var resumed = 0
        for id in ids.sorted() {
            // Açılış beklenirken kullanıcı sürdürdü, kaldırdı ya da durdurdu: dokunulmaz.
            guard let record = records[id], record.status == .paused, record.note == .interrupted else { continue }
            records[id]?.noteEvent(.resumedAtLaunch)
            if let wait = diskWaitBeforeStart(record) {
                markWaiting(id, wait)
                continue
            }
            records[id]?.status = .queued
            records[id]?.errorMessage = nil
            records[id]?.note = nil
            resumed += 1
        }
        recordsDirty = true
        rebuildTransfers()
        appLog.info(.transfer, "Launch: \(resumed) interrupted rclone transfer(s) back in the queue")
        if resumed > 0 { showToast(settings.t(.toastResumedAtLaunch, resumed), systemImage: "arrow.clockwise") }
        return resumed
    }
}
