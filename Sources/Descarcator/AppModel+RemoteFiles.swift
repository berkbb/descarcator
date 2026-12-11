// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// "Taşı…" sayfası: seçilen öğeler ve hedef klasör seçimi.
struct MoveRequest: Identifiable {
    let id = UUID()
    let remote: RemoteConnection
    let entries: [RemoteEntry]
    /// Sayfanın açıldığı klasör.
    let startPath: String
    /// Ekran dışı çizim ve düzen testleri: klasör listesi rclone'a gidilmeden verilir.
    var preview: [RemoteEntry]?
}

/// Uzak öğelerde yeniden adlandırma, taşıma ve çoğaltma (madde 7). İşlemler sunucuda yapılır (rclone `movefile`,
/// `copyfile`, `sync/move`, `sync/copy`); hiçbir ad sormadan üzerine yazılmaz.
extension AppModel {
    // MARK: Yeniden adlandırma

    func beginRename(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard session.listedEntries.contains(where: { $0.id == entry.id }) else { return }
        session.selection = [entry.id]
        session.renamingEntry = entry.id
    }

    /// Öğeyi yeniden adlandırır (Enter ya da odak kaybı). Aynı adlı dosya varsa önce sorulur; yerine yazılırsa eski dosya
    /// (ayar açıksa) önceki sürüm olarak saklanır. Aynı adlı klasörün ya da dosya-klasör çakışmasının üzerine yazılmaz.
    /// Madde 149: büyük küçük harf ayrımsız (ya da ayrımlı olduğu bilinmeyen) sunucuda başka bir öğenin harf çeşidi tam ad
    /// gibi sorulur (sunucudaki adıyla) ve yalnızca harfleri değişen ad geçici bir addan geçer (`RcloneClient.changeCase`).
    /// Madde 280: rclone SFTP, WebDAV ve FTP'yi diski ne olursa olsun ayrımlı sayar; ayrımlı bilinen bağlantıda listede harf
    /// çeşidi olan ama tam adı olmayan yeni ad önce sunucuya sorulur (`uploadNamesIgnoreCase(on:folder:probing:)`, madde
    /// 148'deki gibi): sunucu bulursa bağlantı ayrımsız sayılır ve ad ayrımsız sunucudaki gibi işlenir.
    func rename(_ entry: RemoteEntry, to newName: String, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        session.renamingEntry = nil
        guard let state = session.browser else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != entry.name else { return }
        // Madde 93: denetim karakterli ad (satır sonu, NUL, U+202E…) kendi iletisiyle reddedilir; rclone'a hiçbir şey gitmez.
        if let problem = UniqueName.remoteNameProblem(name) {
            showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.engineError(problem)), in: session)
            return
        }
        let folder = RemotePath.parent(entry.path)
        // Alt klasörlerde aramanın sonucu başka bir klasörde olabilir: aynı adlı öğe o klasörde aranır.
        let siblings = session.listedEntries.filter { RemotePath.parent($0.path) == RemotePath.normalized(folder) }
        let ignoresCase = uploadNamesIgnoreCase(on: state.remote)
        let folded = UniqueName.caseFolded(name)
        if !ignoresCase, !siblings.contains(where: { $0.name == name }), siblings.contains(where: { UniqueName.caseFolded($0.name) == folded }) {
            let remote = state.remote
            Task {
                let probed = await uploadNamesIgnoreCase(on: remote, folder: folder, probing: [name])
                continueRename(entry, to: name, siblings: siblings, ignoresCase: probed, on: remote, session: session)
            }
            return
        }
        continueRename(entry, to: name, siblings: siblings, ignoresCase: ignoresCase, on: state.remote, session: session)
    }

    /// Adın kurala göre sınanması: tam ad ya da (ayrımsız sunucuda) başka bir öğenin harf çeşidi sorulur, yoksa taşınır.
    private func continueRename(_ entry: RemoteEntry, to name: String, siblings: [RemoteEntry], ignoresCase: Bool,
                                on remote: RemoteConnection, session: BrowserSession) {
        let destination = RemotePath.join(RemotePath.parent(entry.path), name)
        let folded = UniqueName.caseFolded(name)
        let caseVariant = ignoresCase ? siblings.first { $0.id != entry.id && UniqueName.caseFolded($0.name) == folded } : nil
        if let existing = siblings.first(where: { $0.name == name }) ?? caseVariant {
            guard !existing.isDirectory, !entry.isDirectory else {
                showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.engineError(RemoteFileError.exists(existing.name))),
                          in: session)
                return
            }
            var message = settings.t(settings.keepRemoteVersions ? .uploadReplaceKeptNote : .uploadReplaceLostNote)
            if existing.name != name { message += "\n\n" + settings.t(.sameNameCaseNote) }
            showAlert(AlertItem(
                title: settings.t(.renameReplaceTitle, OpenSafety.visibleName(existing.name)),
                message: message,
                actionTitle: settings.t(.uploadReplaceButton),
                action: { [weak self] in
                    Task { await self?.performRename(entry, to: destination, in: remote, replacing: existing, session: session) }
                },
                isDestructive: true
            ), in: session)
            return
        }
        let caseOnly = ignoresCase && UniqueName.caseFolded(entry.name) == folded
        Task { await performRename(entry, to: destination, in: remote, replacing: nil, caseOnly: caseOnly, session: session) }
    }

    /// Madde 340: yerel bağlantının bu klasörü büyük küçük harfi ayıran bir birimde (`pathconf`, ana iş parçacığı dışında).
    /// rclone'un yerel arka ucu orada `operations/stat`'ta harf ayrımsız arar; `requireFree` harf çeşidini boş sayar.
    func localFolderKeepsCase(on remote: RemoteConnection, folder: String) async -> Bool {
        guard let root = remoteLocalRoots[remote.name] else { return false }
        let path = (root as NSString).appendingPathComponent(RemotePath.normalized(folder))
        return await Task.detached(priority: .utility, operation: { LocalFolderNameCase.volumeRule(at: path) }).value == .sensitive
    }

    /// - Parameter replacing: Kullanıcının yerine yazılmasını onayladığı dosya: önce önceki sürüm olarak saklanır (ayar
    ///   kapalıysa silinir), sonra ad boşalınca taşınır. rclone'un kendi üzerine yazmasına bırakılmaz: aynı boyutlu hedefi
    ///   (FTP) aynı dosya sayıp kaynağı silerdi.
    /// - Parameter caseOnly: Yalnızca harfler değişiyor ve sunucu adları ayrımsız karşılaştırıyor (madde 149).
    func performRename(_ entry: RemoteEntry, to destination: String, in remote: RemoteConnection, replacing existing: RemoteEntry?,
                       caseOnly: Bool = false, session: BrowserSession? = nil) async {
        let session = session ?? mainBrowser
        // Madde 534: iş sürerken tarayıcının ilerleme kartında görünür.
        let (renamed, long) = await withBrowserActivity(.renaming, item: entry.name, in: session) { _ in
            await renameSteps(entry, to: destination, in: remote, replacing: existing, caseOnly: caseOnly, session: session)
        }
        reportBrowserJob(renamed ? settings.t(.notifyRenamedRemote, OpenSafety.visibleName(RemotePath.lastComponent(destination))) : nil,
                         systemImage: "pencil", toast: false, long: long, remote: remote.name, in: session)
    }

    /// - Returns: Ad değişti.
    private func renameSteps(_ entry: RemoteEntry, to destination: String, in remote: RemoteConnection, replacing existing: RemoteEntry?,
                             caseOnly: Bool, session: BrowserSession) async -> Bool {
        // Kenara alınan dosya geri konamadıysa (bağlantı koptu) klasörde kaldığı ad: uyarı onu söyler.
        var stranded: String?
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            var setAside: String?
            if let existing {
                let folder = RemotePath.parent(existing.path)
                if let backup = backup(forItem: existing.name, isDirectory: false, in: folder, on: remote) {
                    try await client.move(remote, from: existing.path, to: backup.path(forFileNamed: existing.name, on: remote),
                                          isDirectory: false)
                    await pruneVersions(of: existing.name, in: folder, on: remote)
                } else {
                    // Yerine yazılan dosya taşıma başarılı olana kadar silinmez: taşıma başarısız olursa (bağlantı koptu,
                    // izin, kota) eski dosya da gitmiş olurdu. Önce geçici bir ada alınır, sonunda silinir ya da geri konur.
                    // Kısa, kendi başına bir ad: dosyanın adına eklenseydi uzun adlarda ad sınırını aşabilirdi.
                    let aside = RemotePath.join(folder, ".descarcator-replaced-" + UUID().uuidString.prefix(8).lowercased())
                    try await client.move(remote, from: existing.path, to: aside, isDirectory: false)
                    setAside = aside
                }
            }
            do {
                if caseOnly {
                    try await client.changeCase(remote, from: entry.path, to: destination, isDirectory: entry.isDirectory)
                } else {
                    let keepsCase = await localFolderKeepsCase(on: remote, folder: RemotePath.parent(destination))
                    try await client.move(remote, from: entry.path, to: destination, isDirectory: entry.isDirectory, folderKeepsCase: keepsCase)
                }
            } catch {
                if let setAside, let existing {
                    do {
                        try await client.move(remote, from: setAside, to: existing.path, isDirectory: false)
                    } catch {
                        stranded = String(setAside.dropFirst(RemotePath.parent(setAside).count).drop { $0 == "/" })
                        appLog.warning(.app, "A server file set aside for a replace could not be put back; it stays in its folder as \(stranded ?? "")")
                    }
                }
                throw error
            }
            if let setAside {
                do {
                    try await client.deleteFile(remote, path: setAside)
                } catch {
                    appLog.warning(.app, "A replaced server file that was set aside could not be removed afterwards; it stays next to the new one")
                }
            }
            touchSession(remote.name)
            retargetEditingSessions(on: remote.name, from: entry.path, to: destination)
            // Aynı klasörü gösteren öbür pencereler de yeniden listelenir (madde 160).
            await reloadAfterChange(in: session, remote: remote.name, folders: [RemotePath.parent(entry.path)])
            session.selection = [RemotePath.normalized(destination)]
            return true
        } catch {
            var item = AlertItem(error: error, settings: settings)
            if let stranded {
                let pane = item.settingsPane
                item = AlertItem(title: item.title, message: item.message + "\n" + settings.t(.errorReplacedFileSetAside, stranded))
                item.settingsPane = pane
            }
            showAlert(item, in: session)
            await reloadAfterChange(in: session, remote: remote.name, folders: [RemotePath.parent(entry.path)])
            return false
        }
    }

    /// Taşınan ya da adı değişen dosyanın (ya da klasörün içindekilerin) düzenleme oturumları yeni yolu kullanır.
    func retargetEditingSessions(on remote: String, from old: String, to new: String) {
        let old = RemotePath.normalized(old)
        let new = RemotePath.normalized(new)
        for index in editingSessions.indices where editingSessions[index].remote.name == remote {
            let path = editingSessions[index].path
            if path == old {
                editingSessions[index].path = new
            } else if path.hasPrefix(old + "/") {
                editingSessions[index].path = new + path.dropFirst(old.count)
            }
        }
    }

    // MARK: Boş dosya (madde 43)

    /// Geçerli klasörde boş bir dosya oluşturur. Aynı adlı öğe varsa oluşturulmaz (üzerine yazılmaz).
    func makeFile(named name: String, in session: BrowserSession? = nil) async {
        let session = session ?? mainBrowser
        guard let state = session.browser else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = UniqueName.remoteNameProblem(clean) {
            showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.engineError(problem)), in: session)
            return
        }
        let path = RemotePath.join(state.path, clean)
        let (failure, long) = await withBrowserActivity(.creating, item: clean, in: session) { _ -> Error? in
            do {
                guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
                // Ayrımsız sunucuda harf çeşidi de alınmıştır (madde 149); hata sunucudaki adı söyler.
                if let taken = state.entries.first(where: { $0.name == clean })
                    ?? RemoteNameIndex(state.entries, ignoringCase: uploadNamesIgnoreCase(on: state.remote)).entry(named: clean) {
                    throw RemoteFileError.exists(taken.name)
                }
                try await client.createEmptyFile(state.remote, path: path,
                                                 staging: supportDirectory.appendingPathComponent("staging", isDirectory: true),
                                                 folderKeepsCase: await localFolderKeepsCase(on: state.remote, folder: state.path))
                touchSession(state.remote.name)
                await reloadAfterChange(in: session, remote: state.remote.name, folders: [state.path])
                if session.browser?.remote.name == state.remote.name { session.selection = [path] }
                return nil
            } catch {
                return error
            }
        }
        reportBrowserJob(failure == nil ? settings.t(.notifyCreatedRemote, OpenSafety.visibleName(clean)) : nil,
                         systemImage: "doc.badge.plus", toast: false, long: long, remote: state.remote.name, in: session)
        if let failure { showAlert(AlertItem(error: failure, settings: settings), in: session) }
    }

    // MARK: Hızlı Bakış (madde 35)

    /// Hızlı Bakış önbelleği (`<destek>/quicklook`, 0700).
    var quickLookDirectory: URL { supportDirectory.appendingPathComponent("quicklook", isDirectory: true) }

    /// Dosyayı boyut sınırıyla uygulamanın önbelleğine indirir (karantinayla) ve Hızlı Bakış'ta gösterir. Boyutu
    /// bilinmeyen dosyalar da sınırı aşamaz (rclone `MaxTransfer`).
    /// Panel tektir (madde 89): önizleme isteyen oturumundur; başka pencerelerin ve (tarayıcı penceresinden istenince) aktarım
    /// listesinin önizlemesi biter (madde 37).
    func quickLook(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote, !entry.isDirectory else { return }
        for other in browserSessions where other !== session { endQuickLook(in: other) }
        if !session.isMain { endTransferQuickLook() }
        endQuickLook(in: session)
        if let size = entry.size, size > quickLookLimit {
            showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.engineError(RemoteFileError.tooLarge(quickLookLimit))),
                      in: session)
            return
        }
        session.quickLookLoading = entry.id
        let limit = quickLookLimit
        let folder = quickLookDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        session.quickLookFolder = folder
        session.quickLookTask = Task {
            do {
                let fetch = quickLookFetch
                let client = fetch == nil ? await rclone.client : nil
                if fetch == nil, client == nil { throw EngineError.notFound(.rclone) }
                try PrivateFiles.directory(quickLookDirectory)
                try PrivateFiles.directory(folder)
                let file = folder.appendingPathComponent(UniqueName.sanitized(entry.name))
                if let fetch {
                    try await fetch(entry, file)
                } else if let client {
                    try await client.download(remote, path: entry.path, to: file, maxBytes: limit)
                }
                try Task.checkCancellation()
                DownloadQuarantine.apply(to: file, agent: "Descarcator", origin: nil)
                touchSession(remote.name)
                guard session.quickLookFolder == folder else { throw CancellationError() }
                session.quickLookLoading = nil
                session.quickLookURL = file
            } catch {
                try? FileManager.default.removeItem(at: folder)
                guard !(error is CancellationError), session.quickLookFolder == folder else { return }
                session.quickLookFolder = nil
                session.quickLookLoading = nil
                showAlert(AlertItem(error: error, settings: settings), in: session)
            }
        }
    }

    /// Hızlı Bakış kapandı (ya da iptal edildi): süren indirme durur, önbellek silinir.
    func endQuickLook(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        session.quickLookTask?.cancel()
        session.quickLookTask = nil
        if session.quickLookLoading != nil { session.quickLookLoading = nil }
        if session.quickLookURL != nil { session.quickLookURL = nil }
        if let folder = session.quickLookFolder { try? FileManager.default.removeItem(at: folder) }
        session.quickLookFolder = nil
    }

    /// Panel kapandı: gösterilen dosyanın önbellek klasörü silinir (bu arada başlayan başka bir Hızlı Bakış'a dokunulmaz).
    func quickLookClosed(_ file: URL, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == quickLookDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
        if session.quickLookFolder == folder { session.quickLookFolder = nil }
    }

    // MARK: Adres (madde 42)

    /// Öğenin adresini (`sftp://…`, `https://…`; parola olmadan) panoya kopyalar.
    func copyAddress(_ entry: RemoteEntry, in session: BrowserSession? = nil) async {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote else { return }
        do {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            guard let url = try await client.address(of: entry.path, on: remote) else {
                showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.t(.errorNoAddress)), in: session)
                return
            }
            copyText(url.absoluteString)
            showToast(settings.t(.toastAddressCopied), systemImage: "doc.on.clipboard", in: session)
        } catch {
            showAlert(AlertItem(error: error, settings: settings), in: session)
        }
    }

    /// Öğenin rclone yolunu ("ad:yol") panoya kopyalar.
    func copyRclonePath(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        guard let remote = (session ?? mainBrowser).browser?.remote else { return }
        copyText(RemoteAddress.rclonePath(of: entry.path, on: remote))
        showToast(settings.t(.toastAddressCopied), systemImage: "doc.on.clipboard", in: session)
    }

    // MARK: Taşıma

    func requestMove(_ entries: [RemoteEntry], in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let state = session.browser, !entries.isEmpty else { return }
        session.moveRequest = MoveRequest(remote: state.remote, entries: entries, startPath: state.path)
    }

    /// Hedef seçiminde gösterilecek klasörler.
    func folders(in path: String, for request: MoveRequest) async throws -> [RemoteEntry] {
        if let preview = request.preview { return preview }
        return try await remoteFolders(in: path, on: request.remote)
    }

    /// Öğe bu klasöre taşınabilir: zaten orada değil ve klasör kendisinin içinde değil.
    static func canMove(_ entry: RemoteEntry, to folder: String) -> Bool {
        let folder = RemotePath.normalized(folder)
        let path = RemotePath.normalized(entry.path)
        return RemotePath.parent(path) != folder && folder != path && !folder.hasPrefix(path + "/")
    }

    /// Öğeleri klasöre taşır. Hedefte aynı adlı öğe varsa o öğe taşınmaz (üzerine yazılmaz), hatası gösterilir.
    /// - Parameter session: Taşıyan tarayıcı (bildirim balonu orada, madde 159); verilmezse sayfası bu isteği gösteren tarayıcı.
    /// - Returns: Taşınamayan öğelerin hataları.
    @discardableResult
    func move(_ request: MoveRequest, to folder: String, in session: BrowserSession? = nil) async -> [String] {
        let acting = session ?? browserSessions.first { $0.moveRequest?.id == request.id }
        var failures: [String] = []
        var moved = 0
        guard let client = await rclone.client else { return [settings.t(.errorEngineUnreachable)] }
        let movable = request.entries.filter { Self.canMove($0, to: folder) }
        // Madde 534: iş sürerken taşıyan tarayıcının ilerleme kartında görünür.
        let (_, long) = await withBrowserActivity(.moving, total: movable.count, in: acting ?? mainBrowser) { activity in
            for entry in movable {
                activity.item = entry.name
                let destination = RemotePath.join(folder, entry.name)
                do {
                    try await client.move(request.remote, from: entry.path, to: destination, isDirectory: entry.isDirectory,
                                          folderKeepsCase: await localFolderKeepsCase(on: request.remote, folder: folder))
                    retargetEditingSessions(on: request.remote.name, from: entry.path, to: destination)
                    moved += 1
                } catch {
                    failures.append(OpenSafety.visibleName(entry.name) + ": " + settings.engineError(error))
                }
                activity.done += 1
            }
            touchSession(request.remote.name)
            // Bu bağlantıyı gösteren her tarayıcı (madde 37) yeniden listelenir.
            for session in browserSessions where session.browser?.remote.name == request.remote.name {
                session.selection = []
                await reloadBrowser(in: session)
            }
        }
        if moved > 0 || !failures.isEmpty {
            reportBrowserJob(moved > 0 ? settings.t(.toastMoved, moved) : nil, systemImage: "folder", long: long,
                             remote: request.remote.name, in: acting ?? mainBrowser)
        }
        return failures
    }

    // MARK: Çoğaltma

    /// Öğelerin kopyasını aynı klasörde "ad kopya.uzantı" adıyla oluşturur (sunucuda kopyalayabilen arka uçlarda sunucuda).
    func duplicate(_ entries: [RemoteEntry], in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let state = session.browser, !entries.isEmpty else { return }
        Task {
            guard let client = await rclone.client else { return }
            // Alınmış adlar klasöre göre (alt klasörlerde aramanın sonuçları başka klasörlerde olabilir).
            var taken = Dictionary(grouping: session.listedEntries, by: { RemotePath.parent($0.path) }).mapValues { Set($0.map(\.name)) }
            var failures: [String] = []
            var copies: [String] = []
            // Madde 534: iş sürerken tarayıcının ilerleme kartında görünür.
            let (_, long) = await withBrowserActivity(.duplicating, total: entries.count, in: session) { activity in
                for entry in entries {
                    activity.item = entry.name
                    let parent = RemotePath.parent(entry.path)
                    let name = UniqueName.copyName(of: entry.name, word: settings.t(.copyWord), taken: taken[parent] ?? [])
                    taken[parent, default: []].insert(name)
                    let destination = RemotePath.join(parent, name)
                    do {
                        try await client.copy(state.remote, from: entry.path, to: destination, isDirectory: entry.isDirectory,
                                              folderKeepsCase: await localFolderKeepsCase(on: state.remote, folder: parent))
                        copies.append(destination)
                    } catch {
                        failures.append(OpenSafety.visibleName(entry.name) + ": " + settings.engineError(error))
                    }
                    activity.done += 1
                }
                touchSession(state.remote.name)
                await reloadAfterChange(in: session, remote: state.remote.name, folders: entries.map { RemotePath.parent($0.path) })
            }
            reportBrowserJob(copies.isEmpty ? nil : settings.t(.toastDuplicated, copies.count), systemImage: "plus.square.on.square",
                             long: long, remote: state.remote.name, in: session)
            if session.browser?.remote.name == state.remote.name { session.selection = Set(copies) }
            if !failures.isEmpty {
                showAlert(AlertItem(title: settings.t(.errorTitle), message: failures.joined(separator: "\n")), in: session)
            }
        }
    }

    // MARK: Finder'a sürükleme (dosya sözleri)

    /// Finder'a bırakılan öğe: Finder'ın verdiği klasöre normal bir aktarım olarak indirilir (aynı adlı öğe varsa yeni ad,
    /// bitince karantina).
    func downloadPromised(_ entry: RemoteEntry, from remote: RemoteConnection, to destination: URL) {
        let directory = destination.deletingLastPathComponent()
        let (spec, target) = RcloneSpec.download(entry, from: remote, to: directory, name: destination.lastPathComponent)
        insertRecord(TransferRecord(
            id: TransferID(engine: .rclone, native: UUID().uuidString), name: target.lastPathComponent, status: .queued,
            direction: .download, source: remote.fs + entry.path, directory: directory.path, localPath: target.path,
            totalBytes: entry.size, sawIncomplete: true, rclone: spec
        ))
        Task { await refresh() }
    }

    // MARK: Klasör aktarımlarının dosyaları

    /// Ayrıntılarda gösterilen tek rclone klasör aktarımı.
    var singleSelectedRcloneFolder: TransferID? {
        guard isInspectorVisible, selection.count == 1, let id = selection.first, id.engine == .rclone else { return nil }
        return transfer(id) != nil ? id : nil
    }
}
