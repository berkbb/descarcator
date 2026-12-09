// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Torrentin verisini taşıma ("Verileri Taşı…", madde 15)

/// `torrent-set-location` `move: true` hedefte aynı adlı bir dosyanın üzerine sormadan yazar (`rename(2)`; Transmission 4.1.4
/// `tr_file_move`). Bu yüzden taşımadan önce torrentin üst öğesi ve bütün dosyaları (".part" adlarıyla da) hedefte denetlenir,
/// eklemedeki kurallarla (reflexion episode 46): ad boşsa doğrudan taşınır; kullanılıyorsa kullanıcı seçer — ikisini de tut
/// (varsayılan; torrent hem bulunduğu hem gideceği klasörde boş bir adla yeniden adlandırılıp taşınır) ya da yerine koy
/// (ikinci onaydan sonra var olan öğe önce Çöp Sepeti'ne). Hedef klasöre önce kum havuzu izni alınır (`prepareFolderAccess`;
/// daemon yalnızca boştayken yeniden başlar).
extension AppModel {
    /// Taşınabilir mi: adları denetlenmiş, bilgisi gelmiş ve şu an taşınmayan bir torrent.
    func canMoveData(_ transfer: Transfer) -> Bool {
        if transfer.engine == .aria2 { return canMoveAria2Data(transfer) }
        // Diski bekleyen torrentin verisi takılı olmayan diskte (madde 67): "Başka Klasöre İndir…" kullanılır.
        return transfer.engine == .transmission && records[transfer.id]?.nameCheck == nil && transfer.status != .stopped
            && transfer.status != .waitingForDisk
            && transfer.status != .fetchingMetadata && transfer.totalBytes != nil && !movingTransfers.contains(transfer.id)
    }

    /// Hedef seçildi: ad boşsa taşır, kullanılıyorsa sorar.
    func requestMoveData(_ id: TransferID, to target: URL) {
        Task { await prepareMoveData(id, to: target) }
    }

    /// - Returns: Sorulmadan taşındı mı (testler için; soru `alert`'tedir).
    @discardableResult
    func prepareMoveData(_ id: TransferID, to target: URL) async -> Bool {
        if id.engine == .aria2 { return await moveAria2Data(id, to: target) }
        guard let transfer = transfer(id), canMoveData(transfer), let client = await transmission.client else { return false }
        do {
            guard let torrent = try await client.torrents(fields: ["hashString", "files", "downloadDir"], hashes: [id.native]).first,
                  let current = torrent["downloadDir"]?.string.map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return false }
            // Madde 523: Transmission önceki taşımayı beklemenin dışında bitirmişse kayıt önce hedefe alınır (aynı klasör
            // yeniden seçildiyse de eski taşıma kayıtta kalmaz).
            adoptFinishedMove(id, at: current, localPath: nil, engineFailed: transfer.status == .failed)
            guard current.standardizedFileURL.path != target.standardizedFileURL.path else { return false }
            let paths = TransmissionMapper.detail(from: torrent).files.map(\.path)
            // Madde 523: yarıda kalmış taşımanın hedefi yeniden seçildi; kendi taşınmış yarısı çakışma değildir (denetim taşımadadır).
            if let pending = records[id]?.moveTarget,
               URL(fileURLWithPath: pending, isDirectory: true).standardizedFileURL.path == target.standardizedFileURL.path {
                return await moveTorrentData(id, to: target, choice: .keepBoth)
            }
            guard let conflict = TorrentNames.conflict(paths: paths, in: target) else {
                // Adı hedefte yalnızca başka bir torrent tutuyorsa (madde 521) sorulacak bir öğe yoktur: boş adla taşınır.
                return await moveTorrentData(id, to: target, choice: .keepBoth)
            }
            let keptBoth = TorrentNames.freeName(for: conflict.name, isFile: conflict.isFile, in: [target, current],
                                                 reserved: torrentNamesInUse(in: [target], except: id))
            let name = OpenSafety.visibleName(conflict.name)
            alert = AlertItem(
                title: settings.t(.moveDataConflictTitle, name),
                message: settings.t(.moveDataConflictMessage, OpenSafety.visibleName(keptBoth)),
                actionTitle: settings.t(.torrentNameKeepBothShort),
                action: { [weak self] in Task { await self?.moveTorrentData(id, to: target, choice: .keepBoth) } },
                secondaryTitle: settings.t(.sameNameReplaceButton),
                secondaryAction: { [weak self] in self?.confirmReplaceForMove(id, name: name, to: target) },
                secondaryIsDestructive: true
            )
            return false
        } catch {
            showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            return false
        }
    }

    /// "Yerine koy" için ikinci onay.
    private func confirmReplaceForMove(_ id: TransferID, name: String, to target: URL) {
        // Önceki uyarı kapandıktan sonra gösterilir (kapanış uyarıyı sıfırlar).
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self else { return }
            alert = AlertItem(title: settings.t(.moveDataReplaceTitle, name), message: settings.t(.moveDataReplaceMessage),
                              actionTitle: settings.t(.sameNameReplaceButton),
                              action: { [weak self] in Task { await self?.moveTorrentData(id, to: target, choice: .replace) } },
                              isDestructive: true)
        }
    }

    /// Torrentin verisini taşır. `choice`: ad hedefte kullanılıyorsa ikisini de tut ya da (onaylanmış) yerine koy.
    /// - Parameter automatic: Yarım indirme klasöründen hedefe kendiliğinden taşıma (madde 22): klasör izni beklenirken
    ///   sessizce sonraki yenilemeye kalır, taşındığı ayrıca söylenmez; taşınamazsa veri yarım klasörde kalır ve söylenir.
    /// - Returns: Taşındı.
    @discardableResult
    func moveTorrentData(_ id: TransferID, to target: URL, choice: TorrentNameChoice, automatic: Bool = false) async -> Bool {
        guard choice == .keepBoth || choice == .replace, movingTransfers.insert(id).inserted else { return false }
        defer { movingTransfers.remove(id) }
        cancelStartConfirmations([id])
        // Madde 523: taşıma isteği gönderildiyse taşınan dosyalar ve eski klasör (hata olursa hedefe bakılır).
        var sent: (files: [TransferFile], from: URL)?
        // Madde 523: yer beklemesi bitince torrent yalnızca taşımadan önce çalışıyorduysa başlatılır (bekleyen taşımada
        // beklemenin kaydı geçerlidir).
        let startsAfter = records[id]?.diskWait?.moveStartsAfter
            ?? transfer(id).map { $0.status.isActive || $0.status == .seeding } ?? false
        do {
            // Hedef klasöre kum havuzu izni: motor meşgulse taşıma yapılmaz (boşalınca izin gelir, kullanıcı yeniden dener).
            // İzin için yeniden başlayan motorun istemcisi yenidir; istemci bundan sonra alınır.
            guard await prepareFolderAccess(target, for: .transmission) else {
                if !automatic { alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.t(.moveDataWaitingForAccess)) }
                return false
            }
            guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
            guard let torrent = try await client.torrents(fields: ["hashString", "files", "downloadDir", "haveValid"], hashes: [id.native]).first,
                  let currentPath = torrent["downloadDir"]?.string else { return false }
            let current = URL(fileURLWithPath: currentPath, isDirectory: true)
            let paths = TransmissionMapper.detail(from: torrent).files.map(\.path)
            guard let top = TorrentNames.topLevel(of: paths) else { return false }
            // Madde 523: boş alan (başka birime taşımada) ve hedefte torrentin yarıda kalmış taşımadan kalan kendi verisi.
            let files = TransmissionMapper.detail(from: torrent).files
            guard let start = await checkMoveStart(id, files: files, from: current, to: target, automatic: automatic,
                                                   startsAfter: startsAfter) else { return false }
            var renamed: NameCheckOutcome.Renamed?
            // Seçimden sonra hedef değişmiş olabilir: yeniden denetlenir.
            // Madde 521: hedefte başka bir torrentin tuttuğu ad da kullanılıyordur (diskte henüz dosyası olmasa da).
            let reserved = torrentNamesInUse(in: [target], except: id)
            let onDisk = TorrentNames.conflict(paths: paths, in: target) != nil
            if !start.resumes, onDisk || TorrentNames.conflict(paths: paths, in: target, reserved: reserved) != nil {
                switch choice {
                case .replace where onDisk:
                    for item in TorrentNames.itemsToReplace(name: top.name, isFile: top.isFile, in: target) {
                        do { try moveToTrash(item) } catch {
                            alert = AlertItem(title: settings.t(.moveDataTitle),
                                              message: settings.t(.moveDataTrashFailed, OpenSafety.visibleName(top.name)))
                            return false
                        }
                    }
                default:
                    // `torrent-rename-path` bulunduğu klasörde o yoldaki öğeyi yeniden adlandırır: yalnızca o öğe torrentin
                    // kendi verisiyse (doğrulanmış veri var) ya da orada hiçbir şey yoksa yapılır (reflexion episode 46).
                    let currentItem = current.appendingPathComponent(top.name)
                    let occupied = TorrentNames.exists(currentItem) || (top.isFile && TorrentNames.exists(URL(fileURLWithPath: currentItem.path + ".part")))
                    guard !occupied || (torrent["haveValid"]?.int64 ?? 0) > 0 else {
                        alert = AlertItem(title: settings.t(.moveDataTitle),
                                          message: settings.t(.moveDataNotOwned, OpenSafety.visibleName(top.name)))
                        return false
                    }
                    let free = TorrentNames.freeName(for: top.name, isFile: top.isFile, in: [target, current], reserved: reserved)
                    let name = try await client.renamePath(id.native, path: top.name, to: free)
                    renamed = .init(old: top.name, new: name)
                }
            }
            sent = (MoveRules.renamed(files, top: top.name, to: renamed?.new ?? top.name), current)
            noteMoveStarted(id, to: target)
            try await client.setLocation([id.native], to: target, move: true)
            guard try await waitForMove(id, to: target, client: client) else { return false }
            records[id]?.directory = target.path
            records[id]?.localPath = target.appendingPathComponent(renamed?.new ?? top.name).path
            // Taşınan öğe başka bir birimde yeni bir inode alır: Çöp Sepeti denetimi ad ve boyutla yapılır (madde 480).
            records[id]?.topItemInode = nil
            // Kullanıcının taşıdığı ya da hedefine varan torrent artık yarım klasörden taşınmayı beklemez.
            records[id]?.finalDirectory = nil
            records[id]?.moveTarget = nil
            await finishMoveWait(id)
            if let renamed { records[id]?.name = renamed.new }
            recordsDirty = true
            saveRecords(force: true)
            // Yeni klasör yarım klasörün içinde olabilir ya da torrent oradan çıkmış olabilir (madde 487).
            recheckBackupExclusion()
            if let renamed {
                showToast(settings.t(.toastTorrentKeptBoth, OpenSafety.visibleName(renamed.old), OpenSafety.visibleName(renamed.new)),
                          systemImage: "doc.on.doc")
            } else if !automatic {
                showToast(settings.t(.toastMovedData, OpenSafety.visibleName(target.lastPathComponent)), systemImage: "folder")
            }
            await refresh()
            return true
        } catch {
            // Madde 523: yarıda kalan taşımada verinin bir bölümü hedeftedir; kayıt hedefi (`moveTarget`, `finalDirectory`)
            // tutmayı sürdürür ve ileti bunu söyler. Yer bittiyse torrent hedef diskte yer bekler.
            let failure = await moveFailed(id, sent: sent, to: target, error: error, startsAfter: startsAfter)
            if failure == .partial {
                alert = AlertItem(title: settings.t(.moveDataTitle),
                                  message: settings.t(.moveDataPartial, OpenSafety.visibleName(target.path)) + "\n" + settings.engineError(error))
            } else if failure != .nothingMoved {
                // Bekleyen taşımanın yeniden denemesi sessizdir (satır beklemeyi gösterir).
                if !automatic { alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.engineError(error)) }
            } else if automatic, records[id]?.finalDirectory != nil {
                // Yeniden denenmez: veri yarım klasörde kalır ve torrent orada biter (karantina, bildirim).
                records[id]?.finalDirectory = nil
                recordsDirty = true
                saveRecords(force: true)
                recheckBackupExclusion()
                alert = AlertItem(title: settings.t(.moveDataTitle),
                                  message: settings.t(.moveDataIncompleteFailed, OpenSafety.visibleName(target.path)) + "\n"
                                      + settings.engineError(error))
            } else {
                alert = AlertItem(title: settings.t(.moveDataTitle), message: settings.engineError(error))
            }
            return false
        }
    }

    /// Taşıma daemon'un oturum iş parçacığında sürer (büyük verilerde daemon bu sırada yanıt vermeyebilir); `downloadDir`
    /// hedef olunca biter, yerel hata (3) taşınamadığını söyler. - Returns: Taşındı.
    private func waitForMove(_ id: TransferID, to target: URL, client: TransmissionClient) async throws -> Bool {
        let deadline = Date().addingTimeInterval(Self.moveDataTimeout)
        while Date() < deadline {
            if let torrent = try? await client.torrents(fields: ["hashString", "downloadDir", "error", "errorString"], hashes: [id.native]).first {
                // Madde 523: önce hedefe bakılır; yarıda kalmış bir taşımanın eski yerel hatası, sürdürülüp biten taşımayı
                // başarısız göstermez (Transmission hatayı torrent başlatılınca siler).
                if torrent["downloadDir"]?.string.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }) == target.standardizedFileURL.path {
                    return true
                }
                if torrent["error"]?.int == 3, let message = torrent["errorString"]?.string, !message.isEmpty {
                    throw RPCError.engine(message)
                }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw RPCError.engine(settings.t(.moveDataTimedOut))
    }

    /// Taşımanın en uzun beklenen süresi (başka diske kopyalanan büyük torrentler).
    static let moveDataTimeout: TimeInterval = 3_600
}
