// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Şifrelenmemiş çıkarılabilir disk notu (madde 453): indirme klasörü (Bağlantı Ekle ve torrent ekleme sayfalarının
/// klasörü, Ayarlar'daki varsayılan klasör) ya da eşitleme çiftinin yerel klasörü şifrelenmemiş çıkarılabilir ya da harici
/// bir diskteyse klasör satırının altında gri bir not. Disk ana aktörün dışında, klasör gösterildikçe okunur; yalnızca bilgi
/// verilir.
extension AppModel {
    enum DiskEncryptionNote: Equatable {
        case none
        /// APFS ya da Mac OS Genişletilmiş: Finder'da sağ tıklama › Şifrele.
        case encryptInFinder
        /// FAT, exFAT ve diğerleri: Finder bu diskleri şifreleyemez.
        case notMacFormatted
    }

    /// Saklanan en çok klasör sayısı (aşılınca baştan okunur).
    static let diskEncryptionCacheLimit = 64

    static func diskEncryptionNote(_ volume: VolumeEncryption?) -> DiskEncryptionNote {
        guard let volume, volume.needsNote else { return .none }
        return volume.finderCanEncrypt ? .encryptInFinder : .notMacFormatted
    }

    /// Klasörün son okunan notu (okunmadıysa yok).
    func diskEncryptionNote(for folder: String) -> DiskEncryptionNote {
        folder.isEmpty ? .none : unencryptedDiskNotes[folder] ?? .none
    }

    /// Klasörün diskini okur ve notu günceller (görünüm klasör değişince çağırır).
    func refreshDiskEncryption(for folder: String) async {
        guard !folder.isEmpty else { return }
        let reader = readVolumeEncryption
        let note = Self.diskEncryptionNote(await reader(folder))
        if unencryptedDiskNotes[folder] == nil, unencryptedDiskNotes.count >= Self.diskEncryptionCacheLimit { unencryptedDiskNotes = [:] }
        if unencryptedDiskNotes[folder] != note { unencryptedDiskNotes[folder] = note }
    }
}
