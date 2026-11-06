// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Yinelenen indirmeler (madde 456): Bağlantı Ekle sayfası listede olan ve daha önce indirilip dosyası yerinde duran
/// bağlantıları eklemeden önce işaretler; "Yinelenenleri Atla" onları metinden çıkarır. Günlüğe yalnızca sayılar yazılır.
extension AppModel {
    /// Listeden ve geçmişten eşleştirme dizini (ana aktörde, diske bakmadan).
    func duplicateIndex() -> DuplicateLinks.Index {
        var listed: [String] = []
        var downloads: [DuplicateLinks.Download] = []
        for transfer in transfers where transfer.direction == .download {
            guard let source = transfer.source else { continue }
            if transfer.status.isActive || transfer.status == .paused || transfer.status == .waitingForDisk {
                listed.append(source)
            } else if transfer.engine == .aria2, transfer.status == .completed, let path = transfer.localPath?.path {
                downloads.append(DuplicateLinks.Download(link: source, path: path))
            }
        }
        // En yenisi önce: denetim sınırı eski kayıtlara harcanmasın. Çöp Sepeti'ne taşınan veri sayılmaz.
        for entry in transferHistory.reversed() where entry.result == .completed && entry.kind == .link
            && entry.direction == .download && !entry.dataTrashed {
            guard let host = entry.host, let path = entry.path, !entry.name.isEmpty else { continue }
            downloads.append(DuplicateLinks.Download(host: host, name: entry.name, path: path, digest: entry.urlDigest))
        }
        // Madde 501: özeti olan kayıt bağlantıyla tam adres özetinden eşleşir (tuz yalnızca öyle bir kayıt varsa okunur).
        let digester = downloads.contains { $0.digest != nil } ? historyLinkDigest : nil
        return DuplicateLinks.Index(listed: listed, downloads: downloads, digester: digester)
    }

    /// Sayfanın metnindeki bağlantıların işaretlerini yeniler: dizin ana aktörde kurulur, dosyalar ana aktörün dışında
    /// `lstat` ile denetlenir. Hesaplanırken metin değiştiyse sonuç yazılmaz.
    func refreshDuplicateMarks(_ draft: AddLinksDraft) async {
        let text = draft.text
        let links = LinkClassifier.classify(text: text).filter { $0.kind != .unsupported }
        let index = duplicateIndex()
        let marks: [Int: DuplicateLinks.Mark] = links.isEmpty || index.isEmpty ? [:]
            : await Task.detached(priority: .utility) { DuplicateLinks.marks(for: links, index: index) }.value
        guard draft.text == text, !Task.isCancelled else { return }
        draft.duplicates = marks
        draft.duplicatesText = text
    }

    /// "Yinelenenleri Atla": işaretli satırları metinden çıkarır (işaretler bu metnin değilse hiçbir şey yapmaz).
    func skipDuplicates(_ draft: AddLinksDraft) {
        let marks = draft.currentDuplicates
        guard !marks.isEmpty else { return }
        draft.text = DuplicateLinks.removingLines(Set(marks.keys), from: draft.text)
        draft.duplicates = [:]
        draft.duplicatesText = draft.text
        appLog.info(.transfer, "Add Links: \(marks.count) duplicate link(s) skipped")
    }

    /// Madde 456: aria2'nin başka adla kaydettiği indirme özgün dosyayla aynı (`IdenticalCopy`): yeni kopyanın Çöp
    /// Sepeti'ne taşınması sorulur. Özgün dosyaya hiç dokunulmaz.
    func offerTrashingIdenticalCopy(_ copy: URL, original: URL, directory: URL) {
        appLog.info(.transfer, "Downloads: an auto-renamed download is identical to the file it was named after")
        alert = AlertItem(title: settings.t(.identicalCopyTitle),
                          message: settings.t(.identicalCopyMessage, OpenSafety.visibleName(copy.lastPathComponent),
                                              OpenSafety.visibleName(original.lastPathComponent)),
                          actionTitle: settings.t(.removeTrashButton),
                          action: { [weak self] in self?.trashIdenticalCopy(copy, original: original, directory: directory) },
                          isDestructive: true)
    }

    /// Onaydan sonra: iki dosya hâlâ aynıysa (ana iş parçacığının dışında yeniden karşılaştırılır) yalnızca yeni kopya Çöp
    /// Sepeti'ne taşınır; balonun Geri Al düğmesi onu geri koyar (madde 454).
    func trashIdenticalCopy(_ copy: URL, original: URL, directory: URL) {
        Task {
            let verdict = await Task.detached(priority: .userInitiated) { IdenticalCopy.compare(copy, original) }.value
            guard verdict == .identical else {
                showToast(settings.t(.identicalCopyChanged), systemImage: "exclamationmark.triangle")
                return
            }
            do {
                try DownloadTrash.check(copy, inside: directory)
                let items = try trashRecording(copy)
                showToast(settings.t(.toastMovedToTrashOne, OpenSafety.visibleName(copy.lastPathComponent)), systemImage: "trash",
                          putBack: items)
            } catch {
                showToast(settings.t(.toastTrashFailed, 1), systemImage: "exclamationmark.triangle")
            }
        }
    }
}
