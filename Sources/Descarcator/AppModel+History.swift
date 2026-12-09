// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Aktarım geçmişi (madde 72)

/// Her aktarımın bir çalışması için tek kayıt: bitince (torrentlerde indirme kısmı bitince; gönderimin durup başlaması yeni
/// kayıt değildir), hata verince, durdurulunca ya da bitmeden listeden kaldırılınca yazılır; biten ya da hatalı aktarım
/// sonra listeden kaldırılınca aynı kayda "kaldırıldı" (ve verisi Çöp Sepeti'ne taşındıysa o da) eklenir. Yeniden Dene ve
/// Başka Klasöre İndir aria2'de yeni bir kimlik verir; kayıt yeni kimliğe taşınır (aynı aktarım iki kez görünmez).
///
/// Dosya `<destek>/history.json`'dır (0600, atomik, değişince en çok `historySaveInterval`'da bir ve çıkarken yazılır),
/// UserDefaults'a hiç yazılmaz. Uygulama günlüğüne yalnızca sayılar yazılır (ad, yol, sunucu adı yok).
extension AppModel {
    static let historySaveInterval: TimeInterval = 5
    /// Veri taşıma süresinin bir yenilemede en çok eklenen kısmı: daha uzun aralıklar (uyku, askıya alma) sayılmaz.
    static let activeTimeMaxStep: TimeInterval = 30

    var historyStore: TransferHistoryStore {
        TransferHistoryStore(url: supportDirectory.appendingPathComponent(TransferHistoryStore.fileName))
    }

    /// Açılışta: okunamayan dosya kenara alınır (silinmez), okunabilen kayıtlar sürer.
    func loadHistory() {
        let loaded = historyStore.load()
        transferHistory = loaded.entries
        historyDirty = false
        guard let aside = loaded.setAside else { return }
        if loaded.skipped > 0 {
            appLog.warning(.app, "Transfer history: \(loaded.skipped) unreadable entry(ies) skipped, \(loaded.entries.count) kept; "
                           + "a copy of the file was set aside")
        } else {
            appLog.warning(.app, "Transfer history could not be read; the file was set aside and a new history was started")
            showToast(settings.t(.transferHistoryFileSetAside, aside.lastPathComponent), systemImage: "exclamationmark.triangle")
        }
    }

    /// Değiştiyse yazılır: en çok `historySaveInterval`'da bir (zorla: hemen).
    func saveHistory(force: Bool = false) {
        guard historyDirty, force || Date().timeIntervalSince(historySavedAt) >= Self.historySaveInterval else { return }
        do {
            try historyStore.save(transferHistory)
            historyDirty = false
            historySavedAt = Date()
        } catch {
            // Kayıtlar bellekte kalır; bir sonraki yenilemede yeniden denenir. Hata ayrıntısı yol taşıyabilir: yazılmaz.
            historySavedAt = Date()
            if !loggedHistorySaveFailure {
                loggedHistorySaveFailure = true
                let code = (error as NSError).code
                appLog.warning(.app, "Transfer history could not be saved (error \(code)); it is kept in memory and retried")
            }
        }
    }

    /// Aktarımın çalışmasının sonucu. Aynı çalışmanın kaydı varsa güncellenir (ör. hata verip sürdürülen torrent biter),
    /// yoksa eklenir; ayar kapalıyken hiçbir şey yazılmaz.
    /// - Parameter trashedItems: Çöp Sepeti'ne düşen öğeler (madde 454, Geri Koy).
    func recordHistory(_ record: TransferRecord, result: HistoryResult, failure: HistoryFailure? = nil, dataTrashed: Bool = false,
                       trashedItems: [TrashedItem] = []) {
        guard settings.keepTransferHistory else { return }
        var entry = TransferHistoryEntry(record: record, result: result, failure: failure, endedAt: Date(), dataTrashed: dataTrashed)
        entry.urlDigest = historyURLDigest(of: record)
        if record.direction == .download, !trashedItems.isEmpty { entry.trashedItems = trashedItems }
        if let index = TransferHistory.runIndex(of: record.id, startedAt: record.addedAt, in: transferHistory) {
            entry.id = transferHistory[index].id
            entry.dataTrashed = entry.dataTrashed || transferHistory[index].dataTrashed
            entry.trashedItems = Self.joined(transferHistory[index].trashedItems, entry.trashedItems ?? [])
            transferHistory[index] = entry
        } else {
            transferHistory.append(entry)
            trimHistory()
        }
        historyDirty = true
    }

    /// Aktarım listeden kaldırıldı: çalışmanın kaydı (bitti, hata verdi, durduruldu) "kaldırıldı" olarak işaretlenir;
    /// kaydı yoksa (bitmemiş aktarım) "kaldırıldı" sonucuyla eklenir.
    func recordRemovalInHistory(_ id: TransferID, dataTrashed: Bool, trashedItems: [TrashedItem] = []) {
        guard settings.keepTransferHistory, let record = records[id] else { return }
        let now = TransferHistory.wholeSecond(Date())
        let trashed = dataTrashed && record.direction == .download
        let items = record.direction == .download ? trashedItems : []
        if let index = TransferHistory.runIndex(of: id, startedAt: record.addedAt, in: transferHistory) {
            transferHistory[index].removedAt = now
            if trashed { transferHistory[index].dataTrashed = true }
            transferHistory[index].trashedItems = Self.joined(transferHistory[index].trashedItems, items)
        } else {
            // Madde 79: yapacak bir şeyi olmayan eşitleme çalışması geçmişe yazılmadı; listeden kalkınca da yazılmaz.
            if record.rclone?.sync != nil, record.status == .completed { return }
            var entry = TransferHistoryEntry(record: record, result: .removed, endedAt: now, dataTrashed: trashed)
            entry.urlDigest = historyURLDigest(of: record)
            entry.trashedItems = items.isEmpty ? nil : items
            entry.removedAt = now
            transferHistory.append(entry)
            trimHistory()
        }
        historyDirty = true
    }

    /// Madde 501: bu kurulumun tuzu (`<destek>/history-link-salt`, 0600): ilk gerektiğinde okunur ya da oluşturulur, bir
    /// kez denenir. Ayar dışa aktarımına ve tanılama raporuna girmez.
    var historyLinkDigest: LinkDigest? {
        if !linkDigestLoad.tried {
            _ = try? PrivateFiles.directory(supportDirectory)
            linkDigestLoad = (true, LinkDigest.load(in: supportDirectory))
            if linkDigestLoad.digest == nil { appLog.warning(.app, "Transfer history: the link digest salt could not be read or created") }
        }
        return linkDigestLoad.digest
    }

    /// Bağlantı indirmesinin (aria2 ya da torrent adresi) tam adresinin tuzlu özeti; sunucu aktarımlarında, magnetlerde ve
    /// yerel dosyalarda nil.
    func historyURLDigest(of record: TransferRecord) -> String? {
        guard record.id.engine != .rclone, let source = record.source, TransferHistory.linkHost(source) != nil else { return nil }
        return historyLinkDigest?.digest(of: source)
    }

    /// Kaydın Çöp Sepeti öğelerine yenileri eklenir (aynı yoldan gelen eskisinin yerine geçer); boşsa nil.
    static func joined(_ existing: [TrashedItem]?, _ added: [TrashedItem]) -> [TrashedItem]? {
        let originals = Set(added.map(\.original))
        let all = (existing ?? []).filter { !originals.contains($0.original) } + added
        return all.isEmpty ? nil : all
    }

    /// aria2'de yeniden eklenen aktarımın (Yeniden Dene, Başka Klasöre İndir) yeni kimliği: kaydı onunla sürer.
    func rekeyHistory(from old: TransferID, to new: TransferID) {
        guard old != new else { return }
        // Madde 529: istatistik de eskisinin yerine sürer (diskteki yarım dosya bu açılışta ikinci kez sayılmaz).
        bytesCarriedOver.insert(new)
        let key = old.description
        for index in transferHistory.indices where transferHistory[index].transferID == key && transferHistory[index].removedAt == nil {
            transferHistory[index].transferID = new.description
            historyDirty = true
        }
    }

    /// Sınırı aşan en eski kayıtlar silinir; günlüğe açılışta bir kez yazılır.
    private func trimHistory() {
        let removed = TransferHistory.trim(&transferHistory, capacity: historyCapacity)
        guard removed > 0, !loggedHistoryTrim else { return }
        loggedHistoryTrim = true
        appLog.info(.app, "Transfer history reached its limit of \(historyCapacity) entries; the oldest are removed (\(removed) now)")
    }

    /// Seçilen kayıtlar geçmişten silinir (dosyalara dokunulmaz).
    func removeTransferHistoryEntries(_ ids: Set<UUID>) {
        let before = transferHistory.count
        transferHistory.removeAll { ids.contains($0.id) }
        let removed = before - transferHistory.count
        guard removed > 0 else { return }
        historyDirty = true
        saveHistory(force: true)
        // Madde 501: geçmiş kaydı giden kaldırılmış aktarımın diskteki kopyası da gider.
        saveRemovedForPutBack()
        appLog.info(.app, "Transfer history: \(removed) entry(ies) removed")
    }

    /// Geçmiş temizlenir (yalnızca kayıtlar; dosyalara hiç dokunulmaz). Ayar kapalıyken de çalışır.
    func clearTransferHistory() {
        let count = transferHistory.count
        transferHistory = []
        historyDirty = true
        saveHistory(force: true)
        saveRemovedForPutBack()
        appLog.info(.app, "Transfer history cleared: \(count) entry(ies)")
    }

    /// Biten indirmenin öğesi hâlâ yerindeyse Finder'da gösterilir; disk "USB 1" olarak bağlandıysa oradaki öğe, diski takılı
    /// değilse eski yolda aynı adla takılı başka bir diske bakılmaz (madde 330). - Returns: false: yok (taşınmış, silinmiş ya
    /// da diski takılı değil).
    @discardableResult
    func revealTransferHistoryEntry(_ entry: TransferHistoryEntry) -> Bool {
        guard let path = currentPath(of: entry), FileManager.default.fileExists(atPath: path) else { return false }
        revealInFinder(URL(fileURLWithPath: path))
        return true
    }

    /// Yenilemenin başında: önceki yenilemeden bu yana veri taşıyan aktarımların süresi kayıtlarına eklenir.
    func creditActiveTime(now: Date = Date()) {
        defer { lastActiveTick = now }
        guard let last = lastActiveTick else { return }
        let elapsed = now.timeIntervalSince(last)
        guard elapsed > 0, elapsed <= Self.activeTimeMaxStep else { return }
        for transfer in transfers where Self.movesData(transfer.status) {
            records[transfer.id]?.activeSeconds += elapsed
        }
    }

    /// Veri taşıma süresine sayılan durumlar (sırada beklemek, denetlemek, gönderim ve duraklatılmışlık sayılmaz).
    static func movesData(_ status: TransferStatus) -> Bool {
        status == .downloading || status == .uploading || status == .fetchingMetadata
    }
}
