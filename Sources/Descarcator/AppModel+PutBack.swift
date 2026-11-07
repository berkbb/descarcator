// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çöp Sepeti'nden Geri Koy (madde 454)

/// "Kaldır ve Verileri Çöp Sepeti'ne Taşı" ile Durdur'un Çöp Sepeti seçeneği, her öğenin Çöp Sepeti'nde düştüğü yolu
/// geçmiş kaydına yazar (`TransferHistoryEntry.trashedItems`). Taşımadan sonraki balon Geri Al düğmesi gösterir; Aktarım
/// Geçmişi, öğeleri hâlâ Çöp Sepeti'ndeki yerinde olan kayıtlar için Geri Koy sunar. Geri Koy hiçbir şeyin üzerine
/// yazmaz ve hiçbir şeyi silmez (`TrashPutBack`). Madde 501: kaldırılan aktarımın kaydı hâlâ bellekteyse ve verisinin
/// hepsi kendi yerine (yeni ad almadan) döndüyse aktarım listeye duraklatılmış geri eklenir (`AppModel+PutBackReadd.swift`);
/// yoksa yalnızca veri yerine döner.
extension AppModel {
    /// Geri Koy'un sonucu: bildirilecek metin, başarılı mı ve (tek öğede) Finder'da gösterilecek yer.
    struct PutBackResult: Equatable {
        let message: String
        let succeeded: Bool
        let reveal: URL?
        let outcome: TrashPutBack.Outcome
    }

    /// Kaldır ya da Durdur'un Çöp Sepeti sonucu: taşınamayan öğe varsa onun bildirimi; yoksa ve düştüğü yer bilinen öğeler
    /// varsa taşınanlar Geri Al düğmeli balonla söylenir.
    func showTrashResult(problems: Int, names: [String], items: [TrashedItem]) {
        if problems > 0 {
            showToast(settings.t(.toastTrashFailed, problems), systemImage: "exclamationmark.triangle")
        } else if !items.isEmpty {
            let message = names.count == 1 ? settings.t(.toastMovedToTrashOne, OpenSafety.visibleName(names[0]))
                : settings.t(.toastMovedToTrashMany, names.count)
            showToast(message, systemImage: "trash", putBack: items)
        }
    }

    /// Geçmiş kaydı için Geri Koy sunulur mu: öğelerinden biri hâlâ Çöp Sepeti'ndeki yerinde (adıyla `lstat`, kaydedildiyse
    /// aynı inode; diski takılı değilse sunulmaz).
    func canPutBack(_ entry: TransferHistoryEntry) -> Bool {
        guard let items = entry.trashedItems else { return false }
        return items.contains(where: TrashPutBack.isInTrash)
    }

    /// Balonun Geri Al düğmesi: öğeler geri konur, sonucu yeni balon (balonun penceresinde) söyler.
    func undoTrash(_ shown: Toast, in session: BrowserSession? = nil) {
        guard !shown.putBack.isEmpty else { return }
        if toast?.id == shown.id { toast = nil }
        if let session, session.toast?.id == shown.id { session.toast = nil }
        let result = putBack(shown.putBack)
        showToast(result.message, systemImage: result.succeeded ? "arrow.uturn.backward" : "exclamationmark.triangle", reveal: result.reveal,
                  in: session)
    }

    /// Öğeyi Çöp Sepeti'ne taşır (`trashItem`); düştüğü yer biliniyorsa onu verir (madde 454: Yerine Koy'un, sağlama
    /// özetinin Yeniden Dene'sinin ve yedekten geri yüklemenin Çöp Sepeti'ne taşıdığı öğe Geri Al ile geri konabilir).
    func trashRecording(_ url: URL) throws -> [TrashedItem] {
        guard let landed = try trashItem(url) else { return [] }
        return [TrashedItem(original: url.path, trashed: landed.path, inode: TrashPutBack.inode(of: landed.path))]
    }

    /// Aktarım Geçmişi › Geri Koy: seçili kayıtların Çöp Sepeti'ndeki öğeleri.
    func putBackTransferHistoryEntries(_ ids: Set<UUID>) -> PutBackResult {
        putBack(transferHistory.filter { ids.contains($0.id) }.flatMap { $0.trashedItems ?? [] })
    }

    /// Öğeleri geri koyar ve geçmiş kayıtlarını günceller. Günlüğe yalnızca sayılar yazılır (ad ya da yol yok).
    func putBack(_ items: [TrashedItem]) -> PutBackResult {
        let outcome = TrashPutBack.putBack(items)
        updateHistory(after: outcome)
        let readds = takeRemovedForPutBack(after: outcome)
        if !outcome.placed.isEmpty { saveRemovedForPutBack() }
        if !readds.isEmpty { putBackReaddTask = Task { await readdAfterPutBack(readds) } }
        let main = outcome.mainItems
        let renamed = main.filter(\.isRenamed)
        appLog.info(.app, "Put Back: \(outcome.placed.count) item(s) put back (\(renamed.count) under a new name), "
                    + "\(outcome.missing.count) no longer in the Trash, \(outcome.failed.count) could not be put back")
        func name(_ path: String) -> String { OpenSafety.visibleName((path as NSString).lastPathComponent) }
        if !outcome.failed.isEmpty {
            return PutBackResult(message: settings.t(.toastPutBackFailed, outcome.failed.count), succeeded: false, reveal: nil, outcome: outcome)
        }
        guard let first = main.first else {
            return PutBackResult(message: settings.t(.toastPutBackMissing, max(1, outcome.missing.count)), succeeded: false, reveal: nil,
                                 outcome: outcome)
        }
        guard main.count == 1 else {
            return PutBackResult(message: settings.t(.toastPutBackMany, main.count), succeeded: true, reveal: nil, outcome: outcome)
        }
        let message = first.isRenamed ? settings.t(.toastPutBackRenamed, name(first.original), name(first.placed))
            : settings.t(.toastPutBackOne, name(first.original))
        return PutBackResult(message: message, succeeded: true, reveal: URL(fileURLWithPath: first.placed), outcome: outcome)
    }

    /// Geri konan öğeler kayıtlarından çıkar; hepsi geri konan kaydın Çöp Sepeti işareti kalkar, yeni adla konan biten
    /// indirmenin yolu yeni adı alır (Finder'da Göster onu bulur).
    private func updateHistory(after outcome: TrashPutBack.Outcome) {
        guard !outcome.placed.isEmpty else { return }
        let placed = Dictionary(outcome.placed.map { ($0.trashed, $0) }, uniquingKeysWith: { first, _ in first })
        for index in transferHistory.indices {
            guard let items = transferHistory[index].trashedItems,
                  items.contains(where: { placed[$0.trashed]?.original == $0.original }) else { continue }
            var remaining: [TrashedItem] = []
            for item in items {
                guard let done = placed[item.trashed], done.original == item.original else {
                    remaining.append(item)
                    continue
                }
                if transferHistory[index].path == item.original { transferHistory[index].path = done.placed }
            }
            transferHistory[index].trashedItems = remaining.isEmpty ? nil : remaining
            if remaining.isEmpty { transferHistory[index].dataTrashed = false }
            historyDirty = true
        }
        saveHistory(force: true)
    }
}
