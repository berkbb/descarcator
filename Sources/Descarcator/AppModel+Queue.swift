// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Sıra düzeni ve Hemen Sürdür (madde 18)

/// Listedeki sıra uygulamanındır (`TransferRecord.queueOrder`, transfers.json'da). Her motorun kendi sırası ve kendi sınırı
/// vardır ("Aynı anda en çok indirme" her motora ayrı uygulanır); bir taşıma görünen sırayı değiştirir, sonra taşınan
/// aktarımların motordaki yerini görünen sıraya göre yazar (`QueueOrder.positionChanges`): Transmission'da bütün
/// torrentlerin sırası (`queue-move-top/bottom`, ara yerler için `torrent-set` `queuePosition`), aria2'de bekleyen ve
/// duraklatılmış indirmeler (`changePosition`; etkin indirme aria2'nin sırasında değildir, yalnızca listede taşınır),
/// rclone'da sıradaki aktarımların başlama sırası. Farklı motorların aktarımları birbirinin yerini kullanmaz.
extension AppModel {
    /// Seçili aktarımları görünen listede (süzgeç ve arama dahil) taşır.
    /// Sıra taşımaları gösterimin sıralamasına (madde 26) değil liste sırasına göre yapılır: başka bir anahtarla sıralı
    /// listede "Yukarı Taşı" aktarımı sırada bir yukarı alır.
    func moveInQueue(_ ids: Set<TransferID>, _ move: QueueMove) {
        let visible = visibleTransfersInQueueOrder.map(\.id)
        let chosen = ids.intersection(visible)
        guard !chosen.isEmpty else { return }
        applyVisibleOrder(QueueOrder.moving(chosen, in: visible, move), moved: chosen)
    }

    /// Listede sürükleyerek taşıma (yalnızca liste sırası artan gösterilirken; `TransferSort.allowsManualOrder`).
    func moveVisibleTransfers(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard settings.transferSort.allowsManualOrder else { return }
        let visible = visibleTransfersInQueueOrder.map(\.id)
        let moved = Set(offsets.compactMap { visible.indices.contains($0) ? visible[$0] : nil })
        guard !moved.isEmpty else { return }
        applyVisibleOrder(QueueOrder.moving(fromOffsets: offsets, toOffset: destination, in: visible), moved: moved)
    }

    /// Taşınabilir mi (menüde Yukarı/Aşağı): görünen listede gidecek yer var.
    func canMove(_ ids: Set<TransferID>, _ move: QueueMove) -> Bool {
        let visible = visibleTransfersInQueueOrder.map(\.id)
        guard !ids.intersection(visible).isEmpty else { return false }
        return QueueOrder.moving(ids.intersection(visible), in: visible, move) != visible
    }

    /// Seçilenlerin yapabileceği taşımalar (`canMove`'un dört yanıtı birden). Madde 530: Sıra menüsü dördünü de sorar ve
    /// her soru görünen listeyi yeniden süzerdi; liste bir kez süzülür, seçim boşsa (kesişim de boştur) hiç süzülmez.
    func possibleMoves(_ ids: Set<TransferID>) -> Set<QueueMove> {
        guard !ids.isEmpty else { return [] }
        let visible = visibleTransfersInQueueOrder.map(\.id)
        let chosen = ids.intersection(visible)
        guard !chosen.isEmpty else { return [] }
        return Set([QueueMove.top, .up, .down, .bottom].filter { QueueOrder.moving(chosen, in: visible, $0) != visible })
    }

    /// Yeni görünen sırayı bütün listeye yazar (her kayda yeri), hemen gösterir ve motorların sırasını eşitler.
    private func applyVisibleOrder(_ newVisible: [TransferID], moved: Set<TransferID>) {
        let order = QueueOrder.merging(newVisible, into: transfers.map(\.id))
        guard order != transfers.map(\.id) else { return }
        for (index, id) in order.enumerated() { records[id]?.queueOrder = Double(index) }
        recordsDirty = true
        let shown = transfers.map { ($0.id, $0) }
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: shown))
        saveRecords(force: true)
        Task {
            await syncEngineQueues(order, moved: moved)
            await refresh()
        }
    }

    /// Taşınan aktarımların motorundaki sırayı görünen sıraya getirir (sorun çıkarsa söylenir).
    func syncEngineQueues(_ order: [TransferID], moved: Set<TransferID>) async {
        do {
            if moved.contains(where: { $0.engine == .transmission }), let client = await transmission.client {
                let current = try await client.queueOrder()
                let target = order.filter { $0.engine == .transmission }.map(\.native)
                for change in QueueOrder.positionChanges(from: current, to: target) {
                    switch change.position {
                    case 0: try await client.moveInQueue([change.id], .top)
                    case current.count - 1: try await client.moveInQueue([change.id], .bottom)
                    default: try await client.setQueuePosition(change.id, change.position)
                    }
                }
            }
            if moved.contains(where: { $0.engine == .aria2 }), let client = await aria2.client {
                let current = try await client.waitingOrder()
                let target = order.filter { $0.engine == .aria2 }.map(\.native)
                for change in QueueOrder.positionChanges(from: current, to: target) {
                    try await client.changePosition(change.id, to: change.position)
                }
            }
        } catch {
            showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
        }
    }

    /// "Hemen Sürdür" sunulur mu: duraklatılmış ya da sırada bekleyen aktarım.
    static func canResumeNow(_ transfer: Transfer) -> Bool {
        transfer.status == .paused || transfer.status == .queued
    }

    /// Sırayı beklemeden sürdürür. Transmission: `torrent-start-now` (indirme ve gönderim sırasının sınırı uygulanmaz).
    /// aria2'de sırayı aşmanın yolu yoktur (`max-concurrent-downloads` her zaman geçerlidir): en yakın karşılığı olarak
    /// indirme listenin ve aria2'nin sırasının en üstüne alınıp sürdürülür, ilk boşalan yerde başlar. rclone: sınıra
    /// bakılmadan hemen başlatılır.
    func resumeNow(_ ids: Set<TransferID>) {
        let chosen = transfers.filter { ids.contains($0.id) && Self.canResumeNow($0) }
        guard !chosen.isEmpty else { return }
        batteryHoldResumedByUser(Set(chosen.map(\.id)))
        queueHoldResumedByUser(Set(chosen.map(\.id)))
        // Madde 520: kullanıcının kendi Hemen Sürdür'ü de reddedilen izin sorusunu yeniden sordurur (sıradaki rclone aktarımı
        // yalnızca böyle sürdürülebilir).
        for transfer in chosen { if let record = records[transfer.id] { askAgainAboutFolders(of: record) } }
        let links = Set(chosen.filter { $0.engine == .aria2 }.map(\.id))
        if !links.isEmpty {
            let full = transfers.map(\.id)
            let order = QueueOrder.moving(links, in: full, .top)
            for (index, id) in order.enumerated() { records[id]?.queueOrder = Double(index) }
            recordsDirty = true
            rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) }))
        }
        Task {
            for transfer in chosen {
                do {
                    switch transfer.engine {
                    case .transmission:
                        records[transfer.id]?.staysPausedAfterFolderAccess = false
                        if records[transfer.id]?.nameCheck != nil {
                            // Bilgisini bekleyen magnet hazırlık klasöründe başlar; adları denetlenince de başlatılır.
                            records[transfer.id]?.nameCheck?.starts = true
                            recordsDirty = true
                            try await transmission.client?.startNow([transfer.id.native])
                        } else if await !mustWaitForFolderAccess(transfer) {
                            try await transmission.client?.startNow([transfer.id.native])
                        }
                    case .aria2:
                        if transfer.status == .paused, await !mustWaitForFolderAccess(transfer) {
                            try await aria2.client?.unpause(transfer.id.native)
                        }
                    case .rclone:
                        records[transfer.id]?.status = .queued
                        records[transfer.id]?.errorMessage = nil
                        records[transfer.id]?.note = nil
                        startNowRcloneTransfers.insert(transfer.id)
                        recordsDirty = true
                    }
                } catch {
                    showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
                }
            }
            if !links.isEmpty { await syncEngineQueues(transfers.map(\.id), moved: links) }
            saveRecords(force: true)
            await refresh()
        }
    }
}
