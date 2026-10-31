// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import Foundation
import UniformTypeIdentifiers

/// Sunucudaki bir dosyanın düzenleme oturumu (Cyberduck'taki "Düzenle"): dosya uygulamanın kendi 0700 klasörüne indirilir,
/// seçilen düzenleyicide açılır ve kaydedildikçe (oturum başına bir kez onaylandıktan sonra) sunucuya yüklenir.
struct EditingSession: Identifiable, Equatable {
    enum State: Equatable {
        case downloading
        /// Yerel kopya sunucudakiyle aynı.
        case editing
        /// Kaydedilen değişiklikler henüz yüklenmedi (onay bekliyor ya da kullanıcı "Şimdi Değil" dedi).
        case modified
        case uploading
        /// Sunucudaki dosya açıldıktan sonra değişti; yüklemeden önce soruldu.
        case conflict
        case failed(String)
    }

    let id: UUID
    let remote: RemoteConnection
    /// Uzak yol ("public_html/index.php"); dosya ya da klasörü tarayıcıda taşınınca güncellenir.
    var path: String
    /// Oturumun klasörü (`<destek>/editing/<kimlik>`, 0700).
    let folder: URL
    /// Düzenleyicide açılan kopya (`<klasör>/edit/<ad>`).
    let file: URL
    var state: State
    /// Seçilen düzenleyici; nil ise varsayılan düzenleyici.
    var application: URL?
    /// Kullanıcı bu oturumda yüklemeyi onayladı: sonraki kayıtlar sormadan yüklenir.
    var uploadConfirmed = false
    /// Bu oturumda sunucudaki önceki sürüm saklandı (oturumun kendi sonraki yüklemeleri yeni sürüm üretmez).
    var keptVersion = false
    /// İndirmede ya da son yüklemede sunucudaki dosyanın hâli.
    var remoteState: RemoteFileState?
    /// İndirmede ya da son yüklemede yerel kopyanın içerik özeti.
    var syncedDigest: String?

    var name: String { RemotePath.lastComponent(path) }
    var isBusy: Bool { state == .downloading || state == .uploading }
}

/// Düzenleme oturumları (madde 28).
extension AppModel {
    var editingDirectory: URL { supportDirectory.appendingPathComponent("editing", isDirectory: true) }

    func editingSession(_ id: UUID) -> EditingSession? { editingSessions.first { $0.id == id } }

    private func updateSession(_ id: UUID, _ change: (inout EditingSession) -> Void) {
        guard let index = editingSessions.firstIndex(where: { $0.id == id }) else { return }
        change(&editingSessions[index])
    }

    /// Dosyayı düzenlemeye başlar; aynı dosya zaten düzenleniyorsa düzenleyicide yeniden açılır.
    /// - Parameter application: Seçilen düzenleyici ("Şununla Düzenle"); nil ise varsayılan düzenleyici.
    /// - Parameter browserSession: Dosyanın seçildiği tarayıcı (madde 37); açılamazsa hata onda gösterilir.
    func edit(_ entry: RemoteEntry, with application: URL? = nil, in browserSession: BrowserSession? = nil) {
        let browserSession = browserSession ?? mainBrowser
        guard let remote = browserSession.browser?.remote, !entry.isDirectory else { return }
        if let existing = editingSessions.first(where: { $0.remote.name == remote.name && $0.path == entry.path }) {
            if let application { updateSession(existing.id) { $0.application = application } }
            if !existing.isBusy { openEditingSession(existing.id) }
            return
        }
        Task { await startEditing(entry, on: remote, with: application, from: browserSession) }
    }

    /// Dosyayı indirir (karantinayla), izlemeye başlar ve düzenleyicide açar.
    func startEditing(_ entry: RemoteEntry, on remote: RemoteConnection, with application: URL?, from browserSession: BrowserSession? = nil) async {
        let id = UUID()
        let folder = editingDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        let file = folder.appendingPathComponent("edit", isDirectory: true).appendingPathComponent(UniqueName.sanitized(entry.name))
        editingSessions.append(EditingSession(id: id, remote: remote, path: RemotePath.normalized(entry.path), folder: folder, file: file,
                                              state: .downloading, application: application))
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            try PrivateFiles.directory(editingDirectory)
            try PrivateFiles.directory(folder)
            try PrivateFiles.directory(file.deletingLastPathComponent())
            guard let current = try await client.stat(remote, path: entry.path), !current.isDirectory else {
                throw RPCError.engine("object not found")
            }
            try await client.download(remote, path: entry.path, to: file)
            // İndirilen her dosya gibi karantinaya alınır (düzenleyici kaydedince yeni dosya yazsa da).
            DownloadQuarantine.apply(to: file, agent: "Descarcator", origin: nil)
            let digest = FileDigest.sha256(of: file)
            touchSession(remote.name)
            guard editingSession(id) != nil else {
                // İndirme sürerken oturum bitirildi.
                try? FileManager.default.removeItem(at: folder)
                return
            }
            updateSession(id) {
                $0.state = .editing
                $0.remoteState = RemoteFileState(current)
                $0.syncedDigest = digest
            }
            watchEditingSession(id)
            openEditingSession(id)
        } catch {
            editingSessions.removeAll { $0.id == id }
            try? FileManager.default.removeItem(at: folder)
            showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.engineError(error)), in: browserSession ?? mainBrowser)
        }
    }

    /// Kopyayı oturumun düzenleyicisinde (yoksa varsayılan düzenleyicide) açar.
    func openEditingSession(_ id: UUID, with application: URL? = nil) {
        if let application { updateSession(id) { $0.application = application } }
        guard let session = editingSession(id), FileManager.default.fileExists(atPath: session.file.path) else { return }
        openInEditor(session.file, session.application)
    }

    private func watchEditingSession(_ id: UUID) {
        guard let session = editingSession(id) else { return }
        editingWatchers[id]?.stop()
        let watcher = FileChangeWatcher(url: session.file) { [weak self] in
            Task { @MainActor in self?.editedFileChanged(id) }
        }
        watcher.start()
        editingWatchers[id] = watcher
    }

    /// Kopya diskte değişti (düzenleyiciler çoğu zaman yeni dosya yazıp adını değiştirerek kaydeder; izleyici klasörü de
    /// izler). İçerik gerçekten değiştiyse ilk kayıtta sorulur, onaydan sonra sormadan yüklenir.
    func editedFileChanged(_ id: UUID) {
        guard let session = editingSession(id), session.state != .downloading else { return }
        // Kaydedilirken dosya bir anlığına olmayabilir; sonraki olay yeniden denetler.
        guard let digest = FileDigest.sha256(of: session.file) else { return }
        if digest == session.syncedDigest {
            if session.state == .modified { updateSession(id) { $0.state = .editing } }
            return
        }
        switch session.state {
        case .uploading:
            editingRecheck.insert(id)
        case .conflict:
            break
        default:
            updateSession(id) { $0.state = .modified }
            if session.uploadConfirmed {
                Task { await uploadEditingSession(id) }
            } else {
                askToUpload(id)
            }
        }
    }

    private func askToUpload(_ id: UUID) {
        guard let session = editingSession(id), alert == nil else { return }
        alert = AlertItem(
            title: settings.t(.editUploadTitle, OpenSafety.visibleName(session.name)),
            message: settings.t(.editUploadMessage, OpenSafety.visibleName(session.remote.name)) + "\n\n"
                + settings.t(settings.keepRemoteVersions ? .uploadReplaceKeptNote : .uploadReplaceLostNote),
            actionTitle: settings.t(.editUpload),
            action: { [weak self] in Task { await self?.uploadEditingSession(id) } },
            cancelTitle: settings.t(.editNotNow)
        )
    }

    /// Kopyayı sunucudaki dosyanın yerine yükler. Bu açık bir istektir (onay ya da "Şimdi Yükle"); oturumun sonraki kayıtları
    /// sormadan yüklenir. Sunucudaki dosya açıldıktan sonra değiştiyse önce sorulur (`replacingChanges` onaydan sonra).
    /// Yüklenen, yüklemenin başladığı andaki kopyadır (anlık görüntü): yükleme sürerken kaydedilenler ardından yüklenir.
    func uploadEditingSession(_ id: UUID, replacingChanges: Bool = false) async {
        guard let session = editingSession(id), !session.isBusy else { return }
        updateSession(id) {
            $0.state = .uploading
            $0.uploadConfirmed = true
        }
        let outgoing = session.folder.appendingPathComponent("outgoing", isDirectory: true).appendingPathComponent(session.file.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: outgoing.deletingLastPathComponent()) }
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            try PrivateFiles.directory(outgoing.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: outgoing)
            try FileManager.default.copyItem(at: session.file, to: outgoing)
            let digest = FileDigest.sha256(of: outgoing)
            let current = try await client.stat(session.remote, path: session.path)
            let changed = session.remoteState?.differs(from: current) ?? false
            if changed, !replacingChanges {
                updateSession(id) { $0.state = .conflict }
                askAboutConflict(id)
                return
            }
            // Sunucudaki sürüm oturumun ilk yüklemesinde ve başkasının değişikliğinin üzerine yazılırken saklanır.
            let keeps = current != nil && (!session.keptVersion || changed)
            let backup = keeps ? backup(forItem: session.name, isDirectory: false, in: RemotePath.parent(session.path), on: session.remote) : nil
            try await client.replace(session.remote, path: session.path, with: outgoing, backup: backup)
            let uploaded = try await client.stat(session.remote, path: session.path)
            touchSession(session.remote.name)
            updateSession(id) {
                $0.state = .editing
                $0.remoteState = uploaded.map(RemoteFileState.init)
                $0.syncedDigest = digest
                $0.keptVersion = $0.keptVersion || backup != nil
            }
            showToast(settings.t(.editUploaded, OpenSafety.visibleName(session.name)), systemImage: "arrow.up.circle.fill")
            if backup != nil { await pruneVersions(of: session.name, in: RemotePath.parent(session.path), on: session.remote) }
            // Dosyanın klasörünü gösteren her tarayıcı yeniden listelenir (madde 37).
            await reloadSessions(showing: session.remote.name, folder: RemotePath.parent(session.path))
        } catch {
            updateSession(id) { $0.state = .failed(self.settings.engineError(error)) }
            showToast(settings.t(.editStateFailed, settings.engineError(error)), systemImage: "exclamationmark.triangle")
        }
        // Yükleme sürerken kaydedildiyse (ya da hata sonrası) yeniden denetlenir.
        if editingRecheck.remove(id) != nil || editingSession(id)?.state == .editing { editedFileChanged(id) }
    }

    private func askAboutConflict(_ id: UUID) {
        guard let session = editingSession(id) else { return }
        alert = AlertItem(
            title: settings.t(.editConflictTitle, OpenSafety.visibleName(session.name)),
            message: settings.t(.editConflictMessage) + "\n\n"
                + settings.t(settings.keepRemoteVersions ? .uploadReplaceKeptNote : .uploadReplaceLostNote),
            actionTitle: settings.t(.editConflictReplace),
            action: { [weak self] in Task { await self?.uploadEditingSession(id, replacingChanges: true) } },
            isDestructive: true
        )
    }

    /// Kopyada yüklenmemiş değişiklik var.
    func hasUnsavedChanges(_ session: EditingSession) -> Bool {
        guard session.state != .downloading, let digest = FileDigest.sha256(of: session.file) else { return false }
        return digest != session.syncedDigest
    }

    /// Düzenlemeyi bitirir. Yüklenmemiş değişiklik varsa sorulur: yüklenip bitirilir ya da düzenlenen kopya Çöp
    /// Sepeti'ne taşınır. Değişiklik yoksa kopya (sunucudakiyle aynı, uygulamanın kendi dosyası) silinir.
    func requestEndEditing(_ id: UUID) {
        guard let session = editingSession(id) else { return }
        guard hasUnsavedChanges(session) else {
            endEditing(id, trashCopy: false)
            return
        }
        alert = AlertItem(
            title: settings.t(.editEndTitle, OpenSafety.visibleName(session.name)), message: settings.t(.editEndMessage),
            actionTitle: settings.t(.editEndUpload),
            action: { [weak self] in
                Task {
                    guard let self else { return }
                    await self.uploadEditingSession(id, replacingChanges: false)
                    if self.editingSession(id)?.state == .editing { self.endEditing(id, trashCopy: false) }
                }
            },
            secondaryTitle: settings.t(.editEndDiscard),
            secondaryAction: { [weak self] in self?.endEditing(id, trashCopy: true) }
        )
    }

    /// Oturumu kapatır: izleyici durur, `trashCopy` ise düzenlenen kopya Çöp Sepeti'ne taşınır, klasör silinir.
    func endEditing(_ id: UUID, trashCopy: Bool) {
        guard let session = editingSession(id) else { return }
        editingWatchers.removeValue(forKey: id)?.stop()
        editingRecheck.remove(id)
        editingSessions.removeAll { $0.id == id }
        if trashCopy, FileManager.default.fileExists(atPath: session.file.path) {
            do {
                try moveToTrash(session.file)
            } catch {
                // Taşınamayan kopya silinmez; klasör de kalır (açılışta yeniden denenir).
                showToast(settings.t(.toastTrashFailed, 1), systemImage: "exclamationmark.triangle")
                return
            }
        }
        try? FileManager.default.removeItem(at: session.folder)
    }

    /// Düzenlenen dosyanın klasörünü tarayıcıda açar.
    func showEditingSessionOnServer(_ id: UUID) {
        guard let session = editingSession(id), remotes.contains(where: { $0.name == session.remote.name }) else { return }
        sidebarSelection = .remote(session.remote.name)
        selectRemote(session.remote.name)
        navigate(to: RemotePath.parent(session.path))
        mainBrowser.selection = [session.path]
    }

    /// Çıkarken: değişikliği olmayan oturumların kopyaları silinir; yüklenmemiş değişikliği olanlar bırakılır ve bir
    /// sonraki açılışta Çöp Sepeti'ne taşınır (hiçbir zaman kalıcı olarak silinmez).
    func closeEditingSessions() {
        for session in editingSessions {
            editingWatchers.removeValue(forKey: session.id)?.stop()
            if !hasUnsavedChanges(session) { try? FileManager.default.removeItem(at: session.folder) }
        }
        editingSessions = []
        editingRecheck = []
    }

    /// Açılışta: önceki oturumdan kalan düzenleme klasörleri (yüklenmemiş değişiklikler ya da çökme). Düzenlenen kopyalar
    /// Çöp Sepeti'ne taşınır ve bildirilir; klasörlerin geri kalanı (uygulamanın kendi dosyaları) silinir.
    func recoverEditingLeftovers() {
        // `readdir` ile (madde 85): FileManager "._config" gibi bir kopyayı göstermez; kopya Çöp Sepeti'ne taşınmadan klasörle
        // birlikte kalıcı olarak silinirdi.
        let folders = (DirectoryEntries.names(atPath: editingDirectory.path) ?? []).map { editingDirectory.appendingPathComponent($0) }
        var recovered: [String] = []
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let edits = folder.appendingPathComponent("edit", isDirectory: true)
            var keep = false
            for copy in (DirectoryEntries.names(atPath: edits.path) ?? []).map({ edits.appendingPathComponent($0) }) {
                do {
                    try moveToTrash(copy)
                    recovered.append(copy.lastPathComponent)
                } catch {
                    keep = true
                }
            }
            if !keep { try? FileManager.default.removeItem(at: folder) }
        }
        guard !recovered.isEmpty else { return }
        let names = recovered.prefix(5).map(OpenSafety.visibleName).joined(separator: ", ")
        if alert == nil {
            alert = AlertItem(title: settings.t(.editRecoveredTitle), message: settings.t(.editRecoveredMessage, names))
        } else {
            showToast(settings.t(.editRecoveredTitle), systemImage: "trash")
        }
    }

    func editingStatus(_ session: EditingSession) -> String {
        switch session.state {
        case .downloading: settings.t(.editStateDownloading)
        case .editing: settings.t(.editStateEditing)
        case .modified: settings.t(.editStateModified)
        case .uploading: settings.t(.editStateUploading)
        case .conflict: settings.t(.editStateConflict)
        case .failed(let message): settings.t(.editStateFailed, message)
        }
    }
}

/// Düzenleyici uygulamalar: dosya türünü açabilenler, varsayılan düzenleyici ve açma. Açıldığında kod çalıştıran
/// uygulamalar (Terminal, Yükleyici…) varsayılan düzenleyici olarak kullanılmaz: ".command" gibi bir dosya "Düzenle" ile
/// çalıştırılmaz, metin düzenleyicide açılır. "Şununla Düzenle" ile seçilen uygulama kullanıcının açık seçimidir.
enum EditorApps {
    static let runners: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.apple.installer", "com.apple.archiveutility",
        "com.apple.DiskImageMounter", "com.apple.systempreferences", "com.apple.shortcuts", "com.apple.ScriptEditor2",
        "com.apple.Automator", "com.apple.automator.runner",
    ]

    static func bundleIdentifier(_ application: URL) -> String? { Bundle(url: application)?.bundleIdentifier }

    /// Varsayılan düzenleyici: dosyanın varsayılan uygulaması, kod çalıştıran bir uygulamaysa sistemin metin düzenleyicisi.
    static func defaultEditor(for file: URL) -> URL? {
        if let application = NSWorkspace.shared.urlForApplication(toOpen: file),
           let identifier = bundleIdentifier(application), !runners.contains(identifier) {
            return application
        }
        return NSWorkspace.shared.urlForApplication(toOpen: .plainText)
    }

    /// Bu adı taşıyan dosyayı açabilen uygulamalar (varsayılan önce, sonra ada göre; en çok 12).
    static func applications(forName name: String) -> [URL] {
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
        let all = NSWorkspace.shared.urlsForApplications(toOpen: type)
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: type)
        var seen = Set<String>()
        let unique = all.filter { seen.insert($0.standardizedFileURL.path).inserted }
        let rest = unique.filter { $0 != preferred }.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
        return Array(((preferred.map { [$0] } ?? []) + rest).prefix(12))
    }

    static func displayName(_ application: URL) -> String {
        (FileManager.default.displayName(atPath: application.path) as NSString).deletingPathExtension
    }

    static func icon(_ application: URL) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: application.path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    static func open(_ file: URL, with application: URL?) {
        guard let editor = application ?? defaultEditor(for: file) else { return }
        NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    /// "Diğer…": Uygulamalar klasöründen bir düzenleyici seçilir.
    static func chooseOther(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
