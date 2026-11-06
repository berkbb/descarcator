// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Yarıda kalan sunucu aktarımlarını açılışta sürdürme (madde 108)

/// rclone işleri motorla birlikte kaybolur: çıkışta ya da rclone dururken süren aktarımlar duraklatılmış ve "yarıda kaldı"
/// notuyla kalır. aria2 ve Transmission kendi oturumlarından sürer; rclone aktarımları yalnızca "Yarıda kalan sunucu
/// aktarımlarını açılışta sürdür" açıksa (varsayılan kapalı, Copiator `resumeInterruptedAtLaunch`) rclone başlayınca sıraya
/// geri girer. Sıranın kuralları geçerlidir: en çok etkin aktarım sınırı, pil beklemesi (madde 445; "Hemen Sürdür" gibi
/// atlanmaz), klasör izni ve diski beklemesi (madde 67). Madde 500: tek yönlü klasör eşitleme çalışmaları da sıraya
/// girer (yalnızca eksik ya da daha yeni dosyaları kopyalar; sunucudan gelenler karantinaya alınır, klasörün hâli
/// başlamadan alınır). Durdurulan iki yönlü bisync yeni bir taban çizgisi isteyebilir: duraklatılmış kalır.
extension AppModel {
    /// Kayıtlardaki yarıda kalmış sunucu aktarımları ve tek yönlü eşitleme çalışmaları (iki yönlüler hariç).
    func interruptedServerTransfers() -> Set<TransferID> {
        Set(records.values.filter { record in
            record.id.engine == .rclone && record.status == .paused && record.note == .interrupted
                && record.rclone.map { $0.sync.map { $0.mode != .twoWay } ?? true } == true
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
            // Çifti kaldırılmış eşitleme çalışması sürmez (diski yoksa sıradan başlatma bekletir, madde 99).
            if let run = record.rclone?.sync, run.mode == .twoWay || syncPair(run.pairID) == nil { continue }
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
