// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - İzleme klasörü (madde 19)

/// Klasöre konan .torrent dosyalarını uygulama ekler: FSEvents her değişiklikte klasörü taratır, hâlâ yazılan dosya
/// (boyutu, zamanı ya da inode'u değişen) iki saniye değişmeden kalana kadar beklenir, sonra kullanıcının açtığı bir
/// .torrent ile aynı yoldan eklenir (boyut sınırı, okuma, yineleme denetimi, ekleme penceresinin kuralları, hazırlık
/// klasörü ve ad denetimi, bitince karantina). Okunamayan dosya bir kez söylenir; işlenen dosyalar `watch-folder.json`'da
/// tutulur, açılışta yeniden eklenmez. Kaynak dosyaya yalnızca "eklenen .torrent dosyalarını Çöp Sepeti'ne taşı" açıksa
/// dokunulur (madde 27); hiçbir zaman silinmez. Klasörü yalnızca uygulama okur: motorun kum havuzu ona izin istemez,
/// torrentin içeriği RPC ile gönderilir. Transmission'ın kendi `watch-dir`'i kapalı kalır.
extension AppModel {
    /// Hâlâ yazılan dosya varken yeniden tarama aralığı.
    static let watchRescanInterval: Duration = .seconds(1)

    var watchFolderStateFile: URL { supportDirectory.appendingPathComponent("watch-folder.json") }

    /// Klasörü izlemeye başlar (açılışta ve ayar değişince); ayar kapalıysa durdurur.
    func startWatchFolder() {
        stopWatchFolder()
        guard let folder = settings.watchFolder, !isTerminating else {
            watchFolderUnavailable = false
            return
        }
        watchTracker = WatchFolderTracker(handled: WatchFolderTracker.load(watchFolderStateFile))
        let stream = TorrentWatchFolder(folder: folder) { [weak self] in
            Task { @MainActor in self?.scanWatchFolder() }
        }
        watchFolderUnavailable = !stream.start()
        watchFolderStream = stream
        scanWatchFolder()
    }

    func stopWatchFolder() {
        watchFolderStream?.stop()
        watchFolderStream = nil
        watchRescan?.cancel()
        watchRescan = nil
    }

    /// Ayarlar'da seçilen klasör (nil: kapalı).
    func setWatchFolder(_ folder: URL?) {
        let path = folder?.standardizedFileURL.path
        guard path != settings.watchFolderPath else { return }
        settings.watchFolderPath = path
        // Başka bir klasörün işlenmiş dosyaları yeni klasörde anlamsızdır.
        try? FileManager.default.removeItem(at: watchFolderStateFile)
        startWatchFolder()
    }

    /// Klasörü tarar; değişmeden kalan dosyaları ekler, hâlâ yazılan varsa kısa süre sonra yeniden tarar.
    func scanWatchFolder() {
        guard let folder = settings.watchFolder, watchFolderStream != nil, !isTerminating else { return }
        let files = TorrentWatchScan.candidates(in: folder)
        watchTracker.forgetMissing(files)
        let (ready, waiting) = watchTracker.update(files)
        for file in ready { handleWatchedTorrent(file) }
        try? watchTracker.save(watchFolderStateFile)
        watchRescan?.cancel()
        watchRescan = nil
        if waiting {
            watchRescan = Task { [weak self] in
                try? await Task.sleep(for: Self.watchRescanInterval)
                guard !Task.isCancelled else { return }
                self?.scanWatchFolder()
            }
        }
    }

    /// Hazır bir dosya: okunur, denetlenir ve eklenir (ya da ekleme penceresine konur).
    private func handleWatchedTorrent(_ file: WatchedTorrentFile) {
        watchTracker.markHandled(file)
        let name = OpenSafety.visibleName(file.name)
        guard file.size <= Int64(Self.maxMetadataFileBytes) else {
            showToast(settings.t(.toastWatchTooLarge, name), systemImage: "exclamationmark.triangle")
            return
        }
        guard let data = try? Self.readSmallFile(file.url) else {
            showToast(settings.t(.toastWatchUnreadable, name), systemImage: "exclamationmark.triangle")
            return
        }
        // Okurken değiştiyse (yazma sürüyormuş) işlenmemiş sayılır: değişmeyince yeniden denenir.
        guard TorrentWatchScan.candidates(in: file.url.deletingLastPathComponent()).contains(file) else {
            watchTracker.forget(file)
            return
        }
        guard (try? TorrentMetainfo.parse(data)) != nil else {
            showToast(settings.t(.toastWatchUnreadable, name), systemImage: "exclamationmark.triangle")
            return
        }
        guard let link = LinkClassifier.classify(file.path, line: 1), link.kind == .torrentFile else { return }
        if settings.showAddTorrentWindow {
            presentMainWindow()
            beginAddTorrents([link], usesSidebarLabel: false)
        } else {
            let directory = settings.downloadDirectory
            watchAdds.append(Task { await add([link], directory: directory, followsRules: true) })
        }
    }

    /// Testler: izleme klasöründen başlatılan eklemeler biter.
    func waitForWatchFolderAdds() async {
        while !watchAdds.isEmpty {
            let tasks = watchAdds
            watchAdds = []
            for task in tasks { await task.value }
        }
    }
}
