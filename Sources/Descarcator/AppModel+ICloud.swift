// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Yalnızca iCloud'da duran (dataless) dosyalar (madde 449): yüklenen ya da eşitlenen klasörde ve Create Torrent
/// kaynağında motor başlamadan bir kez sorulur. "Dışarıda Bırak" köke bağlı kurallarla onları işin dışında tutar,
/// "Önce iCloud'dan İndir" uygulamaya indirtir (dosyalar açılmaz, `ICloudPlaceholders`), Vazgeç hiçbir şey başlatmaz.
/// Motor hiçbir zaman iCloud'da duran bir dosyayı okumaz: yanıttan sonra hâlâ bekleyenler de dışarıda kalır.
extension AppModel {
    /// Aktarımın yerel klasörü (eşitlemenin yerel tarafı, yüklenen klasör ya da tek dosyanın klasörü; gerçek yol).
    private func localBase(of spec: RcloneSpec) -> String {
        EngineSandbox.resolved(URL(fileURLWithPath: spec.sync?.localPath ?? spec.srcFs)).path
    }

    /// Duraklatılmış aktarım için soruyu gösterir. Tek dosya dışarıda bırakılamaz (yalnızca indirme ya da Vazgeç).
    func askAboutDataless(_ id: TransferID, check: SourceCheck) {
        guard let record = records[id], let spec = record.rclone else { return }
        let base = localBase(of: spec)
        let paths = check.datalessItems.map { base + "/" + $0 }
        // Soru yerel öğeleri anlatır: yerel klasörün (tek dosyada dosyanın) adı, sunucudaki ad değil.
        let local = spec.isDirectory || spec.sync != nil ? URL(fileURLWithPath: spec.sync?.localPath ?? spec.srcFs).lastPathComponent
            : spec.srcRemote ?? record.name
        let name = OpenSafety.visibleName(local)
        let size = settings.bytes(check.datalessBytes)
        let fits = ICloudPlaceholders.fits(check.datalessBytes, near: URL(fileURLWithPath: base))
        let canLeaveOut = spec.isDirectory || spec.sync != nil
        var message = canLeaveOut ? settings.t(.datalessMessage, paths.count, name, size) : settings.t(.datalessDownloadOnlyMessage, paths.count, name, size)
        if spec.sync != nil { message += " " + settings.t(.datalessRememberedForPair) }
        if !fits { message += " " + settings.t(.datalessNoSpace) }
        var question = AlertItem(title: settings.t(.datalessTitle), message: message)
        if canLeaveOut {
            question.actionTitle = settings.t(.datalessLeaveOut)
            question.action = { [weak self] in self?.answerDataless(id, downloading: nil) }
            if fits {
                question.secondaryTitle = settings.t(.datalessDownloadFirst)
                question.secondaryAction = { [weak self] in self?.answerDataless(id, downloading: paths) }
            }
        } else if fits {
            question.actionTitle = settings.t(.datalessDownloadFirst)
            question.action = { [weak self] in self?.answerDataless(id, downloading: paths) }
        }
        appLog.info(.transfer, "Asked about \(paths.count) item(s) that are only in iCloud before starting a transfer")
        alert = question
    }

    /// Yanıt: aktarım sıraya döner. `downloading` verilirse önce o öğeler iCloud'dan indirilir (sınırlı bekleme).
    func answerDataless(_ id: TransferID, downloading paths: [String]?) {
        guard records[id]?.rclone != nil else { return }
        records[id]?.rclone?.datalessAnswered = true
        recordsDirty = true
        guard let paths else {
            // Madde 478: eşitleme çiftinde "Dışarıda Bırak" çifte yazılır (indirme yanıtı hatırlanmaz).
            if let pairID = records[id]?.rclone?.sync?.pairID, syncPair(pairID)?.iCloudOnly != .leaveOut {
                updatePair(pairID) { $0.iCloudOnly = .leaveOut }
                appLog.info(.transfer, "Remembered Leave Them Out for iCloud-only items of a sync pair")
            }
            resume([id])
            return
        }
        showToast(settings.t(.toastICloudDownloading, paths.count), systemImage: "icloud.and.arrow.down")
        Task {
            let left = await Self.downloadFromICloud(paths)
            appLog.info(.transfer, "Downloaded \(paths.count - left) of \(paths.count) item(s) from iCloud before starting a transfer")
            resume([id])
        }
    }

    /// Madde 478: çiftin ayarlarındaki "Yeniden Sor" hatırlanan "Dışarıda Bırak"ı hemen unutur (sayfa kaydedilmese de);
    /// sonraki çalışma yeniden sorar.
    func askAgainAboutICloudOnly(_ pairID: UUID) {
        guard syncPair(pairID)?.iCloudOnly == .leaveOut else { return }
        updatePair(pairID) { $0.iCloudOnly = .ask }
        appLog.info(.transfer, "A sync pair asks about iCloud-only items again")
    }

    /// Create Torrent kaynağı (araç dışlayamaz): yalnızca "Önce iCloud'dan İndir" ya da Vazgeç.
    func askAboutDatalessSource(_ paths: [String], bytes: Int64, source: URL, target: URL) {
        let fits = ICloudPlaceholders.fits(bytes, near: source.deletingLastPathComponent())
        var message = settings.t(.datalessDownloadOnlyMessage, paths.count, OpenSafety.visibleName(source.lastPathComponent), settings.bytes(bytes))
        if !fits { message += " " + settings.t(.datalessNoSpace) }
        var question = AlertItem(title: settings.t(.datalessTitle), message: message)
        if fits {
            question.actionTitle = settings.t(.datalessDownloadFirst)
            question.action = { [weak self] in
                guard let self else { return }
                showToast(settings.t(.toastICloudDownloading, paths.count), systemImage: "icloud.and.arrow.down")
                updateCreateTorrent { $0.isCreating = true }
                createTorrentTask?.cancel()
                createTorrentTask = Task {
                    _ = await Self.downloadFromICloud(paths)
                    guard !Task.isCancelled, self.createTorrentRequest != nil else { return }
                    self.updateCreateTorrent { $0.isCreating = false }
                    await self.createTorrent(saveTo: target, afterICloudDownload: true)
                }
            }
        }
        alert = question
    }

    /// İndirmeleri ana aktörün dışında başlatır ve bekler. - Returns: Hâlâ iCloud'da olanların sayısı.
    nonisolated static func downloadFromICloud(_ paths: [String]) async -> Int {
        await Task.detached {
            ICloudPlaceholders.startDownloading(paths)
            return await ICloudPlaceholders.waitUntilLocal(paths).count
        }.value
    }
}
