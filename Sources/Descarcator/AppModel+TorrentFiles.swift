// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import Foundation

/// Torrentin .torrent dosyası okunamadı.
enum TorrentFileError: Error, Equatable {
    /// Daemon bu torrent için .torrent dosyası bildirmiyor (magnetin bilgisi henüz gelmedi).
    case notAvailable
    /// Daemon'un bildirdiği yol kendi durum klasöründe değil ya da .torrent değil (okunmaz).
    case unexpectedPath
    /// Dosyanın bilgi özeti torrentinkiyle aynı değil.
    case mismatch
}

// MARK: - Torrent dosyaları (madde 27)

/// Transmission 4.1.4 eklenen her torrentin .torrent dosyasını kendi durum klasörüne yazar (`<config>/Torrents/<özet>.torrent`,
/// eklenen dosyayla bayt bayt aynı; doğrulandı) ve yolunu `torrent-get` `torrentFile` ile bildirir. Uygulama yalnızca o
/// klasördeki, bilgi özeti torrentinkine uyan dosyayı okur. Farklı Kaydet aynı adlı dosyanın üzerine yazmaz: Kaydet paneli
/// sorduktan sonra eski dosya Çöp Sepeti'ne taşınır. Paylaşım için dosya torrentin adıyla uygulamanın kendi geçici
/// klasörüne kopyalanır (daemon'un klasörü hiçbir paylaşım hizmetine verilmez). Eklenen .torrent dosyalarını Çöp
/// Sepeti'ne taşıma uygulamanındır: daemon'un `trash-original-torrent-files`'ı kapalı kalır (uygulama torrentin içeriğini
/// RPC ile gönderir, daemon kaynak dosyayı hiç görmez).
extension AppModel {
    var torrentShareDirectory: URL { supportDirectory.appendingPathComponent("torrent-share", isDirectory: true) }

    /// .torrent dosyası var mı: torrent ve bilgisi gelmiş (magnetlerde dosya listesi bilinmeden yok).
    func canExportTorrentFile(_ transfer: Transfer) -> Bool {
        transfer.engine == .transmission && transfer.totalBytes != nil && transfer.status != .fetchingMetadata
    }

    /// Kaydet panelinin önerdiği ad: torrentin adı (yol ayırıcıları olmadan) ve ".torrent".
    func suggestedTorrentFileName(_ transfer: Transfer) -> String {
        let base = OpenSafety.visibleName(transfer.name).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed.hasPrefix(".") ? transfer.id.native : trimmed) + ".torrent"
    }

    /// Daemon'un sakladığı .torrent dosyasının içeriği.
    func torrentFileData(_ id: TransferID) async throws -> Data {
        guard id.engine == .transmission, let client = await transmission.client else { throw EngineError.notFound(.transmission) }
        guard let reply = try await client.torrents(fields: ["hashString", "torrentFile"], hashes: [id.native]).first,
              let path = reply["torrentFile"]?.string, !path.isEmpty else { throw TorrentFileError.notAvailable }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let config = transmission.configDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard file.pathExtension.lowercased() == "torrent" else { throw TorrentFileError.notAvailable }
        guard file.path.hasPrefix(config.path + "/") else { throw TorrentFileError.unexpectedPath }
        let data = try Self.readSmallFile(file)
        guard (try? TorrentMetainfo.parse(data))?.infoHash?.lowercased() == id.native.lowercased() else { throw TorrentFileError.mismatch }
        return data
    }

    /// Farklı Kaydet: aynı adlı dosya (panel değiştirmeyi onayladı) önce Çöp Sepeti'ne taşınır, hiçbir dosyanın üzerine
    /// yazılmaz. - Returns: Kaydedildi.
    @discardableResult
    func saveTorrentFile(_ id: TransferID, to target: URL) async -> Bool {
        do {
            let data = try await torrentFileData(id)
            try saveCreatedTorrent(data, to: target)
            showToast(settings.t(.toastTorrentFileSaved, OpenSafety.visibleName(target.lastPathComponent)), systemImage: "doc.badge.arrow.up",
                      reveal: target)
            return true
        } catch {
            alert = AlertItem(title: settings.t(.torrentFileErrorTitle), message: torrentFileErrorMessage(error))
            return false
        }
    }

    /// Paylaşım için torrentin adıyla bir kopya (uygulamanın 0700 klasöründe; açılışta temizlenir).
    func exportTorrentFileForSharing(_ id: TransferID) async -> URL? {
        guard let transfer = transfer(id) else { return nil }
        do {
            let data = try await torrentFileData(id)
            let folder = try PrivateFiles.directory(torrentShareDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true))
            let target = folder.appendingPathComponent(suggestedTorrentFileName(transfer))
            try PrivateFiles.write(data, to: target)
            return target
        } catch {
            alert = AlertItem(title: settings.t(.torrentFileErrorTitle), message: torrentFileErrorMessage(error))
            return nil
        }
    }

    func torrentFileErrorMessage(_ error: Error) -> String {
        switch error {
        case TorrentFileError.notAvailable: settings.t(.torrentFileNotAvailable)
        case TorrentFileError.unexpectedPath, TorrentFileError.mismatch: settings.t(.torrentFileUnexpected)
        default: settings.engineError(error)
        }
    }

    /// "Eklenen .torrent dosyalarını Çöp Sepeti'ne taşı" (varsayılan kapalı): yalnızca eklenen dosya, yalnızca içeriği
    /// eklenenle aynıysa (o arada değiştiyse dokunulmaz) ve yalnızca Çöp Sepeti'ne. Uygulamanın kendi klasörlerindeki
    /// dosyalara hiç dokunulmaz.
    func trashAddedTorrentFile(_ url: URL, added data: Data) {
        guard settings.trashAddedTorrentFiles else { return }
        let file = url.standardizedFileURL
        let support = supportDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard !file.resolvingSymlinksInPath().path.hasPrefix(support) else { return }
        guard (try? Self.readSmallFile(file)) == data else { return }
        do {
            try moveToTrash(file)
        } catch {
            showToast(settings.t(.toastTorrentTrashFailed, OpenSafety.visibleName(file.lastPathComponent)), systemImage: "exclamationmark.triangle")
        }
    }
}

/// Kaydet paneli ve paylaşım seçicisi.
enum TorrentFilePanels {
    @MainActor
    static func save(_ transfer: Transfer, model: AppModel, settings: AppSettings) {
        guard model.canExportTorrentFile(transfer) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.suggestedTorrentFileName(transfer)
        panel.allowedContentTypes = [.init(filenameExtension: "torrent")].compactMap { $0 }
        panel.canCreateDirectories = true
        panel.prompt = settings.t(.panelSaveTorrent)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.saveTorrentFile(transfer.id, to: url) }
    }

    /// Paylaşım seçicisi ana pencerenin içeriğinde, farenin bulunduğu yerde açılır.
    @MainActor
    static func share(_ transfer: Transfer, model: AppModel) {
        guard model.canExportTorrentFile(transfer) else { return }
        Task { @MainActor in
            guard let url = await model.exportTorrentFileForSharing(transfer.id),
                  let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { return }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let picker = NSSharingServicePicker(items: [url])
            picker.show(relativeTo: NSRect(origin: point, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }
}
