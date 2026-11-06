// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Ekleme sayfalarında klasörün diski ve boş alanı (madde 83; Copiator'ın hedef özeti). Bağlantı Ekle ve torrent ekleme
/// sayfalarının klasör satırının altında diskin adı ve boş alanı gösterilir; seçilen dosyalar madde 67'nin payıyla
/// sığmıyorsa turuncu bir uyarı. Eklemeyi engellemez: sığmayan aktarım diskte yer açılmasını bekler. Boyutu bilinmeyen
/// bağlantılarda yalnızca boş alan gösterilir. Disk ana aktörün dışında okunur; takılı olmayan diskin klasörü okunmaz.
extension AppModel {
    /// Saklanan en çok klasör sayısı (aşılınca baştan okunur).
    static let folderSpaceCacheLimit = 64

    /// Klasörün son okunan diski ve boş alanı (okunmadıysa ya da disk takılı değilse nil).
    func folderSpace(for folder: String) -> FolderSpace? {
        folder.isEmpty ? nil : folderSpaces[folder]
    }

    /// Klasörün diskini okur (görünüm klasör değişince `task(id:)` ile çağırır).
    func refreshFolderSpace(for folder: String) async {
        guard !folder.isEmpty else { return }
        if isOnMissingDisk(URL(fileURLWithPath: folder, isDirectory: true)) {
            folderSpaces[folder] = nil
            return
        }
        let reader = readFolderSpace
        let space = await reader(folder)
        if folderSpaces[folder] == nil, folderSpaces.count >= Self.folderSpaceCacheLimit { folderSpaces = [:] }
        if folderSpaces[folder] != space { folderSpaces[folder] = space }
    }
}
