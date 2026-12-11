// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// Finder'daki gibi tuşlar ve bırakmalar (madde 122, 126, 128, 131). Hepsi var olan yollardan geçer: yüklemeler
/// `requestUpload`'ın korunan klasör ve aynı ad denetimlerinden, açmalar `openAfterDownload`'ın (karantina, riskli türler)
/// ve tarayıcının `open(_:in:)`'inden, Finder'da göstermek `revealInFinder`'dan.
extension AppModel {
    // MARK: Bırakarak yükleme (madde 128, 131)

    /// Tarayıcıya ya da yol çubuğundaki bir klasöre bırakılan Finder öğeleri. Ayar açıksa (madde 128) önce sorulur.
    /// - Parameter folder: Yol çubuğundaki klasör (madde 131); nil: tarayıcının açık klasörü.
    /// - Returns: Bırakılanlar arasında dosya vardı ve tarayıcı bir bağlantıdaydı.
    @discardableResult
    func uploadDropped(_ urls: [URL], in session: BrowserSession? = nil, folder: String? = nil) -> Bool {
        let session = session ?? mainBrowser
        let items = urls.filter(\.isFileURL)
        guard let state = session.browser, !items.isEmpty else { return false }
        let target = folder.map(RemotePath.normalized) ?? state.path
        let remote = state.remote
        confirmDroppedUpload(items.count, remote: remote.name, folder: target, in: session) { [weak self] in
            self?.upload(items, into: target, on: remote, in: session)
        }
        return true
    }

    /// Madde 128: "Bırakılanları yüklemeden önce sor" açıksa sunucu ve klasör söylenerek sorulur; kapalıysa hemen sürer.
    func confirmDroppedUpload(_ count: Int, remote: String, folder: String, in session: BrowserSession,
                              proceed: @escaping () -> Void) {
        guard settings.confirmDropUploads else {
            proceed()
            return
        }
        let place = folder.isEmpty ? remote : remote + "/" + folder
        showAlert(AlertItem(title: settings.t(.uploadDropConfirmTitle, OpenSafety.visibleName(place)),
                            message: settings.t(.uploadDropConfirmMessage, count),
                            actionTitle: settings.t(.editUpload), action: proceed), in: session)
    }

    /// Öğeleri bağlantının bir klasörüne yükler. Açık klasörse tarayıcının listesiyle; değilse (yol çubuğu) klasör önce
    /// listelenir ve aynı ad denetimi o listeyle yapılır. Liste alınamazsa hiçbir şey yüklenmez, söylenir.
    @discardableResult
    func upload(_ items: [URL], into folder: String, on remote: RemoteConnection, in session: BrowserSession) -> Task<Void, Never>? {
        if let state = session.browser, state.remote.name == remote.name, state.path == folder, !state.isLoading {
            return requestUpload(items, in: session)
        }
        return Task {
            do {
                guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
                let entries = try await client.list(remote, path: folder)
                let target = RemoteBrowserState(remote: remote, path: folder, entries: entries)
                await requestUpload(items, in: session.isClosed ? mainBrowser : session, into: target)?.value
            } catch {
                showAlert(AlertItem(title: settings.t(.uploadDropFolderFailed, OpenSafety.visibleName(remote.name + "/" + folder)),
                                    message: settings.engineError(error)), in: session.isClosed ? mainBrowser : session)
            }
        }
    }

    // MARK: Sıradan dosyalar (madde 126)

    /// Torrent ya da Metalink olmayan yerel öğeler (var olan dosyalar ve klasörler).
    static func ordinaryFiles(_ urls: [URL]) -> [URL] {
        uploadableItems(urls.filter { url in
            guard url.isFileURL, let link = LinkClassifier.classify(url.path) else { return false }
            return link.kind == .unsupported
        })
    }

    /// Sunucu dışında pencereye bırakılan sıradan öğeler (madde 126): önceden sessizce yok sayılıyordu. Tek öğeden torrent
    /// oluşturulabilir, bağlantı varsa öğeler "Descarcator ile Yükle" sayfasıyla yüklenebilir; hiçbir şey sormadan başlamaz.
    /// - Returns: Soru gösterildi.
    @discardableResult
    func offerOrdinaryFiles(_ items: [URL]) -> Bool {
        let canCreate = items.count == 1
        let canUpload = !remotes.isEmpty
        guard !items.isEmpty, canCreate || canUpload else { return false }
        let create: () -> Void = { [weak self] in self?.beginCreateTorrent(source: items[0]) }
        let upload: () -> Void = { [weak self] in self?.beginUploadTarget(items) }
        var alert = AlertItem(title: settings.t(.dropOrdinaryTitle, items.count),
                              message: settings.t(canCreate ? .dropOrdinaryMessage : .dropOrdinaryUploadMessage),
                              actionTitle: settings.t(canCreate ? .menuCreateTorrent : .browserUpload),
                              action: canCreate ? create : upload)
        if canCreate, canUpload {
            alert.secondaryTitle = settings.t(.browserUpload)
            alert.secondaryAction = upload
        }
        self.alert = alert
        return true
    }

    // MARK: Finder tuşları (madde 122)

    /// Bir metin alanı (arama, ad) düzenleniyor mu? Tuşlar o zaman metne gider.
    static var isEditingText: Bool { NSApp?.keyWindow?.firstResponder is NSText }

    /// ⌘C: seçili biten indirmelerin bu Mac'teki öğeleri (Finder'a dosya olarak yapıştırılır). Diski takılı olmayan ya da
    /// öğesi bulunamayan indirmeler alınmaz.
    func copyableDownloads(_ ids: Set<TransferID>) -> [URL] {
        transfers.compactMap { listed -> URL? in
            guard ids.contains(listed.id), listed.direction == .download, listed.status == .completed || listed.status == .seeding,
                  let located = onCurrentDisk(onActionFolder(listed)), let path = located.localPath,
                  FileManager.default.fileExists(atPath: path.path),
                  // Madde 520 (e): ⌘↓ açar; aria2 indirmesinin öğesi üst klasörü gerçek yoluyla kaydın klasörünün içinde olmalı.
                  staysInsideActionFolder(path, of: listed, located: located) else { return nil }
            return path
        }
    }

    /// ⌘V: Finder'da kopyalanan öğeler açık sunucu klasörüne, `requestUpload` ile (bırakmayla aynı denetimler).
    @discardableResult
    func pasteUpload(_ urls: [URL], in session: BrowserSession? = nil) -> Bool {
        let session = session ?? mainBrowser
        let items = Self.uploadableItems(urls)
        guard session.browser != nil, !items.isEmpty else { return false }
        appLog.info(.transfer, "Items pasted into the browser: \(items.count)")
        requestUpload(items, in: session)
        return true
    }

    /// ⌘↓ açılabilecek bir seçim var mı: tarayıcıda tek öğe, listede bitmiş bir indirme.
    func canOpenSelection(in browsing: BrowserSession?) -> Bool {
        if let browsing { return browsing.selectedEntries.count == 1 }
        return !copyableDownloads(selection).isEmpty
    }

    /// ⌘↓: tarayıcıda seçili klasöre girer ya da dosyayı açar (çift tıklama gibi); listede seçili biten indirmeleri
    /// `openAfterDownload` ile açar (kod çalıştırabilen öğeler açılmaz, Finder'da gösterilir). Metin düzenlenirken tuş metne
    /// gider (belgenin sonu).
    func openSelectionCommand(in browsing: BrowserSession?, editingText: Bool = AppModel.isEditingText) {
        guard !editingText else {
            NSApp?.sendAction(#selector(NSResponder.moveToEndOfDocument(_:)), to: nil, from: nil)
            return
        }
        if let browsing {
            if browsing.selectedEntries.count == 1, let entry = browsing.selectedEntries.first { open(entry, in: browsing) }
            return
        }
        for path in copyableDownloads(selection) {
            Task { await openAfterDownload(path) }
        }
    }

    /// ⌫ ile kaldırılabilecek bir seçim var mı: tarayıcıda seçili öğe (adı değiştirilmiyorken), listede seçili aktarım.
    func canRemoveSelection(in browsing: BrowserSession?) -> Bool {
        if let browsing { return browsing.renamingEntry == nil && !browsing.selectedEntries.isEmpty }
        return !selectedTransfers.isEmpty
    }

    /// Kaldır komutu (⌘⌫) ve tarayıcıda düz ⌫ / ⌦: tarayıcıda seçili öğelerin sunucudan silinmesi sorulur (araç çubuğundaki
    /// Sil gibi); listede seçili aktarımlar kaldırılır. Tarayıcı gösterilirken listenin görünmeyen seçimi kaldırılmaz. Metin
    /// düzenlenirken tuş metne gider (⌘⌫: satırın başına kadar siler).
    func removeSelectionCommand(in browsing: BrowserSession?, editingText: Bool = AppModel.isEditingText) {
        guard !editingText else {
            NSApp?.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
            return
        }
        if let browsing {
            if canRemoveSelection(in: browsing) { requestDeleteRemote(browsing.selectedEntries, in: browsing) }
            return
        }
        requestRemove(selection, trashData: false)
    }

    /// →: uzak tarayıcıda tek seçili klasöre girer (dosyaları indirmez).
    @discardableResult
    func enterSelectedBrowserFolder(in session: BrowserSession, editingText: Bool = AppModel.isEditingText) -> Bool {
        guard !editingText, session.renamingEntry == nil, session.selection.count == 1,
              let entry = session.selectedEntries.first, entry.isDirectory else { return false }
        navigate(to: entry.path, in: session)
        return true
    }

    /// ←: uzak tarayıcıda bir üst klasöre döner.
    @discardableResult
    func navigateToParentBrowserFolder(in session: BrowserSession, editingText: Bool = AppModel.isEditingText) -> Bool {
        guard !editingText, session.renamingEntry == nil,
              let path = session.browser?.path, !path.isEmpty else { return false }
        navigate(to: RemotePath.parent(path), in: session)
        return true
    }
}
