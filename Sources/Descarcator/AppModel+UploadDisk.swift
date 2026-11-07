// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Kaynağının diskini bekleyen yükleme (madde 67, yükleme kaynağı)

/// Kaynağı çıkarılabilen bir diskte olan düz rclone yüklemesi, disk giderse indirmeler gibi bekler: `checkDisks` rclone
/// işini durdurur (`enterDiskWait`), satır "Disk bekleniyor" der; disk (UUID'siyle, başka bir bağlama noktasında da) geri
/// gelince yükleme sıraya girer. Yalnızca diskin yokluğu bekletir (`DiskWaitRules` `readsOnly`): kaynağın diskinde boş alan
/// aranmaz, rclone'un "yer yok" hatası sunucunundur. Klasör eşitlemesi kendi yolundadır (madde 99).
///
/// Tek dosya yüklemesi yalnızca kaynak aynı dosyaysa sürer: iş her başladığında dosyanın boyutu ve değişiklik zamanı
/// kayda yazılır (`TransferRecord.uploadSource`), disk gelince karşılaştırılır. Farklıysa (ya da dosya yoksa) yükleme
/// hata verir ve nedeni söylenir (`TransferNote.uploadSourceChanged`); Yeniden Dene yeni hâlini baştan yükler. Klasör
/// yüklemelerinde iz tutulmaz (klasörün değişiklik zamanı Finder'ın `.DS_Store`'uyla da değişir): rclone sürerken
/// sunucuda aynı olan dosyaları atlar.
extension AppModel {
    /// İş başlarken (`startQueuedRcloneTransfers`): düz tek dosya yüklemesinin kaynağının izi (okunamazsa nil).
    func stampUploadSource(_ id: TransferID) {
        guard let record = records[id], record.direction == .upload, let spec = record.rclone, spec.sync == nil,
              !spec.isDirectory, let path = record.localPath else { return }
        let stamp = UploadSourceStamp.read(path)
        guard record.uploadSource != stamp else { return }
        records[id]?.uploadSource = stamp
        recordsDirty = true
    }

    /// Disk geri geldi: kaynak, iş son başladığındaki dosya değil mi (boyut ya da değişiklik zamanı farklı, ya da dosya
    /// yok). İzi olmayan kayıt (klasör, henüz başlamamış ya da eski yükleme) karşılaştırılmaz.
    func uploadSourceChanged(_ record: TransferRecord) -> Bool {
        guard record.direction == .upload, let stamp = record.uploadSource, let path = record.localPath else { return false }
        return !stamp.matches(UploadSourceStamp.read(path))
    }

    /// Kaynağı değişen yükleme sürmez: bekleme biter, aktarım notla hata verir (satır, ipucu ve bildirim nedenini söyler).
    func failUploadWithChangedSource(_ id: TransferID, wait: DiskWait) {
        guard let record = records[id] else { return }
        records[id]?.diskWait = nil
        records[id]?.status = .failed
        records[id]?.errorMessage = nil
        records[id]?.note = .uploadSourceChanged
        records[id]?.uploadSource = nil
        recordsDirty = true
        appLog.warning(.transfer, "An upload waiting for its source disk did not resume: the source file changed while the disk was away",
                       detail: "id: \(id.description)\nname: \(record.name)\nvolume: \(wait.volume.name)")
        if let failed = records[id] { notifyFailure(failed) }
    }
}
