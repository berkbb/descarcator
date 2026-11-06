// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - macOS'un engellediği indirme klasörü (madde 447)

/// "Operation not permitted" ve "permission denied" eskiden genel bir yazma hatasıydı. Klasör Masaüstü'nde, Belgeler'de,
/// İndirilenler'de, iCloud Drive'da ya da çıkarılabilen veya ağ biriminde ise, POSIX izinleri yazmaya izin veriyorsa ve
/// motorun kum havuzu klasörü kapsıyorsa (kapsamıyorsa "klasör izni bekleniyor" notu zaten açıklar), engelleyen macOS'un
/// gizlilik korumasıdır: aktarım `blockedByMacOS` notuyla hata verir, satır ve bildirim Gizlilik ayarlarını açar ve
/// Yeniden Dene sunar. Gerçek izin sorunları, dolu ve salt okunur diskler eskisi gibidir.
extension AppModel {
    /// Bu hata macOS'un klasöre yazdırmamasından mı. Yalnızca indirmelerde (eşitleme çalışmaları değil) ve hata "izin
    /// verilmedi" iken klasöre bakılır (bir `stat`; birim az önce yanıt verdi).
    func isBlockedByMacOS(_ record: TransferRecord, message: String?) -> Bool {
        // Madde 474 ve 485: aria2'nin hata 18'i (klasör oluşturulamadı) ve 16'sı (var olan klasöre yazılamadı) yalnızca
        // "Download aborted." der, neden taşımaz.
        let folderNotCreated = record.id.engine == .aria2 && record.note?.isAria2FolderFailure == true
        guard record.direction == .download, record.rclone?.sync == nil, let directory = record.directory,
              folderNotCreated || FolderPrivacy.isPermissionError(message: message, engine: record.id.engine) else { return false }
        let sandboxDenies = record.note == .waitingForFolderAccess || waitsForFolderAccess(record)
        let place = FolderPrivacy.place(of: directory, home: privacyHome, mount: DiskVolumes.mount(containing: directory, in: diskMounts))
        guard place != nil, !sandboxDenies else { return false }
        let posix = posixAllowsWriting(directory)
        // Hata 18'de neden yerine uygulamanın kendi denemesi: POSIX izinleri yazmaya izin verirken uygulama da klasöre (henüz
        // yoksa var olan en yakın üst klasörüne) yazamıyorsa engelleyen macOS'tur (motorlar uygulamanın iznini kullanır).
        let permissionError = !folderNotCreated || (posix == true && !folderWriteProbe(URL(fileURLWithPath: directory, isDirectory: true)))
        let blocked = FolderPrivacy.isBlockedByMacOS(permissionError: permissionError, place: place, posixAllowsWriting: posix,
                                                     sandboxDenies: sandboxDenies)
        if blocked, let place { logBlockedByMacOS(record.id, place: place) }
        return blocked
    }

    /// Sistem Ayarları › Gizlilik ve Güvenlik › Dosyalar ve Klasörler (uygulamanın açma yolundan; testler kaydeder).
    func openPrivacySettings() {
        appLog.info(.app, "Opened Privacy & Security › Files and Folders")
        openURL(FolderPrivacy.settingsURL)
    }

    /// Uygulamaya dönülünce: macOS'un engellediği klasörlere uygulamanın kendisi yazmayı dener (gizli, benzersiz bir dosya
    /// oluşturulup silinir; ana iş parçacığı dışında). Yazabiliyorsa not kalkar, aktarım Yeniden Dene ile hatalı kalır;
    /// yazamıyorsa hiçbir şey değişmez.
    func recheckBlockedFolders() async {
        let blocked = records.filter { $0.value.note == .blockedByMacOS && $0.value.status == .failed }
        let folders = Set(blocked.values.compactMap(\.directory))
        guard !folders.isEmpty else { return }
        let probe = folderWriteProbe
        let writable = await Task.detached(priority: .utility) {
            Set(folders.filter { probe(URL(fileURLWithPath: $0, isDirectory: true)) })
        }.value
        var cleared = 0
        for (id, record) in blocked where record.directory.map(writable.contains) == true {
            guard records[id]?.note == .blockedByMacOS, records[id]?.status == .failed else { continue }
            records[id]?.note = nil
            recordsDirty = true
            clearVisibleNote(.blockedByMacOS, of: id)
            cleared += 1
        }
        if cleared > 0 { appLog.info(.app, "macOS allows writing again: \(cleared) transfer note(s) cleared") }
    }
}
