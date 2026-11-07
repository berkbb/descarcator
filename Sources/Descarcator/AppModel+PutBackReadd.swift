// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Geri Koy'dan sonra aktarımı listeye geri ekleme (madde 501)

/// "Kaldır ve Verileri Çöp Sepeti'ne Taşı" kaldırılan aktarımın kaydını yalnızca bellekte tutar. Geri Koy (balonun Geri
/// Al'ı ya da Aktarım Geçmişi) o aktarımın Çöp Sepeti'ne giden öğelerinin hepsini kendi yollarına, yeni ad almadan koyarsa
/// aktarım listeye geri eklenir; hiçbir şey kendiliğinden inmeye başlamaz:
/// - aria2: aynı bağlantı aynı klasöre, dosyanın adıyla duraklatılmış eklenir (`.aria2` denetim dosyası da yerine dönmüş
///   olmalı; yoksa sürdürülünce aria2 "ad.1" yazardı). Biten indirme (aria2 bitenleri tutmaz) kaydıyla "bitti" döner.
/// - rclone: kayıt duraklatılmış (biten indirme "bitti") geri konur.
/// - Transmission: kaldırılmadan önce daemon'un .torrent dosyası, dosya seçimi, öncelikleri ve kendi ayarları (hız, oran ve
///   boşta kalma sınırları) belleğe okunur; aynı klasöre "var olan veriyi kullan"la, başlatılmadan eklenir, seçim ve ayarlar
///   doğrulamadan önce geri yazılır, Transmission veriyi doğrular (satır duraklatılmış, tamamsa "bitti" döner). .torrent dosyası
///   okunamadıysa ya da torrentin adı değiştiyse ("ikisini de tut", diske uygun ad) yalnızca veri döner. Bilgisi gelmemiş
///   magnetin diskte verisi yoktur, Çöp Sepeti'ne bir şey gitmez.
/// Öğe yeni adla konduysa ("ad 2"), Çöp Sepeti'nde kaldıysa ya da kayıt artık bellekte değilse yalnızca veri döner (önceki
/// gibi). Günlüğe yalnızca sayılar yazılır. Yeniden açılış: geçmiş kaydı duran kayıtların küçük bir kopyası
/// `<destek>/put-back-records.json`'dadır (`PutBackReaddStore`: 0600, en çok 50, .torrent en çok 2 MB; geçmiş kaydı gidince
/// kopya da gider), açılışta belleğe okunur. Metalink dosyaları (yeniden eklemek bütün belgeyi yeniden açardı) ve eşitleme
/// çalışmaları (çift yeniden çalışır) yeniden eklenmez.
extension AppModel {
    struct RemovedForPutBack {
        let record: TransferRecord
        let items: [TrashedItem]
        /// Torrentte daemon'un .torrent dosyasının içeriği (en çok `TorrentMetainfo.maxFileBytes`); yoksa torrent yeniden
        /// eklenmez.
        var metainfo: Data?
        /// Torrentin dosya seçimi ve öncelikleri (daemon sırasıyla, yollarıyla) ve kendi ayarları (hız sınırları, oran ve
        /// boşta kalma sınırı); okunamadıysa nil, torrent varsayılanlarla döner.
        var files: TorrentFileSelection?
        var options: TorrentOptions?
    }

    /// Kaldırılmadan önce daemon'dan okunan torrent: .torrent dosyası, dosya seçimi ve kendi ayarları.
    struct TorrentForPutBack {
        var metainfo: Data
        var files: TorrentFileSelection?
        var options: TorrentOptions?
    }

    static let removedForPutBackLimit = PutBackReaddStore.limit

    var putBackRecordStore: PutBackReaddStore {
        PutBackReaddStore(url: supportDirectory.appendingPathComponent(PutBackReaddStore.fileName))
    }

    /// Açılışta (geçmişten sonra): geçmişte Çöp Sepeti'ndeki öğesi duran kayıtlar.
    func loadRemovedForPutBack() {
        removedForPutBack = PutBackReaddStore.pruned(putBackRecordStore.load(), history: transferHistory).map(RemovedForPutBack.init)
    }

    /// Bellekteki kayıtlardan geçmişte öğesi duranlar yazılır (kaldırmadan, Geri Koy'dan ve geçmiş silinince sonra).
    func saveRemovedForPutBack() {
        let kept = PutBackReaddStore.pruned(removedForPutBack.map(\.kept), history: transferHistory)
        do {
            try putBackRecordStore.save(kept)
        } catch {
            appLog.warning(.app, "Put Back: the removed transfers could not be saved for a relaunch (error \((error as NSError).code))")
        }
    }

    /// Torrent Transmission'dan bırakılmadan önce: daemon'un .torrent dosyası (bilgi özeti torrentinkiyle aynı), dosya
    /// seçimi, öncelikleri ve kendi ayarları (Ayrıntılar'ın okuduğu gibi: `torrent-get`, `TransmissionMapper.detail`). Ad
    /// denetimini bekleyen torrentin verisi hazırlık klasöründedir, okunmaz.
    func torrentForPutBack(_ transfer: Transfer, record: TransferRecord?) async -> TorrentForPutBack? {
        guard let record, transfer.engine == .transmission, transfer.direction == .download, record.nameCheck == nil,
              let data = try? await torrentFileData(transfer.id) else { return nil }
        var kept = TorrentForPutBack(metainfo: data)
        if let client = await transmission.client,
           let torrent = try? await client.torrents(fields: ["hashString", "files", "fileStats"] + TorrentOptions.fields,
                                                    hashes: [transfer.id.native]).first {
            let detail = TransmissionMapper.detail(from: torrent)
            if !detail.files.isEmpty {
                kept.files = TorrentFileSelection(paths: detail.files.map(\.path), wanted: detail.files.map(\.isWanted),
                                                  priorities: detail.files.map(\.priority))
            }
            kept.options = detail.options
        }
        return kept
    }

    func keepForPutBack(_ record: TransferRecord, items: [TrashedItem], torrent: TorrentForPutBack? = nil) {
        guard record.direction == .download, record.id.engine != .transmission || torrent != nil, !items.isEmpty else { return }
        removedForPutBack.append(RemovedForPutBack(record: record, items: items, metainfo: torrent?.metainfo, files: torrent?.files,
                                                   options: torrent?.options))
        if removedForPutBack.count > Self.removedForPutBackLimit {
            removedForPutBack.removeFirst(removedForPutBack.count - Self.removedForPutBackLimit)
        }
    }

    /// Bu Geri Koy'un dokunduğu kayıtlar bellekten çıkar; verisinin hepsi kendi yerine dönenler yeniden eklenmek üzere verilir.
    func takeRemovedForPutBack(after outcome: TrashPutBack.Outcome) -> [RemovedForPutBack] {
        let touched = Set(outcome.placed.map(\.trashed))
        guard !touched.isEmpty else { return [] }
        var readds: [RemovedForPutBack] = []
        removedForPutBack.removeAll { removed in
            guard removed.items.contains(where: { touched.contains($0.trashed) }) else { return false }
            if outcome.putBackInPlace(removed.items) { readds.append(removed) }
            return true
        }
        return readds
    }

    func readdAfterPutBack(_ readds: [RemovedForPutBack]) async {
        var back: [String] = []
        for removed in readds where await readdRemoved(removed) {
            back.append(removed.record.name)
        }
        appLog.info(.transfer, "Re-added after Put Back: \(back.count) transfer(s), paused; \(readds.count - back.count) not re-added")
        guard !back.isEmpty else { return }
        saveRecords(force: true)
        saveHistory(force: true)
        let message = back.count == 1 ? settings.t(.toastPutBackReaddedOne, OpenSafety.visibleName(back[0]))
            : settings.t(.toastPutBackReaddedMany, back.count)
        showToast(message, systemImage: "arrow.uturn.backward")
        await refresh()
    }

    /// - Returns: Aktarım listede yeniden.
    private func readdRemoved(_ removed: RemovedForPutBack) async -> Bool {
        var record = removed.record
        guard record.direction == .download, record.nameCheck == nil, records[record.id] == nil, !isTerminating else { return false }
        if record.id.engine == .transmission { return await readdRemovedTorrent(removed) }
        guard let path = record.localPath else { return false }
        record.pausedForBattery = false
        record.pausedForQueueHold = false
        record.diskWait = nil
        let originals = Set(removed.items.map(\.original))
        switch record.id.engine {
        case .aria2:
            guard originals.contains(path), let source = record.source, record.fromMetalink != true, !RemoteMetalink.isMetalinkURL(source),
                  LinkClassifier.classify(source)?.kind == .web else { return false }
            if record.status == .completed {
                insertRecord(record)
                reopenHistoryRun(of: removed.record, as: record.id)
                return true
            }
            guard originals.contains(path + ".aria2") else { return false }
            let file = URL(fileURLWithPath: path)
            let folder = file.deletingLastPathComponent()
            guard await prepareFolderAccess(folder, for: .aria2), let client = await aria2.client else { return false }
            do {
                let id = try await readdPausedAria2(record, in: folder, file: file, client: client)
                reopenHistoryRun(of: removed.record, as: id)
                return true
            } catch {
                return false
            }
        case .transmission:
            return false
        case .rclone:
            guard let spec = record.rclone, spec.sync == nil, originals.contains(path) || originals.contains(path + ".partial")
            else { return false }
            record.rclone?.jobID = nil
            if record.status != .completed {
                record.status = .paused
                record.note = nil
                record.errorMessage = nil
            }
            insertRecord(record)
            reopenHistoryRun(of: removed.record, as: record.id)
            return true
        }
    }

    /// Torrent aynı klasöre "var olan veriyi kullan"la, başlatılmadan eklenir (`addTorrentChecked`: hazırlık klasörü, ad
    /// denetimi, `torrent-set-location` `move: false`, doğrulama). Torrentin adı değiştiyse eklenmez: hedefte o adla duran
    /// başka bir öğe torrentin verisi sanılırdı. Yarım indirme klasöründeki torrent yalnızca o klasör ayarı aynıysa eklenir.
    private func readdRemovedTorrent(_ removed: RemovedForPutBack) async -> Bool {
        let record = removed.record
        guard let data = removed.metainfo, let info = try? TorrentMetainfo.parse(data),
              info.infoHash?.lowercased() == record.id.native.lowercased(), info.name == record.name,
              let directory = record.directory else { return false }
        let folder = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
        let top = folder.appendingPathComponent(info.name).path
        let originals = Set(removed.items.map { URL(fileURLWithPath: $0.original).standardizedFileURL.path })
        guard originals.contains(top) || originals.contains(top + ".part") else { return false }
        var destination = folder
        if let final = record.finalDirectory {
            destination = URL(fileURLWithPath: final, isDirectory: true)
            guard incompleteFolder(for: destination)?.standardizedFileURL.path == folder.path else { return false }
        }
        do {
            // Dosya seçimi, öncelikler ve kendi ayarları ad denetiminden (ve doğrulamadan) önce geri yazılır.
            switch try await addTorrentChecked(.metainfo(data), to: destination, starts: false, choice: .useExisting,
                                               files: removed.files, labels: record.labels, options: removed.options) {
            case .added(let id, .placed), .added(let id, .waiting):
                // Geçmişteki çalışma aynı ekleme zamanıyla eşleşir.
                records[id]?.addedAt = record.addedAt
                recordsDirty = true
                reopenHistoryRun(of: record, as: id)
                return true
            case .duplicate, .added:
                return false
            }
        } catch {
            return false
        }
    }

    /// Çalışma (aynı ekleme zamanı) sürüyor: kaldırılınca yazılan "kaldırıldı" kaydı silinir (biterken yenisi yazılır); bitmiş
    /// ya da hatalı çalışmanın kaydından kaldırılma işareti kalkar ve kayıt yeni kimliğe taşınır.
    private func reopenHistoryRun(of record: TransferRecord, as id: TransferID) {
        let key = record.id.description
        guard let index = transferHistory.lastIndex(where: { entry in
            entry.transferID == key && entry.removedAt != nil && abs(entry.startedAt.timeIntervalSince(record.addedAt)) < 1
        }) else { return }
        if transferHistory[index].result == .removed {
            transferHistory.remove(at: index)
        } else {
            transferHistory[index].removedAt = nil
            transferHistory[index].transferID = id.description
        }
        historyDirty = true
    }
}

extension AppModel.RemovedForPutBack {
    /// Diskteki kopyası (`PutBackReaddStore`).
    var kept: PutBackKeptRecord {
        PutBackKeptRecord(record: record, items: items, metainfo: metainfo,
                          files: files.map { KeptTorrentFiles(paths: $0.paths, wanted: $0.wanted, priorities: $0.priorities) },
                          options: options)
    }

    init(_ kept: PutBackKeptRecord) {
        self.init(record: kept.record, items: kept.items, metainfo: kept.metainfo,
                  files: kept.files.map { AppModel.TorrentFileSelection(paths: $0.paths, wanted: $0.wanted, priorities: $0.priorities) },
                  options: kept.options)
    }
}
