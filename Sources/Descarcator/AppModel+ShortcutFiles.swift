// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Kestirmeler'in Dosyaları Yükle eylemine verilen bir dosya: diskteki yolu ya da (madde 490) yalnızca içeriği ve adı.
enum ShortcutFile {
    case url(URL)
    case data(Data, name: String)
}

// MARK: - Yalnızca içeriği verilen dosyalar (madde 490)

/// Kestirmeler bir dosyayı diskteki yolu olmadan, yalnızca içeriğiyle verebilir (`IntentFile.fileURL` nil). Eylem böyle bir
/// dosyayı atmaz: içerik uygulamanın kendi klasöründe (`<destek>/shortcut-files/<UUID>/<ad>`, klasörler 0700, dosya 0600)
/// bir dosyaya yazılır ve başka bir uygulamadan geldiği için karantinaya alınır (`DownloadQuarantine`), sonra her yükleme
/// gibi `uploadFromOtherApp`'ten geçer. Klasörü yalnızca rclone okur (aria2, Transmission ve birimler için `privateItems`).
/// Kopya, onu yükleyen aktarım bitince ya da listeden kaldırılınca silinir (başarısız yükleme yeniden denenebilsin diye
/// kalır); hiçbir şey başlamadıysa hemen; sayfa kullanıcının yanıtını bekliyorsa yanıt bir yükleme başlatınca o yüklemeyle,
/// başlatmazsa (sayfa iptal edildi, pencere kapandı, hiçbir öğe eklenmedi; madde 487) hemen, en geç sonraki açılışta.
extension AppModel {
    var shortcutFilesDirectory: URL { supportDirectory.appendingPathComponent("shortcut-files", isDirectory: true) }

    /// İçeriği kendi klasöründe bir dosyaya yazar ve karantinaya alır. - Returns: Dosya; yazılamadıysa nil (yüklenmez).
    func stageShortcutFile(_ data: Data, name: String) -> URL? {
        let folder = shortcutFilesDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(ShortcutInput.stagedFileName(name))
        do {
            try PrivateFiles.directory(shortcutFilesDirectory)
            try PrivateFiles.directory(folder)
            try PrivateFiles.write(data, to: file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            appLog.warning(.transfer, "A file a shortcut handed over without a path could not be written to a temporary file",
                           detail: error.localizedDescription)
            return nil
        }
        DownloadQuarantine.apply(to: file, agent: "Descarcator", origin: nil)
        pendingShortcutFolders.insert(folder.path)
        shortcutFilesPresent = true
        appLog.info(.transfer, "A file a shortcut handed over without a path was written to a quarantined temporary file: \(data.count) bytes")
        return file
    }

    /// Eylem bitti. Kullanıcının yanıtını beklemeyen kopyalar (yükleme başladı, hiçbir şey başlamadı, hata) artık beklemede
    /// sayılmaz: başlayan yüklemelerinkiler yükleme bitince, öbürleri hemen silinir.
    func releaseShortcutFiles(_ files: [URL], waitsForUser: Bool) {
        guard !files.isEmpty else { return }
        if !waitsForUser {
            for file in files { pendingShortcutFolders.remove(file.deletingLastPathComponent().path) }
        }
        sweepShortcutFiles()
    }

    /// Madde 487: öğeleri bekleten sayfa (Descarcator ile Yükle, aynı adlı öğe sorusu) yanıtlandı ya da kapandı. Bu öğelerin
    /// kopyaları artık beklemede sayılmaz: yüklemesi başlayanlarınki yükleme bitince, öbürleri hemen silinir. Kestirme
    /// kopyası olmayan öğeler (Finder'dan gelenler) etkilenmez.
    func sheetReleasedShortcutFiles(_ items: [URL]) {
        let folders = Set(items.map { $0.deletingLastPathComponent().path })
        guard !pendingShortcutFolders.isDisjoint(with: folders) else { return }
        pendingShortcutFolders.subtract(folders)
        sweepShortcutFiles()
    }

    /// "Descarcator ile Yükle" sayfasında Vazgeç: sayfa kapanır, kestirmenin kopyaları hemen silinir.
    func cancelUploadTarget() {
        let items = uploadTargetRequest?.items ?? []
        uploadTargetRequest = nil
        sheetReleasedShortcutFiles(items)
    }

    /// Aynı adlı öğe sorusunda Vazgeç: hiçbir şey aktarılmaz; yüklemedeyse kestirmenin kopyaları hemen silinir.
    func cancelSameName(_ request: SameNameRequest) {
        for session in browserSessions where session.sameNameRequest?.id == request.id { session.sameNameRequest = nil }
        if syncBackupsRequest?.sameName?.id == request.id { syncBackupsRequest?.sameName = nil }
        if request.direction == .upload { sheetReleasedShortcutFiles(request.items) }
    }

    /// Kullanılmayan kopyaları siler: bitmemiş bir yüklemenin (sıradaki, süren, duraklatılan, başarısız) öğesi olmayan ve
    /// kullanıcının yanıtını beklemeyen klasörler. Her yenilemede (kopya varken) ve açılışta (`atLaunch`: önceki oturumdan
    /// kalanlar) çalışır.
    func sweepShortcutFiles(atLaunch: Bool = false) {
        guard atLaunch || shortcutFilesPresent else { return }
        let root = shortcutFilesDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            shortcutFilesPresent = false
            return
        }
        let sources = records.values.filter { $0.direction == .upload && $0.rclone?.sync == nil && $0.status != .completed }
            .compactMap(\.localPath)
        var kept = 0
        for name in names {
            let folder = root.appendingPathComponent(name, isDirectory: true).path
            if sources.contains(where: { $0.hasPrefix(folder + "/") }) {
                // Artık yüklemesi tutar (yanıt bekleyen sayfa yüklemeyi başlattı).
                pendingShortcutFolders.remove(folder)
                kept += 1
            } else if pendingShortcutFolders.contains(folder) {
                kept += 1
            } else {
                try? FileManager.default.removeItem(atPath: folder)
            }
        }
        shortcutFilesPresent = kept > 0
    }
}
