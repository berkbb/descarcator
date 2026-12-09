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
    /// adını yanıt gelince kullanır; bu yüzden eklemeden önce yalnızca bir HEAD isteği gönderilir (aria2'nin vekil sunucusuyla,
    /// sertifikalar denetlenerek). Yanıt vermeyen ya da adı vermeyen bağlantı sözlükte yoktur: aria2'nin GET'ten aldığı ad
    /// yeniden başlatmayla (`restartUnportableAria2Names`) ya da bitince yeniden adlandırmayla
    /// (`renameFinishedUnportableAria2Names`) uygun olur.
    /// - Parameter links: (adres, klasör) çiftleri. - Parameter referer: Kaynak sayfa (madde 518), HEAD'e `Referer` olarak gider.
    func serverFileNames(for links: [(String, URL)], referer: String? = nil) async -> [String: String] {
        let asked = links.filter { destinationFileSystem(of: $0.1).restrictsNames }.map(\.0)
        guard !asked.isEmpty else { return [:] }
        return await ServerFileName.names(for: asked, proxy: engineProxy, engine: serverNameEngine, referer: referer, load: serverNameLoad)
    }

    /// App Transport Security'nin engellediği düz http bağlantısının adını soran tek seferlik aria2 (madde 78 ve 201;
    /// `ServerFileName.name(of:proxy:timeout:with:)`): paketteki ya da Ayarlar'da seçilen aria2c, aria2'nin kum havuzu
    /// ayarıyla, kendi durum klasöründeki özel bir klasörde.
    var serverNameEngine: RemoteMetalink.EngineFetch? {
        engineInfos[.aria2].map {
            RemoteMetalink.EngineFetch(executable: $0.url,
                                       folder: aria2.stateDirectory.appendingPathComponent("name-probe", isDirectory: true),
                                       sandbox: sandboxSetup(for: .aria2))
        }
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
        // Bağlama tablosu bu yenilemede bir kez okunur (her indirme için yeniden okunmaz).
        let mounts = diskProbe.mounts()
        // Madde 530: klasörün dosya sistemi bu tabloda klasör başına bir kez aranır (indirme başına değil).
        var fileSystems: [String: DestinationFileSystem] = [:]
        func fileSystem(of folder: String) -> DestinationFileSystem {
            if let known = fileSystems[folder] { return known }
            let found = DestinationFileSystem.of(folder: folder, mounts: mounts)
            fileSystems[folder] = found
            return found
        }
        for (id, transfer) in live where id.engine == .aria2 && transfer.direction == .download {
            guard !transfer.status.isDone, transfer.status != .failed,
                  let record = records[id], record.status != .stopped, record.status != .failed, record.diskWait == nil,
                  !removedTransfers.contains(id),
                  // Madde 520 (e): Çöp Sepeti'ne taşıma kaydın klasörüne (uygulamanın verdiği) dayanır, aria2'nin bildirdiğine değil.
                  let directory = record.directory.map({ URL(fileURLWithPath: $0, isDirectory: true) }) ?? transfer.directory,
                  let limit = fileSystem(of: directory.path).maxFileSize else { continue }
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

    /// Uygun olmayan adla başlayan indirmenin yeniden eklenebileceği en çok veri (32 MiB): yeniden başlatma yalnızca bunu
    /// yeniden indirir. Ad ilk yanıtla gelir ve sonraki yenileme (en geç 1 s) çoğunlukla çok daha azını görür; aria2'nin
    /// oturumundan süren daha dolu bir indirme eski adıyla kalır.
    nonisolated static let portableRestartLimit: Int64 = 32 << 20
    /// Diskin adı reddettiği aria2 hataları: "could not create new file" (16) ve "file I/O error" (17).
    nonisolated static let portableRestartErrorCodes: Set<String> = ["16", "17"]

    /// Madde 530: aria2 durumu ve eşlenmiş aktarımı (ham durum `following` ve `errorCode` için). Durumlar okunduktan sonra
    /// bir kez eşlenir; ön geçişler ve birleştirme aynı listeyi kullanır, durumlar yeniden okununca yeniden eşlenir.
    typealias MappedAria2Status = (status: JSONValue, transfer: Transfer)

    /// Eşlenebilen durumlar (`Aria2Mapper.transfer` nil verenler, kaldırılmış indirmeler ve Metalink üst kayıtları, yok).
    /// Madde 520 (e): aria2'nin her yanıtı buradan geçer (yenileme, ön geçişler, çıkışın son okuması); bildirdiği yol
    /// uygulamanın o indirme için seçtiği klasörün dışındaysa aktarım yolsuz eşlenir (`confineReportedPath`).
    func mappedAria2(_ statuses: [JSONValue]) -> [MappedAria2Status] {
        statuses.compactMap { status -> MappedAria2Status? in
            guard var transfer = Aria2Mapper.transfer(from: status) else { return nil }
            confineReportedPath(&transfer, following: status["following"]?.string)
            return (status, transfer)
        }
    }

    /// Madde 82, adı ancak eklendikten sonra bilinen indirme: aria2 `Content-Disposition` adını yanıt gelince kullanır. Adı
    /// yalnızca aralıksız GET'te veren sunucu, yanıt vermeyen ya da zaman aşımına uğrayan ad sorusu (`ServerFileName`)
    /// `out`'suz eklenir ve aria2 FAT ya da exFAT klasörüne `a:b?.txt` gibi uygun olmayan bir ad yazar (ya da disk adı
    /// reddedince yazamayıp 16 ya da 17 ile hata verir). Böyle bir indirme anlamlı veri yazmadan görülünce aria2'den
    /// kaldırılır (`remove`: durdurur, sonucunu siler), yalnızca kendi boş ya da yarım dosyası ve `.aria2` dosyası Çöp
    /// Sepeti'ne taşınır (`DownloadTrash`: klasörün içinde, kalıcı silme yok) ve aynı bağlantı aynı klasöre, aynı özetle,
    /// ad sorusunun kuralıyla (`portableAria2Output`) bulunan uygun bir `out` adıyla yeniden eklenir. Kayıt başına bir kez
    /// (`portableRestart`): yeni kayıt bir daha yeniden başlatılmaz, eklenemeyen kayıt hatalı kalır.
    /// - Returns: aria2'de bir şey değişti (durumlar yeniden okunmalı).
    func restartUnportableAria2Names(_ statuses: [MappedAria2Status], client: Aria2Client) async -> Bool {
        guard !isTerminating else { return false }
        var changed = false
        var given: [String: Set<String>] = [:]
        for (status, transfer) in statuses {
            guard (status["following"]?.string ?? "").isEmpty else { continue }
            let id = transfer.id
            let failedOnName = transfer.status == .failed && Self.portableRestartErrorCodes.contains(status["errorCode"]?.string ?? "")
            guard transfer.direction == .download, transfer.files.count <= 1, transfer.status == .downloading || failedOnName,
                  let path = transfer.localPath, !PortableName.isPortable(path.lastPathComponent),
                  let record = records[id], record.portableRestart != true, record.fromMetalink != true,
                  record.status != .stopped, record.status != .failed, record.diskWait == nil,
                  record.note != .waitingForFolderAccess, !removedTransfers.contains(id),
                  let source = record.source ?? transfer.source, LinkClassifier.classify(source)?.kind == .web,
                  !RemoteMetalink.isMetalinkURL(source),
                  // Madde 520: yeniden eklenen indirme kaydın klasörüne (uygulamanın verdiği) gider, motorun bildirdiğine değil.
                  let directory = record.directory.map({ URL(fileURLWithPath: $0, isDirectory: true) }),
                  path.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
                  max(transfer.completedBytes, record.completedBytes) <= Self.portableRestartLimit else { continue }
            let fileSystem = destinationFileSystem(of: directory)
            guard fileSystem.restrictsNames, !fileSystem.exceedsFileSize(transfer.totalBytes) else { continue }
            // Yalnızca indirmenin kendi boş ya da yarım dosyası: düzenli bir dosya (bağlantı ya da klasör değil), sınırdan küçük.
            var info = stat()
            if lstat(path.path, &info) == 0, info.st_mode & S_IFMT != S_IFREG || Int64(info.st_size) > Self.portableRestartLimit {
                continue
            }
            let rawName = path.lastPathComponent
            let excluded = (given[directory.path] ?? []).union(unfinishedAria2TopLevels(in: directory))
            guard let output = portableAria2Output(for: source, in: directory, excluding: excluded, serverName: rawName) else { continue }
            changed = true
            // `remove` indirme gerçekten durana kadar bekler ve sonucunu siler: dosyalar ondan sonra taşınır.
            try? await client.remove(id.native)
            if (try? DownloadTrash.moveToTrash(path, engine: .aria2, inside: directory, trash: moveToTrash)) == nil {
                appLog.info(.engine, "aria2: the partial file of a download restarted under a portable name could not be moved to the Trash")
            }
            do {
                let gid = try await client.addURIs([source], directory: directory, checksum: record.expectedChecksum, output: output,
                                                   referer: record.referer)
                // Kaldırılan indirme etkindi: yeniden eklenen sıranın sonunda değil başında bekler (zaten başladıysa aria2 reddeder).
                _ = try? await client.changePosition(gid, to: 0)
                given[directory.path, default: []].insert(output)
                var restarted = TransferRecord(id: TransferID(engine: .aria2, native: gid), name: output, status: .queued, source: source,
                                               directory: directory.path, addedAt: record.addedAt, sawIncomplete: true,
                                               openWhenDone: record.openWhenDone, queueOrder: record.queueOrder, labels: record.labels,
                                               expectedChecksum: record.expectedChecksum, referer: record.referer)
                restarted.portableRestart = true
                restarted.volume = record.volume
                restarted.timeline = record.timeline
                restarted.noteEvent(.restarted)
                restarted.speedLimitKB = record.speedLimitKB
                if record.speedLimitKB != nil {
                    try? await client.changeOptions(gid, Aria2Configuration.itemLimitOptions(kilobytes: record.speedLimitKB))
                }
                records[id] = nil
                removedTransfers.insert(id)
                if selection.remove(id) != nil { selection.insert(restarted.id) }
                rekeyHistory(from: id, to: restarted.id)
                rekeySchedules(from: id, to: restarted.id)
                insertRecord(restarted)
                announceDiskRenamed([.init(old: rawName, new: output)])
                appLog.info(.engine, "aria2: a download into a FAT or exFAT folder was restarted under a portable name")
            } catch {
                // aria2'de artık yok: kayıt "motorda yok" denetimine düşmesin, hatasıyla kalır (Yeniden Dene uygun adı yine bulur).
                records[id]?.portableRestart = true
                records[id]?.status = .failed
                records[id]?.errorMessage = settings.engineError(error)
                recordsDirty = true
                if let failed = records[id] { notifyFailure(failed) }
                appLog.info(.engine, "aria2: a download into a FAT or exFAT folder could not be restarted under a portable name")
            }
        }
        if changed { saveRecords(force: true) }
        return changed
    }

    /// Madde 82, hızlı sunucu: ilk yenilemeden önce 32 MiB'tan fazlasını yazan (ya da hemen biten) indirme uygun olmayan
    /// adıyla biter. İlk kez bitmiş görülünce dosyası aynı klasörde uygun ada taşınır: yalnızca indirmenin kendi dosyası
    /// (düzenli dosya, aria2'nin boyutunda, `.aria2` dosyası yok, klasörüyle aynı birimde), ad boşsa o, doluysa Finder'daki
    /// gibi boş bir ad (`PortableName.freeName`, bitmemiş indirmelerin adları da dolu sayılır) ve
    /// `PortableName.renameExclusively` ile (var olan hiçbir öğenin yerine geçmez, anayasa 5; exFAT `RENAME_EXCL`'i
    /// desteklemez). Sonra aria2'nin sonucu silinir (aria2 bitmiş indirmeyi oturumuna zaten
    /// yazmaz) ve kayıt burada yeni adla, yeni yoluyla biter (`complete`: karantina, geçmiş ve bildirim yeni adı görür);
    /// silinemezse dosya eski adına döner ve indirme olağan yoldan biter.
    /// - Returns: aria2'de bir şey değişti (durumlar yeniden okunmalı).
    /// - Parameter atQuit: Çıkışın son aria2 okuması (`finishBeforeQuit`): son yenilemeden sonra biten indirme de uygun
    ///   adla biter (2026-11-07).
    func renameFinishedUnportableAria2Names(_ statuses: [MappedAria2Status], client: Aria2Client, atQuit: Bool = false) async -> Bool {
        guard atQuit || !isTerminating else { return false }
        var renamed: [NameCheckOutcome.Renamed] = []
        for (status, transfer) in statuses {
            guard (status["following"]?.string ?? "").isEmpty else { continue }
            let id = transfer.id
            guard transfer.direction == .download, transfer.status == .completed, transfer.files.count <= 1,
                  let path = transfer.localPath, !PortableName.isPortable(path.lastPathComponent),
                  let record = records[id], !record.status.isDone, record.fromMetalink != true, record.diskWait == nil,
                  record.status != .stopped, !removedTransfers.contains(id),
                  let source = record.source ?? transfer.source, LinkClassifier.classify(source)?.kind == .web,
                  !RemoteMetalink.isMetalinkURL(source),
                  // Madde 520 (e): ad değiştirme kaydın klasöründe (uygulamanın verdiği), aria2'nin bildirdiğinde değil.
                  let directory = record.directory.map({ URL(fileURLWithPath: $0, isDirectory: true) }) ?? transfer.directory
            else { continue }
            let rawName = path.lastPathComponent
            guard let moved = renameFinishedAria2File(path, in: directory, totalBytes: transfer.totalBytes) else { continue }
            let free = moved.name
            let target = moved.url
            // aria2 sonucu tutarsa her yenileme kayda eski yolu yazardı: önce sonuç silinir, silinemezse ad geri alınır.
            guard (try? await client.removeDownloadResult(id.native)) != nil else {
                _ = PortableName.renameExclusively(target, to: path)
                continue
            }
            var finished = record
            finished.update(from: transfer)
            finished.name = free
            finished.localPath = target.path
            finished.topItemInode = nil
            finished.finishedAt = finished.finishedAt ?? transfer.finishedAt ?? Date()
            complete(&finished, transfer: finished.transfer)
            records[id] = finished
            recordsDirty = true
            renamed.append(.init(old: rawName, new: free))
            appLog.info(.engine, "aria2: a finished download in a FAT or exFAT folder was renamed to a portable name")
        }
        guard !renamed.isEmpty else { return false }
        announceDiskRenamed(renamed)
        saveRecords(force: true)
        return true
    }

    /// Bitmiş tek dosyalık bağlantı indirmesinin uygun olmayan adlı dosyası aynı klasörde uygun ada taşınır: yalnızca
    /// klasörü FAT ya da exFAT olan, klasörün doğrudan içindeki, klasörüyle aynı birimdeki kendi düzenli dosyası (bilinen
    /// boyutta), yanında `.aria2` dosyası yokken; ad `PortableName.freeName` (bitmemiş indirmelerin adları da dolu sayılır),
    /// taşıma `PortableName.renameExclusively` (hiçbir öğenin yerine geçmez). Yenilemede, çıkışın son okumasında ve bir
    /// sonraki açılışta (`Aria2Leftover`) aynı kurallar. - Returns: Yeni ad ve yol; taşınmadıysa nil.
    func renameFinishedAria2File(_ path: URL, in directory: URL, totalBytes: Int64?) -> (name: String, url: URL)? {
        guard !PortableName.isPortable(path.lastPathComponent),
              path.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              destinationFileSystem(of: directory).restrictsNames else { return nil }
        var info = stat()
        var folderInfo = stat()
        var control = stat()
        guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              lstat(directory.path, &folderInfo) == 0, folderInfo.st_mode & S_IFMT == S_IFDIR, info.st_dev == folderInfo.st_dev,
              totalBytes.map({ $0 == Int64(info.st_size) }) ?? true,
              lstat(path.path + ".aria2", &control) != 0 else { return nil }
        guard let free = PortableName.freeName(for: path.lastPathComponent, in: directory,
                                               excluding: unfinishedAria2TopLevels(in: directory)) else { return nil }
        let target = directory.appendingPathComponent(free)
        guard PortableName.renameExclusively(path, to: target) else {
            appLog.info(.engine, "aria2: a finished download in a FAT or exFAT folder could not be renamed to a portable name")
            return nil
        }
        return (free, target)
    }
}
