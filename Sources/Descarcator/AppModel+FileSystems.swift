// SPDX-License-Identifier: GPL-3.0-only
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
    /// adını yanıt gelince kullanır ve yeniden adlandırılamaz; bu yüzden eklemeden önce HEAD isteği (adı vermezse tek baytlık
    /// GET, madde 391) gönderilir (aria2'nin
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

    /// FAT32'ye sığmadığı için seçimden çıkarılan torrent dosyaları (madde 202).
    func announceTooLargeDeselected(_ names: [String]) {
        guard let first = names.first else { return }
        showToast(names.count == 1 ? settings.t(.toastTooLargeDeselected, OpenSafety.visibleName(first))
                                   : settings.t(.addTorrentTooLargeSome, names.count), systemImage: "exclamationmark.triangle")
    }

    /// FAT32'ye sığmadığı için durdurulan aktarım (madde 202).
    func announceTooLargeStopped(_ name: String) {
        showToast(settings.t(.toastTooLargeStopped, OpenSafety.visibleName(name)), systemImage: "exclamationmark.triangle")
    }

    /// FAT32'ye sığmadığı için eklenmeyen dosyalar.
    func announceTooLargeForDisk(_ names: [String]) {
        guard let first = names.first else { return }
        showToast(names.count == 1 ? settings.t(.toastTooLargeForFat, OpenSafety.visibleName(first))
                                   : settings.t(.toastTooLargeForFatMany, names.count), systemImage: "exclamationmark.triangle")
    }

    /// Boyutu ancak eklendikten sonra bilinen bağlantılar (madde 202): aria2 `totalLength`'i ilk yanıtla öğrenir. FAT32
    /// klasörüne inen ve bir dosyası 4 GiB − 1 bayttan büyük indirme 4 GiB'a yakın yazdıktan sonra hata 17 ile dururdu
    /// (ölçüldü: yerel sunucuda 12 s). Boyut görülür görülmez aria2'den kaldırılır, yarım dosyası ve `.aria2` dosyası
    /// Çöp Sepeti'ne taşınır (`DownloadTrash`, yalnızca indirme klasörünün içinde; hiçbir şey kalıcı olarak silinmez) ve
    /// kayıt notuyla hatalı kalır (Başka Bir Klasöre İndir… ile başka bir diske indirilebilir).
    func stopLinksTooLargeForDisk(live: inout [TransferID: Transfer]) async {
        var stopped = false
        for (id, transfer) in live where id.engine == .aria2 && transfer.direction == .download {
            guard !transfer.status.isDone, transfer.status != .failed,
                  let record = records[id], record.status != .stopped, record.status != .failed, record.diskWait == nil,
                  !removedTransfers.contains(id),
                  let directory = transfer.directory ?? record.directory.map({ URL(fileURLWithPath: $0, isDirectory: true) }),
                  let limit = fileSizeLimit(for: directory) else { continue }
            let lengths = transfer.files.isEmpty ? [transfer.totalBytes ?? 0] : transfer.files.filter(\.isWanted).map(\.length)
            guard lengths.contains(where: { $0 > limit }) else { continue }
            // Kayıt motor beklenmeden işaretlenir: arada gelen yenileme eski durumu yazmaz, liste hemen notu gösterir.
            records[id]?.status = .failed
            records[id]?.note = .tooLargeForFat
            records[id]?.errorMessage = nil
            records[id]?.totalBytes = transfer.totalBytes
            if records[id]?.localPath == nil { records[id]?.localPath = transfer.localPath?.path }
            live[id] = nil
            recordsDirty = true
            if let client = await aria2.client {
                // `remove` indirme gerçekten durana kadar bekler (sonucu da siler): dosya ondan sonra taşınır.
                try? await client.remove(id.native)
                try? await client.saveSession()
            }
            if let path = transfer.localPath ?? record.localPath.map({ URL(fileURLWithPath: $0) }) {
                _ = try? DownloadTrash.moveToTrash(path, engine: .aria2, inside: directory, trash: moveToTrash)
            }
            appLog.info(.engine, "aria2: a download larger than 4 GiB into a FAT32 folder was stopped")
            if let failed = records[id] { notifyFailure(failed) }
            announceTooLargeStopped(transfer.name)
            stopped = true
        }
        if stopped { saveRecords(force: true) }
    }
}
