// SPDX-License-Identifier: GPL-3.0-only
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

    /// Klasörü izlemeye başlar (açılışta ve ayar değişince); ayar kapalıysa durdurur. Klasör ana iş parçacığında okunmaz
    /// (madde 443): Masaüstü, Belgeler ya da İndirilenler'deki bir klasör macOS'un izin sorusunu, yavaş ya da takılmış bir
    /// ağ birimi açılışın ve arayüzün donmasını getirirdi. Açılışta motorlar hazır olduktan sonra çağrılır (pencere o
    /// zaman ekrandadır; pencere yoksa açılış bitmiştir); varlık denetimi ve akışın kurulması arka planda yapılır.
    func startWatchFolder() {
        stopWatchFolder()
        guard let folder = settings.watchFolder, !isTerminating else {
            watchFolderUnavailable = false
            return
        }
        watchTracker = WatchFolderTracker(handled: WatchFolderTracker.load(watchFolderStateFile))
        let generation = watchGeneration
        let stream = TorrentWatchFolder(folder: folder) { [weak self] in
            Task { @MainActor in self?.scanWatchFolder() }
        }
        watchStart = Task { [weak self] in
            let started = await Task.detached { stream.start() }.value
            // Bu arada durdurulduysa (ayar değişti, çıkış) akış kapatılır; başlatma bittiği için yarış yoktur.
            guard let self, generation == self.watchGeneration, !self.isTerminating else {
                stream.stop()
                return
            }
            self.watchStart = nil
            self.watchFolderUnavailable = !started
            self.watchFolderStream = stream
            self.scanWatchFolder()
        }
    }

    func stopWatchFolder() {
        // Süren başlatma ve tarama eskir: sonuçları kullanılmaz.
        watchGeneration &+= 1
        watchStart?.cancel()
        watchStart = nil
        watchScan = nil
        watchScanAgain = false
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

    /// Klasörü tarar; değişmeden kalan dosyaları ekler, hâlâ yazılan varsa kısa süre sonra yeniden tarar. Klasör arka
    /// planda okunur (madde 443); taramalar sırayla yapılır: süren bir tarama varken gelen istek, o bitince bir tarama
    /// daha yaptırır (bir dosya iki kez işlenmez).
    func scanWatchFolder() {
        guard let folder = settings.watchFolder, watchFolderStream != nil, !isTerminating else { return }
        guard watchScan == nil else {
            watchScanAgain = true
            return
        }
        let generation = watchGeneration
        let scan = watchFolderScan
        watchScan = Task { [weak self] in
            let files = await Task.detached { scan(folder) }.value
            await self?.finishWatchScan(files, generation: generation)
        }
    }

    private func finishWatchScan(_ files: [WatchedTorrentFile], generation: Int) async {
        guard generation == watchGeneration else { return }
        if !isTerminating {
            watchTracker.forgetMissing(files)
            let (ready, waiting) = watchTracker.update(files)
            for file in ready {
                await handleWatchedTorrent(file, generation: generation)
                guard generation == watchGeneration else { return }
            }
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
        watchScan = nil
        if watchScanAgain {
            watchScanAgain = false
            scanWatchFolder()
        }
    }

    /// Hazır bir dosya: okunur, denetlenir ve eklenir (ya da ekleme penceresine konur). Dosya arka planda okunur.
    private func handleWatchedTorrent(_ file: WatchedTorrentFile, generation: Int) async {
        watchTracker.markHandled(file)
        let name = OpenSafety.visibleName(file.name)
        guard file.size <= Int64(Self.maxMetadataFileBytes) else {
            showToast(settings.t(.toastWatchTooLarge, name), systemImage: "exclamationmark.triangle")
            return
        }
        let scan = watchFolderScan
        let (read, unchanged) = await Task.detached { () -> (Data?, Bool) in
            guard let data = try? Self.readSmallFile(file.url) else { return (nil, false) }
            // Okurken değiştiyse (yazma sürüyormuş) işlenmemiş sayılır: değişmeyince yeniden denenir.
            return (data, scan(file.url.deletingLastPathComponent()).contains(file))
        }.value
        guard generation == watchGeneration else { return }
        guard let data = read else {
            showToast(settings.t(.toastWatchUnreadable, name), systemImage: "exclamationmark.triangle")
            return
        }
        guard unchanged else {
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

    /// Testler: izleme klasörünün başlatılması, süren tarama ve oradan başlatılan eklemeler biter.
    func waitForWatchFolderAdds() async {
        while true {
            if let start = watchStart {
                await start.value
                if watchStart == start { watchStart = nil }
            } else if let scan = watchScan {
                await scan.value
                if watchScan == scan { watchScan = nil }
            } else if !watchAdds.isEmpty {
                let tasks = watchAdds
                watchAdds = []
                for task in tasks { await task.value }
            } else {
                return
            }
        }
    }
}
