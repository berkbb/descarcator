// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - FAT32 ve exFAT hedefleri (madde 82)

/// FAT32 4 GiB'tan büyük dosyayı tutamaz: boyutu eklemeden önce bilinen dosya (torrent dosyası, sunucudaki dosya) eklenmez
/// ve söylenir; bağlantılarda boyut eklemeden önce bilinmez, Bağlantı Ekle penceresi bunu söyler. FAT ve exFAT'te adı
/// Windows'un okuyamayacağı karakterler içeren öğe, uygulamanın adı verebildiği her motorda uygun, boş bir adla iner
/// (aria2 `out`, Transmission `torrent-rename-path` hazırlık klasöründe, rclone hedef adı); var olan hiçbir öğenin adı
/// verilmez (anayasa 5).
extension AppModel {
    /// Klasörün dosya sistemi. Bağlama tablosu her çağrıda okunur (`getfsstat(MNT_NOWAIT)`, `diskProbe`; testler sahtesini
    /// verir); klasörün kendisine dokunulmaz.
    func destinationFileSystem(of folder: String) -> DestinationFileSystem {
        DestinationFileSystem.of(folder: folder, mounts: diskProbe.mounts())
    }

    func destinationFileSystem(of folder: URL) -> DestinationFileSystem { destinationFileSystem(of: folder.path) }

    /// Klasöre bir dosyanın en büyük boyutu (FAT32'de 4 GiB − 1 bayt); sınır yoksa nil.
    func fileSizeLimit(for folder: URL) -> Int64? { destinationFileSystem(of: folder).maxFileSize }

    /// aria2 indirmesinin FAT ya da exFAT diskteki adı (`out`): adresteki ad uygunsa ya da disk böyle değilse nil (aria2 adı
    /// kendisi seçer). `current`: indirmenin şimdiki dosyası (Yeniden Dene `.aria2` dosyasıyla aynı adda sürer).
    /// `serverName`: sunucunun HEAD yanıtında `Content-Disposition` ile verdiği ad (madde 201; aria2 onu adresteki adın
    /// yerine kullanır).
    func portableAria2Output(for uri: String, in folder: URL, excluding: Set<String> = [], current: String? = nil,
                             serverName: String? = nil) -> String? {
        guard destinationFileSystem(of: folder).restrictsNames, let name = serverName ?? Aria2Mapper.nameFromURI(uri),
              !PortableName.isPortable(name) else { return nil }
        if let current = current.map({ ($0 as NSString).lastPathComponent }), PortableName.isPortable(current) { return current }
        return PortableName.freeName(for: name, in: folder, excluding: excluding)
    }

    /// FAT ya da exFAT diskine eklenecek bağlantıların sunucunun verdiği adları (madde 201): aria2 `Content-Disposition`
    /// adını yanıt gelince kullanır ve yeniden adlandırılamaz; bu yüzden eklemeden önce HEAD isteği gönderilir (aria2'nin
    /// vekil sunucusuyla, sertifikalar denetlenerek). Yanıt vermeyen ya da adı vermeyen bağlantı sözlükte yoktur (bugünkü
    /// davranış: aria2 adı kendisi seçer).
    /// - Parameter links: (adres, klasör) çiftleri.
    func serverFileNames(for links: [(String, URL)]) async -> [String: String] {
        let asked = links.filter { destinationFileSystem(of: $0.1).restrictsNames }.map(\.0)
        guard !asked.isEmpty else { return [:] }
        return await ServerFileName.names(for: asked, proxy: engineProxy)
    }

    /// Diske uygun adla inen öğeler (eski ad, yeni ad): bir tanesi adıyla, birden çoğu sayıyla söylenir.
    func announceDiskRenamed(_ renamed: [NameCheckOutcome.Renamed]) {
        guard let first = renamed.first else { return }
        showToast(renamed.count == 1
            ? settings.t(.toastDiskRenamed, OpenSafety.visibleName(first.old), OpenSafety.visibleName(first.new))
            : settings.t(.toastDiskRenamedMany, renamed.count), systemImage: "character.cursor.ibeam")
    }

    /// FAT32'ye sığmadığı için eklenmeyen dosyalar.
    func announceTooLargeForDisk(_ names: [String]) {
        guard let first = names.first else { return }
        showToast(names.count == 1 ? settings.t(.toastTooLargeForFat, OpenSafety.visibleName(first))
                                   : settings.t(.toastTooLargeForFatMany, names.count), systemImage: "exclamationmark.triangle")
    }
}
