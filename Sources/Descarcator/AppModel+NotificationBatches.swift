// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Madde 535: birlikte başlatılan aktarımların bitişi tek bildirimle haber verilir.
///
/// Bir sürüklemenin ya da seçimin yüklemeleri, tarayıcıda birlikte indirilen öğeler ve Bağlantı Ekle'nin bir listesi bir
/// öbektir (`transferBatches`). Öbekten biten aktarımın bildirimi bekletilir (`heldBatchFinishes`); öbekte süren ya da
/// sırasını bekleyen aktarım kalmayınca tek bildirim gider: biten tekse kendi bildirimi (indirmede Aç ve Finder'da Göster
/// düğmeleriyle), birden çoksa sayısı. Hata veren aktarım bekletilmez: eskisi gibi hemen, kendi bildirimiyle haber verilir
/// (`notifyFailure`). Öbeksiz aktarımlar (tek başına eklenen, yeniden açılıştan sonra biten) eskisi gibi tek tek bildirilir.
extension AppModel {
    /// Bitiş bildirimi (madde 24, 68): bitiş sesi indirmelerde, yüklemeler sessiz; Aç ve Finder'da Göster yalnızca indirmelerde.
    func notifyFinished(_ record: TransferRecord) {
        notify(title: settings.t(record.direction == .upload ? .notifyUploadedTitle : .notifyFinishedTitle),
               body: OpenSafety.visibleName(record.name), id: record.id, sound: record.direction == .download,
               category: record.direction == .download ? NotificationActions.finishedCategory : nil)
    }

    /// Öbeğin aktarımı hâlâ bitebilir: sürüyor, sırasını bekliyor ya da sunucusunda yer açılmasını bekliyor (madde 532;
    /// kendiliğinden sürer). Duraklatılan, durdurulan ve hata veren aktarım öbeği bekletmez.
    private func holdsItsBatch(_ record: TransferRecord) -> Bool {
        record.status.isActive || (record.status == .paused && record.note == .waitingForServer)
    }

    /// Süren aktarımı kalmayan öbeklerin bekleyen bitişlerini bildirir. Her yenilemenin sonunda çağrılır.
    /// - Parameter force: Çıkışta: süren aktarım olsa da bekleyenler bildirilir.
    func flushFinishedBatches(force: Bool = false) {
        guard !heldBatchFinishes.isEmpty else { return }
        for (batch, finished) in heldBatchFinishes {
            if !force, records.values.contains(where: { transferBatches[$0.id] == batch && holdsItsBatch($0) }) { continue }
            heldBatchFinishes[batch] = nil
            guard let last = finished.last else { continue }
            if finished.count == 1 {
                notifyFinished(last)
            } else {
                // İndirme ve yükleme aynı öbekte olmaz (bir işlem birini başlatır); başlık sonuncununkidir.
                notify(title: settings.t(last.direction == .upload ? .notifyUploadedTitle : .notifyFinishedTitle),
                       body: settings.t(.notifyBatchItems, finished.count), id: last.id, sound: last.direction == .download)
            }
        }
        // Listeden kalkan kayıtların öbek kimlikleri tutulmaz.
        transferBatches = transferBatches.filter { records[$0.key] != nil }
    }
}
