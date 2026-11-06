// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore

/// Aktarım listesinde Hızlı Bakış ve listeden sürükleme (madde 66, Arhivar'daki gibi). Gösterilen ve sürüklenen öğe
/// biten indirmenin kendi öğesidir (`TransferItems`); hiçbir şey kopyalanmaz, taşınmaz ya da değiştirilmez, karantina
/// işareti yerinde kalır.
extension AppModel {
    /// Görünüm › Hızlı Bakış (Boşluk) etkin mi: panel açıkken kapatmak için; aktarım listesinde seçimde biten bir indirme
    /// varken; tarayıcıda tek bir dosya seçiliyken (ya da tarayıcının Hızlı Bakış'ı açıkken). Diske bakmaz.
    var canToggleQuickLook: Bool { canToggleQuickLook(focused: nil) }

    /// - Parameter focused: Öndeki tarayıcı penceresinin oturumu (madde 37); nil: ana pencere.
    func canToggleQuickLook(focused: BrowserSession?) -> Bool {
        if let session = focused ?? (isBrowsingRemote ? mainBrowser : nil) {
            if session.quickLookURL != nil || session.quickLookLoading != nil { return true }
            guard session.renamingEntry == nil, session.selection.count == 1, let entry = session.selectedEntries.first else { return false }
            return !entry.isDirectory && engineStates[.rclone]?.isRunning == true
        }
        return transferPreviewURL != nil || selectedTransfers.contains(where: TransferItems.isFinishedDownload)
    }

    /// Boşluk ve Görünüm › Hızlı Bakış: açıksa kapatır, değilse gösterilen görünümün seçimini açar.
    /// - Parameter focused: Öndeki tarayıcı penceresinin oturumu (madde 37); nil: ana pencere.
    func toggleQuickLook(focused: BrowserSession? = nil) {
        if let focused {
            toggleBrowserQuickLook(in: focused)
        } else if isBrowsingRemote {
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
    func toggleBrowserQuickLook(in session: BrowserSession? = nil) -> Bool {
        let session = session ?? mainBrowser
        guard session.renamingEntry == nil else { return false }
        if session.quickLookURL != nil || session.quickLookLoading != nil {
            endQuickLook(in: session)
            return true
        }
        guard session.selection.count == 1, let entry = session.selectedEntries.first, !entry.isDirectory else { return false }
        quickLook(entry, in: session)
        return true
    }

    /// Verilen aktarımların öğelerini listedeki sırayla Hızlı Bakış'ta açar (birden çoksa panelde adımlanır). Yerinde
    /// olmayanlar kısa bir bildirimle söylenir; sürenler, hatalılar, yüklemeler ve yarım dosyalar atlanır.
    func quickLookTransfers(_ ids: Set<TransferID>) {
        let ordered = visibleTransfers.filter { ids.contains($0.id) }
        // Madde 330: disk "USB 1" olarak bağlandıysa öğe oradadır; bağlama tablosu bir kez okunur.
        let mounts = diskProbe.mounts()
        let (items, missing) = TransferItems.resolve(ordered) { itemState(of: $0, mounts: mounts) }
        reportMissingItems(missing)
        guard let first = items.first else { return }
        // Panel tektir: tarayıcı pencerelerinin önizlemesi biter (madde 37).
        for session in browserWindows.values { endQuickLook(in: session) }
        // Önce öğeler, sonra gösterilen: gösterilen öğe her zaman öğelerin içindedir (`quickLookPresentation` ve panel dizini arar).
        transferPreviewItems = items
        transferPreviewURL = first
    }

    func endTransferQuickLook() {
        if transferPreviewURL != nil { transferPreviewURL = nil }
    }

    /// Paylaşılan Hızlı Bakış panelinde şimdi gösterilmesi gereken (madde 89; `QuickLookPanelHost` panele uygular):
    /// bir tarayıcı penceresinin indirdiği dosya (madde 37; panel onu isteyen pencerenindir), bağlantı gösterilirken ana
    /// pencerenin tarayıcısının dosyası, yoksa aktarım listesinin öğeleri.
    var quickLookPresentation: QuickLookPresentation? {
        // Madde 104: Yedeklere Göz At sayfası açıkken onun gösterdiği yedek dosyası.
        if let url = syncBackupPreviewURL {
            return QuickLookPresentation(owner: .syncBackups, items: [url], current: url)
        }
        if let session = browserWindows.values.first(where: { $0.quickLookURL != nil }), let url = session.quickLookURL {
            return QuickLookPresentation(owner: .browser(session.id), items: [url], current: url)
        }
        if isBrowsingRemote {
            guard let url = mainBrowser.quickLookURL else { return nil }
            return QuickLookPresentation(owner: .browser(mainBrowser.id), items: [url], current: url)
        }
        guard let url = transferPreviewURL, transferPreviewItems.contains(url) else { return nil }
        return QuickLookPresentation(owner: .transfers, items: transferPreviewItems, current: url)
    }

    /// Panel kendisi kapandı (Esc, kapat düğmesi, panelde Boşluk): gösterenin durumu biter (tarayıcıda önbellek silinir).
    func quickLookPanelClosed(_ owner: QuickLookPresentation.Owner) {
        switch owner {
        case .transfers: endTransferQuickLook()
        case .browser(let id): if let session = browserSession(id) { endQuickLook(in: session) }
        case .syncBackups: endSyncBackupQuickLook()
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
        switch itemState(of: transfer) {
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

    /// "… bulunamadı: taşınmış ya da silinmiş" (birden çoksa sayısı); hepsi takılı olmayan tek bir diskteyse diskin adı
    /// (madde 400).
    func reportMissingItems(_ missing: [Transfer]) {
        guard let message = missingItemsMessage(missing.map(\.name), disks: missing.map(disconnectedDisk(of:))) else { return }
        showToast(message, systemImage: "questionmark.folder")
    }

    /// Yerinde olmayan öğelerin metni (madde 400): öğelerin hepsi takılı olmayan aynı diskteyse (UUID'siyle) "“a.iso”,
    /// “USB” diskinde ve disk takılı değil", yoksa "taşınmış ya da silinmiş". - Parameter disks: Her öğenin takılı olmayan
    /// diski (`disconnectedDisk`); nil: disk takılı ya da bilinmiyor. - Returns: Öğe yoksa nil.
    func missingItemsMessage(_ names: [String], disks: [DiskVolume?]) -> String? {
        guard let first = names.first else { return nil }
        let found = disks.compactMap { $0 }
        let disk = found.count == names.count && Set(found.map(\.uuid)).count == 1 ? found.first : nil
        switch (names.count, disk) {
        case (1, let disk?): return settings.t(.toastItemDiskNotConnected, OpenSafety.visibleName(first), OpenSafety.visibleName(disk.name))
        case (1, nil): return settings.t(.toastItemMissing, OpenSafety.visibleName(first))
        case (_, let disk?): return settings.t(.toastItemsDiskNotConnected, names.count, OpenSafety.visibleName(disk.name))
        case (_, nil): return settings.t(.toastItemsMissing, names.count)
        }
    }
}
