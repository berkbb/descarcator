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
            downloads.append(DuplicateLinks.Download(host: host, name: entry.name, path: path))
        }
        return DuplicateLinks.Index(listed: listed, downloads: downloads)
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
}
