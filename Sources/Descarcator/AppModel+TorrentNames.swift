// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Torrent adları hedefte kullanılıyorsa (reflexion episode 46)

/// Transmission, hedef klasörde torrentle aynı adlı ama verisi tutmayan dosyaları eklenir eklenmez (duraklatılmış torrentte
/// de) doğrular, ".part" olarak yeniden adlandırır ve torrent başlayınca parçaları onlara yazar. Magnetlerde bu, bilgi
/// eşlerden gelir gelmez olur. Bu yüzden her eklemede:
/// 1. Torrent, Transmission'ın kendi durum klasöründe torrente özel, henüz olmayan bir hazırlık klasörüyle eklenir
///    (.torrent dosyaları ve adresleri duraklatılmış; magnet bilgisini ancak çalışırken aldığından "Hemen başlat" seçiliyse
///    çalışır). Orada denetlenecek ya da adı değiştirilecek hiçbir kullanıcı dosyası yoktur.
/// 2. Dosya listesi bilinince (magnette bilgi gelince, ilk yenilemede) torrent durdurulur, yolları hedefte denetlenir:
///    ad kullanılıyorsa seçim uygulanır (ikisini de tut: `torrent-rename-path` ile "ad 2"; atla; var olan veriyi kullan;
///    yerine koy: var olan öğe önce Çöp Sepeti'ne).
/// 3. Torrent `torrent-set-location` (`move: false`) ile hedefe alınır ve ancak ondan sonra başlatılır. Hazırlık klasörüne
///    inen veri (magnetin bilgisi ile durdurulması arasında) uygulamanındır: silinir, torrent yeniden doğrulanır.
/// Zaten listede olan torrentlere dokunulmaz (yeniden doğrulanmazlar). Ekleme penceresi .torrent dosyalarında çakışmayı
/// eklemeden önce gösterir ve seçtirir; doğrudan eklemeler, Bağlantı Ekle ve magnetler "ikisini de tut"u uygular ve söyler.
extension AppModel {
    /// Hazırlık klasörlerinin kökü: Transmission'ın durum klasöründe (kum havuzunda her zaman yazabilir, öbür motorlar
    /// okuyamaz).
    var torrentStagingDirectory: URL { transmission.configDirectory.appendingPathComponent("adding", isDirectory: true) }

    enum TorrentAddSource {
        /// .torrent dosyasının içeriği.
        case metainfo(Data)
        /// .torrent adresi (daemon indirir).
        case url(String)
        /// Magnet bağlantısı (dosya listesi eşlerden gelir).
        case magnet(String)
    }

    /// Ekleme penceresinin dosya seçimi (.torrent dosyasındaki sırayla).
    struct TorrentFileSelection {
        var paths: [String]
        var wanted: [Bool]
        var priorities: [TorrentPriority]

        var isDefault: Bool { !wanted.contains(false) && !priorities.contains { $0 != .normal } }
    }

    enum NameCheckOutcome: Equatable {
        /// Hedefte; `renamed`: ad kullanılıyordu, "ikisini de tut" ile (eski ad, yeni ad).
        /// `inner`: FAT ve exFAT diskinde adı değişen iç dosyalar ve klasörler (madde 200).
        /// `tooLarge`: FAT32 diskine sığmadığı için seçimden çıkarılan dosyaların adları (madde 202).
        case placed(renamed: Renamed?, inner: [Renamed] = [], tooLarge: [String] = [])
        /// Seçili dosyaların hiçbiri FAT32 diskine sığmıyor (madde 202): torrent Transmission'dan kaldırıldı (hazırlık
        /// klasörüyle), kaydı notuyla "durduruldu" olarak listede kalır; hedefe hiçbir şey yazılmadı.
        case stoppedTooLarge(String)
        /// Dosya listesi henüz yok (magnet): ilk yenilemelerden biri denetler.
        case waiting
        /// Ad kullanılıyordu ve "atla" seçildi: torrent eklenmedi.
        case skipped
        /// Torrent eklenemedi (hata gösterildi); hedefe hiç dokunulmadı.
        case failed

        struct Renamed: Equatable {
            let old: String
            let new: String
            /// Ad FAT ya da exFAT diskte kullanılamayan karakterler içerdiği için değişti (madde 82; "ikisini de tut" değil).
            var forDisk = false
        }
    }

    enum TorrentAddOutcome: Equatable {
        case duplicate
        case added(TransferID, NameCheckOutcome)
    }

    /// Torrenti hazırlık klasörüyle ekler, kaydını yazar ve dosya listesi biliniyorsa adlarını hemen denetler.
    /// - Parameters:
    ///   - starts: Denetimden sonra başlatılsın (klasör izni yoksa izin gelince).
    ///   - choice: Ad kullanılıyorsa ne yapılacağı (`replace` yalnızca ikinci onaydan sonra).
    ///   - announces: Sonucu (yeni ad, atlama) kendisi söyler; toplu eklemeler kendileri özetler.
    ///   - followsFolderRules: `destination` varsayılan klasördür; dosya listesi bilinince klasörü indirme klasörü kuralları
    ///     seçer (madde 71).
    ///   - options: Torrentin kendi ayarları (Geri Koy'dan sonra yeniden eklenen torrent, madde 501); dosya seçimiyle aynı
    ///     `torrent-set`'te, ad denetiminden (ve doğrulamadan) önce yazılır.
    func addTorrentChecked(_ source: TorrentAddSource, to destination: URL, starts: Bool, choice: TorrentNameChoice = .keepBoth,
                           files selection: TorrentFileSelection? = nil, announces: Bool = false,
                           labels: [String] = [], followsFolderRules: Bool = false,
                           options: TorrentOptions? = nil) async throws -> TorrentAddOutcome {
        // Yarım indirme klasörü açıksa (madde 22) torrent orada iner, bitince hedefe taşınır.
        let incomplete = incompleteFolder(for: destination)
        // Klasör izni şimdiden istenir (motor boşsa hemen yeniden başlatılır); sonuç denetimin sonunda yeniden okunur.
        _ = await prepareFolderAccess(incomplete ?? destination, for: .transmission)
        if incomplete != nil {
            _ = await prepareFolderAccess(destination, for: .transmission)
            // Yarım klasör izin istenirken yeniden oluşturulmuş olabilir: Time Machine dışında tutulur (madde 458).
            Task { await applyBackupExclusions() }
        }
        guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
        try PrivateFiles.directory(torrentStagingDirectory)
        let staging = torrentStagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let added: TransmissionClient.Added
        var origin: String?
        let labels = TransferLabels.normalized(labels)
        switch source {
        case .metainfo(let data): added = try await client.add(metainfo: data, directory: staging, paused: true, labels: labels)
        case .url(let link):
            origin = link
            added = try await client.add(link: link, directory: staging, paused: true, labels: labels)
        case .magnet(let link):
            origin = link
            added = try await client.add(link: link, directory: staging, paused: !starts, labels: labels)
        }
        let id = TransferID(engine: .transmission, native: added.hash)
        // Zaten listede: Transmission hiçbir şeyi değiştirmez, torrent yeniden doğrulanmaz.
        if added.isDuplicate {
            // Madde 524: listeden kaldırılmış ama Transmission'ın bırakmadığı (çağrı başarısız oldu) torrent yeniden eklendi.
            if isRemovedButKeptByEngine(id) {
                let held = try? await client.torrents(fields: ["hashString", "downloadDir"], hashes: [added.hash]).first?["downloadDir"]?.string
                readoptRemovedTorrent(id, name: added.name, source: origin, labels: labels, engineFolder: held,
                                      chosen: incomplete ?? destination, final: incomplete == nil ? nil : destination)
            }
            return .duplicate
        }
        // Yenileme bu torrenti kendisi denetlemeye kalkmasın (arada bekleme noktası yok).
        nameChecksInFlight.insert(id)
        defer { nameChecksInFlight.remove(id) }
        let magnet = if case .magnet = source { true } else { false }
        insertRecord(TransferRecord(id: id, name: added.name, status: magnet && starts ? .fetchingMetadata : .paused, source: origin,
                                    directory: (incomplete ?? destination).path,
                                    nameCheck: TorrentNameCheck(choice: choice, starts: starts, staging: staging.path,
                                                                followsFolderRules: followsFolderRules),
                                    finalDirectory: incomplete == nil ? nil : destination.path, labels: labels))
        saveRecords(force: true)
        let selection = selection.flatMap { $0.isDefault ? nil : $0 }
        if selection != nil || options != nil {
            do {
                var values = options?.values ?? [:]
                if let selection {
                    let daemonFiles = try await client.torrents(fields: ["hashString", "files"], hashes: [added.hash]).first
                        .map { TransmissionMapper.detail(from: $0).files.map(\.path) } ?? []
                    let choice = TorrentFileChoice.mapped(paths: selection.paths, wanted: selection.wanted, priorities: selection.priorities,
                                                          onto: daemonFiles)
                    values.merge(TorrentFileChoice.arguments(wanted: choice.wanted, priorities: choice.priorities)) { $1 }
                }
                try await client.set([added.hash], values)
            } catch {
                await discardStagedTorrent(id)
                throw error
            }
        }
        return .added(id, await performNameCheck(id, announces: announces))
    }

    /// Madde 524: kaydı kaldırılmış ama motorun bırakması onaylanmamış torrent (bekleyen bırakma ya da bu oturumda
    /// kaldırılanlar arasında, kaydı yok).
    func isRemovedButKeptByEngine(_ id: TransferID) -> Bool {
        records[id] == nil && (pendingEngineRemovals.contains(id) || removedTransfers.contains(id))
    }

    /// Madde 524: böyle bir torrent yeniden eklenince (Transmission "zaten var" der, hiçbir şeyi değiştirmez) satırı geri
    /// gelir ve bekleyen bırakma düşer (`insertRecord`); yoksa görünmeden sürer ve motor yeniden başlayınca kaldırılırdı.
    /// Verilere ve motordaki torrente dokunulmaz; durumu sonraki yenileme yazar. Kaydın klasörü yalnızca motorun tuttuğu
    /// klasör şimdi seçilen klasörse yazılır (motorun bildirdiği klasör tek başına kayda ve kum havuzu iznine geçmez, madde 520).
    /// - Parameter final: Seçilen klasör yarım indirme klasörüyse (madde 22) bitince taşınacağı hedef.
    func readoptRemovedTorrent(_ id: TransferID, name: String, source: String?, labels: [String], engineFolder: String?, chosen: URL,
                               final: URL? = nil) {
        guard isRemovedButKeptByEngine(id) else { return }
        let sameFolder = engineFolder.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path } == chosen.standardizedFileURL.path
        insertRecord(TransferRecord(id: id, name: name, status: .paused, source: source, directory: sameFolder ? chosen.path : nil,
                                    finalDirectory: sameFolder ? final?.path : nil, labels: labels))
        saveRecords(force: true)
        appLog.info(.torrent, "A torrent removed from the list but still held by Transmission was added again; its row is back",
                    detail: "id: \(id.description)")
    }

    /// Yenilemede: dosya listesi gelen (magnet) ve adları henüz denetlenmemiş torrentler.
    func checkPendingNames(live: [TransferID: Transfer]) {
        // Diski bekleyen torrentin adları disk gelince denetlenir (madde 67).
        for (id, record) in records where record.nameCheck != nil && record.diskWait == nil && !nameChecksInFlight.contains(id) {
            guard let transfer = live[id], transfer.totalBytes != nil else { continue }
            nameChecksInFlight.insert(id)
            Task {
                defer { nameChecksInFlight.remove(id) }
                await performNameCheck(id, announces: true)
            }
        }
    }

    /// Madde 521: başka torrentlerin bu klasörlerde tuttuğu üst adlar (`TorrentNames.reservedKey` ile). Transmission
    /// dosyaları ilk veri gelince oluşturur; aynı üst adlı ikinci bir torrent diske bakılarak denetlenseydi ikisi aynı
    /// dosyalara yazar, birini verisiyle kaldırmak ötekinin verisini de Çöp Sepeti'ne taşırdı. Adı henüz denetlenmemiş
    /// torrentler (hazırlık klasöründekiler) sayılmaz: onlar kendi denetimlerinde boş bir ad alır.
    func torrentNamesInUse(in folders: [URL], except id: TransferID? = nil) -> Set<String> {
        let wanted = Set(folders.map { $0.standardizedFileURL.path })
        var names: Set<String> = []
        for record in records.values where record.id.engine == .transmission && record.id != id && record.nameCheck == nil {
            let used = [record.directory, record.finalDirectory].compactMap { $0 }
                .map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }
            guard used.contains(where: wanted.contains) else { continue }
            names.insert(TorrentNames.reservedKey(record.name))
            if let path = record.localPath { names.insert(TorrentNames.reservedKey(URL(fileURLWithPath: path).lastPathComponent)) }
        }
        return names
    }

    /// Adları hedefte denetler ve torrenti hedefe alır (çağıran `nameChecksInFlight`'ı tutar).
    @discardableResult
    func performNameCheck(_ id: TransferID, announces: Bool) async -> NameCheckOutcome {
        guard var record = records[id], let check = record.nameCheck, var path = record.directory else { return .placed(renamed: nil) }
        var directory = URL(fileURLWithPath: path, isDirectory: true)
        let staging = URL(fileURLWithPath: check.staging, isDirectory: true)
        do {
            guard let client = await transmission.client,
                  let torrent = try await client.torrents(fields: ["hashString", "metadataPercentComplete", "files", "fileStats"],
                                                          hashes: [id.native]).first,
                  (torrent["metadataPercentComplete"]?.double ?? 0) >= 1
            else { return .waiting }
            // Bilgi geldi: torrent durdurulur (magnet veriyi hazırlık klasörüne indiriyordu). Durdurma ertelendiği için
            // beklenir; yoksa aşağıdaki başlatma kaybolurdu.
            try await client.stopAndWait([id.native])
            var files = TransmissionMapper.detail(from: torrent).files
            // İndirme klasörü kuralları (madde 71): dosya listesi artık bilinir, hedefe hiçbir şey yazılmadı (veri yalnızca
            // hazırlık klasöründe). Kuralın klasörü hedef olur; adlar, disk ve kum havuzu izni aşağıda orada denetlenir.
            if applyFolderRule(toStaged: id, files: files) != nil, let updated = records[id], let updatedPath = updated.directory {
                record = updated
                path = updatedPath
                directory = URL(fileURLWithPath: path, isDirectory: true)
                saveRecords(force: true)
            }
            // Hedefin diski takılı değil (madde 67): adlar orada denetlenemez. Torrent hazırlık klasöründe durur ve diski
            // bekler; disk gelince denetim yeniden yapılır.
            let candidates = [directory] + (record.finalDirectory.map { [URL(fileURLWithPath: $0, isDirectory: true)] } ?? [])
            refreshDiskMounts()
            if let wait = candidates.lazy.compactMap({ self.missingDiskWait(for: $0) }).first {
                markWaiting(id, wait)
                saveRecords(force: true)
                return .waiting
            }
            let paths = files.map(\.path)
            guard let top = TorrentNames.topLevel(of: paths) else { return .waiting }
            // FAT32 hedefi (madde 202): dosya listesi ancak şimdi bilinir (magnet, izleme klasörü, doğrudan ekleme). 4 GiB'tan
            // büyük seçili dosyalar, veri hazırlık klasöründen çıkmadan seçimden çıkarılır; sığan seçili dosya kalmazsa torrent
            // başlamaz: kaldırılır, kaydı notuyla durdurulmuş kalır.
            var tooLarge: [String] = []
            if let plan = TooLargeFilePlan.make(lengths: files.map(\.length), wanted: files.map(\.isWanted),
                                                limit: candidates.compactMap { fileSizeLimit(for: $0) }.min()) {
                if plan.stops {
                    await stopTooLargeTorrent(id, name: top.name)
                    if announces { announceTooLargeStopped(top.name) }
                    return .stoppedTooLarge(top.name)
                }
                let wanted = plan.wanted(after: files.map(\.isWanted), count: files.count)
                try await client.set([id.native], TorrentFileChoice.arguments(wanted: wanted))
                for index in plan.unwanted { files[index].isWanted = false }
                tooLarge = plan.unwanted.map { (files[$0].path as NSString).lastPathComponent }
            }
            var renamed: NameCheckOutcome.Renamed?
            // Yarım indirme klasöründe inecek torrentin adı hem orada hem bitince taşınacağı hedefte denetlenir (madde 22).
            let finalDirectory = record.finalDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let folders = [directory] + (finalDirectory.map { [$0] } ?? [])
            let finalConflict = finalDirectory.flatMap { TorrentNames.conflict(paths: paths, in: $0) }
            let diskConflict = finalConflict ?? TorrentNames.conflict(paths: paths, in: directory)
            // Madde 521: ad diskte yok ama başka bir torrent tutuyor. Kullanılacak ya da yerine konacak veri yoktur; o
            // seçimler iki torrenti aynı dosyalara yazdırırdı, bu yüzden "ikisini de tut" uygulanır ("atla" atlar).
            let reserved = torrentNamesInUse(in: folders, except: id)
            let heldByTorrent = diskConflict == nil && reserved.contains(TorrentNames.reservedKey(top.name))
            let conflict = diskConflict ?? (heldByTorrent ? TorrentNames.conflict(paths: paths, in: directory, reserved: reserved) : nil)
            let choice = heldByTorrent && check.choice != .skip ? .keepBoth : check.choice
            var placement = directory
            if conflict != nil {
                switch choice {
                case .keepBoth:
                    let free = TorrentNames.freeName(for: top.name, isFile: top.isFile, in: folders, reserved: reserved)
                    // Torrent hâlâ hazırlık klasöründe: Transmission yalnızca oradaki (uygulamanın) veriyi yeniden adlandırır.
                    let name = try await client.renamePath(id.native, path: top.name, to: free)
                    renamed = .init(old: top.name, new: name)
                case .skip:
                    await discardStagedTorrent(id)
                    if announces {
                        showToast(settings.t(.toastTorrentNameSkipped, OpenSafety.visibleName(top.name)), systemImage: "forward")
                    }
                    return .skipped
                case .useExisting:
                    // Var olan veri hedefteyse torrent doğrudan oraya alınır (yarım klasöre uğramaz).
                    if finalConflict != nil, let finalDirectory { placement = finalDirectory }
                case .replace:
                    do {
                        for folder in folders {
                            for item in TorrentNames.itemsToReplace(name: top.name, isFile: top.isFile, in: folder) { try moveToTrash(item) }
                        }
                    } catch {
                        await discardStagedTorrent(id)
                        alert = AlertItem(title: settings.t(.errorAddTitle),
                                          message: settings.t(.torrentReplaceTrashFailed, OpenSafety.visibleName(top.name)))
                        return .failed
                    }
                }
            }
            // FAT ve exFAT hedefi (madde 82): üst öğenin adı Windows'un okuyamayacağı karakterler içeriyorsa torrent hâlâ hazırlık
            // klasöründeyken (hedefe veri yazılmadan) uygun, boş bir adla yeniden adlandırılır. Var olan veriyi kullanmada ad
            // var olan öğenindir, değişmez.
            var innerRenamed: [NameCheckOutcome.Renamed] = []
            if !(conflict != nil && choice == .useExisting),
               folders.contains(where: { destinationFileSystem(of: $0).restrictsNames }) {
                let current = renamed?.new ?? top.name
                // Madde 200: üst klasörün içindeki her dosya ve klasör de (en derinden başlayarak, aynı klasördeki adlarla
                // çakışmadan). Klasör henüz yalnızca hazırlık klasöründedir; hedefte bu adlarda hiçbir öğe yoktur (üst öğe
                // hedefte boş bir addadır ya da yerine koymada Çöp Sepeti'ne taşındı).
                if !top.isFile {
                    for rename in PortableName.innerRenames(of: paths.map { current + $0.dropFirst(top.name.count) }) {
                        let name = try await client.renamePath(id.native, path: rename.path, to: rename.name)
                        innerRenamed.append(.init(old: (rename.path as NSString).lastPathComponent, new: name, forDisk: true))
                    }
                }
                let safe = PortableName.sanitized(current)
                if safe != current {
                    let free = TorrentNames.freeName(for: safe, isFile: top.isFile, in: folders, reserved: reserved)
                    let name = try await client.renamePath(id.native, path: current, to: free)
                    renamed = .init(old: renamed?.old ?? top.name, new: name, forDisk: true)
                }
            }
            let stagedData = TorrentNames.exists(staging)
            try await client.setLocation([id.native], to: placement)
            if stagedData {
                // Uygulamanın kendi hazırlık verisi; torrent hedefte yeniden doğrulanır (yeni adlarda dosya yoktur).
                // Yalnızca hazırlık kökünün içindeki klasör silinir: bozuk bir kayıttaki boş ya da yabancı yol silinmez.
                removeStagingFolder(staging.path)
            }
            if stagedData || (conflict != nil && choice == .useExisting) { try await client.verify([id.native]) }
            records[id]?.nameCheck = nil
            records[id]?.directory = placement.path
            // Doğrudan hedefe alındıysa yarım klasörden taşınacak bir şey yoktur.
            if placement != directory { records[id]?.finalDirectory = nil }
            if let renamed { records[id]?.name = renamed.new }
            recordsDirty = true
            // Klasör izni yoksa (motor meşgul) torrent bekler; izin gelince "Hemen başlat" seçiliyse başlar.
            if await prepareFolderAccess(placement, for: .transmission) {
                if check.starts {
                    // Başlamadan önce boş alan (madde 67): seçilen dosyaların boyutu hedefin boş alanına ve payına sığmıyorsa
                    // torrent başlamaz, yer açılınca başlar.
                    if var placed = records[id] {
                        placed.totalBytes = placed.totalBytes ?? files.filter(\.isWanted).map(\.length).saturatingSum()
                        if let wait = diskWaitBeforeStart(placed) {
                            records[id]?.totalBytes = placed.totalBytes
                            markWaiting(id, wait)
                        } else {
                            try await transmission.client?.start([id.native])
                            // Madde 146: torrent gerçekten başladı mı, birkaç kez bakılır (kullanıcı durdurmadıysa yeniden başlatılır).
                            confirmTorrentStart(id, verifiedData: stagedData || (conflict != nil && choice == .useExisting))
                        }
                    }
                }
            } else {
                records[id]?.note = .waitingForFolderAccess
                records[id]?.staysPausedAfterFolderAccess = !check.starts
            }
            saveRecords(force: true)
            if announces {
                // "İkisini de tut"un yeni adı öncelikli; yoksa diske uygun adlar (üst öğe ve içindekiler) söylenir.
                if let renamed, !renamed.forDisk {
                    showToast(settings.t(.toastTorrentKeptBoth, OpenSafety.visibleName(renamed.old), OpenSafety.visibleName(renamed.new)),
                              systemImage: "doc.on.doc")
                } else {
                    announceDiskRenamed((renamed.map { [$0] } ?? []) + innerRenamed)
                }
                // Sığmayan dosyalar (madde 202) en son söylenir: en önemli uyarıdır.
                announceTooLargeDeselected(tooLarge)
            }
            await refresh()
            return .placed(renamed: renamed, inner: innerRenamed, tooLarge: tooLarge)
        } catch {
            // Hedefe alınamayan torrent listeden kaldırılır: hedef klasöre hiçbir zaman dokunmadan bekleyen bir torrent kalmaz.
            await discardStagedTorrent(id)
            alert = AlertItem(title: settings.t(.errorAddTitle), message: settings.engineError(error))
            return .failed
        }
    }

    /// Seçili hiçbir dosyası FAT32 diskine sığmayan torrent (madde 202): Transmission'dan (verisi silinmeden) kaldırılır,
    /// hazırlık klasörü (yalnızca uygulamanın verisi) silinir; kayıt notuyla "durduruldu" olarak listede kalır (bağlantısı
    /// kopyalanıp başka bir diske eklenebilir). Hedefe hiçbir şey yazılmadı. Madde 421: kaldırmadan önce daemon'un
    /// .torrent dosyası uygulamanın kendi klasöründe saklanır; Başka Klasöre İndir… torrenti oradan yeniden ekler.
    func stopTooLargeTorrent(_ id: TransferID, name: String) async {
        let staging = records[id]?.nameCheck?.staging
        if let data = try? await torrentFileData(id) {
            do {
                try PrivateFiles.directory(keptTorrentsDirectory)
                try PrivateFiles.write(data, to: keptTorrentFile(id))
            } catch {
                appLog.warning(.torrent, "The .torrent file of a torrent that does not fit on FAT32 could not be kept")
            }
        }
        try? await transmission.client?.remove([id.native])
        if let staging { removeStagingFolder(staging) }
        records[id]?.nameCheck = nil
        records[id]?.name = name
        records[id]?.status = .stopped
        records[id]?.note = .tooLargeForFat
        records[id]?.errorMessage = nil
        recordsDirty = true
        saveRecords(force: true)
        if let record = records[id] { recordHistory(record, result: .stopped) }
        rebuildTransfers()
    }

    /// Torrentin ineceği yarım indirme klasörü (madde 22): ayar kapalıysa ya da hedefin kendisiyse nil.
    func incompleteFolder(for destination: URL) -> URL? {
        guard let incomplete = settings.incompleteDirectory,
              incomplete.standardizedFileURL.path != destination.standardizedFileURL.path else { return nil }
        return incomplete
    }

    /// Hazırlık klasöründeki torrent Transmission'dan (verisi silinmeden) ve listeden kaldırılır; hazırlık klasörü
    /// (yalnızca uygulamanın indirdiği veri) silinir.
    func discardStagedTorrent(_ id: TransferID) async {
        let staging = records[id]?.nameCheck?.staging
        removedTransfers.insert(id)
        try? await transmission.client?.remove([id.native])
        records[id] = nil
        selection.remove(id)
        recordsDirty = true
        saveRecords(force: true)
        if let staging { removeStagingFolder(staging) }
    }

    /// Yalnızca hazırlık kökünün içindeki bir klasör silinir.
    func removeStagingFolder(_ path: String) {
        let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let root = torrentStagingDirectory.standardizedFileURL
        guard folder.deletingLastPathComponent().path == root.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: FAT32'ye sığmadığı için durdurulan torrentin .torrent dosyası (madde 421)

    /// Saklanan .torrent dosyalarının klasörü (0700; dosyalar 0600, bilgi özetiyle adlandırılır).
    var keptTorrentsDirectory: URL { supportDirectory.appendingPathComponent("kept-torrents", isDirectory: true) }

    func keptTorrentFile(_ id: TransferID) -> URL {
        keptTorrentsDirectory.appendingPathComponent(id.native.lowercased() + ".torrent")
    }

    /// FAT32'ye sığmadığı için durdurulan ve .torrent dosyası saklanan torrent: Başka Klasöre İndir… onu yeniden ekler.
    func hasKeptTooLargeTorrent(_ transfer: Transfer) -> Bool {
        guard transfer.engine == .transmission, transfer.status == .stopped, let record = records[transfer.id],
              record.note == .tooLargeForFat else { return false }
        return FileManager.default.fileExists(atPath: keptTorrentFile(transfer.id).path)
    }

    /// Saklanan .torrent dosyasıyla seçilen klasöre yeniden ekleme (ad ve FAT32 denetimleri yeniden yapılır; kayıt aynı bilgi
    /// özetini taşıdığı için yerinde güncellenir). - Returns: Torrent yeni klasöre alındı ya da dosya listesini bekliyor.
    func readdKeptTooLargeTorrent(_ id: TransferID, to folder: URL) async throws -> Bool {
        let file = keptTorrentFile(id)
        let data = try Self.readSmallFile(file)
        guard (try? TorrentMetainfo.parse(data))?.infoHash?.lowercased() == id.native.lowercased() else {
            throw TorrentFileError.mismatch
        }
        switch try await addTorrentChecked(.metainfo(data), to: folder, starts: settings.startAddedTorrents, announces: true,
                                           labels: records[id]?.labels ?? []) {
        case .added(_, .placed), .added(_, .waiting):
            try? FileManager.default.removeItem(at: file)
            return true
        case .added(_, .stoppedTooLarge):
            // Seçilen klasör de FAT32: torrent yine durduruldu ve söylendi, dosya saklı kalır.
            return false
        case .duplicate, .added:
            return false
        }
    }

    /// Açılışta: notuyla durdurulmuş bir kaydı olmayan saklı .torrent dosyaları silinir (yalnızca uygulamanın kopyaları).
    func removeUnusedKeptTorrents() {
        let used = Set(records.values.filter { $0.note == .tooLargeForFat && $0.id.engine == .transmission }
            .map { keptTorrentFile($0.id).lastPathComponent })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: keptTorrentsDirectory.path)) ?? []
        for name in names where !used.contains(name) {
            try? FileManager.default.removeItem(at: keptTorrentsDirectory.appendingPathComponent(name))
        }
    }

    /// Açılışta: hiçbir bekleyen torrentin kullanmadığı hazırlık klasörleri silinir (motor henüz başlamadı).
    func removeUnusedStagingFolders() {
        let used = Set(records.values.compactMap { $0.nameCheck?.staging }.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let root = torrentStagingDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            if !used.contains(folder.standardizedFileURL.path) { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
