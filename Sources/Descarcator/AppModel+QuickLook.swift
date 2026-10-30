// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore

/// Aktarım listesinde Hızlı Bakış ve listeden sürükleme (madde 66, Arhivar'daki gibi). Gösterilen ve sürüklenen öğe
/// biten indirmenin kendi öğesidir (`TransferItems`); hiçbir şey kopyalanmaz, taşınmaz ya da değiştirilmez, karantina
/// işareti yerinde kalır.
extension AppModel {
    /// Görünüm › Hızlı Bakış (Boşluk) etkin mi: panel açıkken kapatmak için; aktarım listesinde seçimde biten bir indirme
    /// varken; tarayıcıda tek bir dosya seçiliyken (ya da tarayıcının Hızlı Bakış'ı açıkken). Diske bakmaz.
    var canToggleQuickLook: Bool {
        if isBrowsingRemote {
            if quickLookURL != nil || quickLookLoading != nil { return true }
            guard renamingEntry == nil, browserSelection.count == 1, let entry = selectedBrowserEntries.first else { return false }
            return !entry.isDirectory && engineStates[.rclone]?.isRunning == true
        }
        return transferPreviewURL != nil || selectedTransfers.contains(where: TransferItems.isFinishedDownload)
    }

    /// Boşluk ve Görünüm › Hızlı Bakış: açıksa kapatır, değilse gösterilen görünümün seçimini açar.
    func toggleQuickLook() {
        if isBrowsingRemote {
            toggleBrowserQuickLook()
        } else if transferPreviewURL != nil {
            endTransferQuickLook()
        } else {
            quickLookTransfers(selection)
        }
    }

    /// Tarayıcıda Boşluk (Finder'daki gibi): açık önizlemeyi kapatır ya da seçili tek dosyayı önbelleğe indirip gösterir.
    /// - Returns: false: yapılacak bir şey yoktu (tuş tabloya kalır).
    @discardableResult
    func toggleBrowserQuickLook() -> Bool {
        guard renamingEntry == nil else { return false }
        if quickLookURL != nil || quickLookLoading != nil {
            endQuickLook()
            return true
        }
        guard browserSelection.count == 1, let entry = selectedBrowserEntries.first, !entry.isDirectory else { return false }
        quickLook(entry)
        return true
    }

    /// Verilen aktarımların öğelerini listedeki sırayla Hızlı Bakış'ta açar (birden çoksa panelde adımlanır). Yerinde
    /// olmayanlar kısa bir bildirimle söylenir; sürenler, hatalılar, yüklemeler ve yarım dosyalar atlanır.
    func quickLookTransfers(_ ids: Set<TransferID>) {
        let ordered = visibleTransfers.filter { ids.contains($0.id) }
        let (items, missing) = TransferItems.resolve(ordered)
        reportMissingItems(missing)
        guard let first = items.first else { return }
        // Önce öğeler, sonra gösterilen: gösterilen öğe her zaman öğelerin içindedir (`quickLookPresentation` ve panel dizini arar).
        transferPreviewItems = items
        transferPreviewURL = first
    }

    func endTransferQuickLook() {
        if transferPreviewURL != nil { transferPreviewURL = nil }
    }

    /// Paylaşılan Hızlı Bakış panelinde şimdi gösterilmesi gereken (madde 89; `QuickLookPanelHost` panele uygular):
    /// bağlantı gösterilirken tarayıcının indirdiği dosya, yoksa aktarım listesinin öğeleri.
    var quickLookPresentation: QuickLookPresentation? {
        if isBrowsingRemote {
            guard let url = quickLookURL else { return nil }
            return QuickLookPresentation(owner: .browser, items: [url], current: url)
        }
        guard let url = transferPreviewURL, transferPreviewItems.contains(url) else { return nil }
        return QuickLookPresentation(owner: .transfers, items: transferPreviewItems, current: url)
    }

    /// Panel kendisi kapandı (Esc, kapat düğmesi, panelde Boşluk): gösterenin durumu biter (tarayıcıda önbellek silinir).
    func quickLookPanelClosed(_ owner: QuickLookPresentation.Owner) {
        switch owner {
        case .transfers: endTransferQuickLook()
        case .browser: endQuickLook()
        }
    }

    /// Panelde oklarla adımlandı: aktarım listesinin gösterilen öğesi izler (yalnızca açık önizlemenin öğelerinden biriyse).
    func quickLookPanelStepped(to url: URL, owner: QuickLookPresentation.Owner) {
        guard owner == .transfers, transferPreviewURL != nil, transferPreviewURL != url, transferPreviewItems.contains(url) else { return }
        transferPreviewURL = url
    }

    /// Satırı sürükleme başlarken (SwiftUI satır başına sorar; seçim birlikte sürüklenir): öğe yerindeyse dosya bağlantısı
    /// (`public.file-url`), değilse nil (satır yalnızca listede taşınabilir). Finder'a bırakmak kopyalar: liste dışarıya
    /// yalnızca kopyalamaya izin verir (`NSDragOperation.copy`, domain wiki).
    func dragItemProvider(for id: TransferID) -> NSItemProvider? {
        guard let transfer = transfer(id) else { return nil }
        switch TransferItems.state(of: transfer) {
        case .available(let url):
            let provider = NSItemProvider(object: url as NSURL)
            provider.suggestedName = url.lastPathComponent
            return provider
        case .missing:
            reportMissingItems([transfer])
            return nil
        case .notEligible:
            return nil
        }
    }

    /// "… bulunamadı: taşınmış ya da silinmiş" (birden çoksa sayısı).
    func reportMissingItems(_ missing: [Transfer]) {
        guard let first = missing.first else { return }
        let message = missing.count == 1 ? settings.t(.toastItemMissing, OpenSafety.visibleName(first.name))
            : settings.t(.toastItemsMissing, missing.count)
        showToast(message, systemImage: "questionmark.folder")
    }
}
