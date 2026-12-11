// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation
import UniformTypeIdentifiers

/// Aynı adlı öğe varken aktarımın ne yapacağı (madde 39).
enum SameNameChoice: String, CaseIterable, Identifiable {
    /// İkisini de tut: gelen öğe Finder'daki gibi yeni adla ("ad 2") kaydedilir (önceki varsayılan).
    case keepBoth
    /// Aynı adlı öğeler aktarılmaz.
    case skip
    /// Klasörlerde yalnızca eksik dosyalar aktarılır, var olan dosyalara dokunulmaz (rclone `IgnoreExisting`).
    case resume
    /// Yerine koyar, yalnızca açık onaydan sonra: yerel öğe önce Çöp Sepeti'ne taşınır; uzak öğenin önceki sürümü saklanır.
    case replace

    var id: String { rawValue }

    /// Ayarlar'da sayfanın önceden seçili seçimi olabilenler (madde 110): yerine koyma hiçbir zaman önceden seçilmez.
    static let defaultChoices: [SameNameChoice] = [.keepBoth, .skip, .resume]

    /// Kısa adı (Ayarlar ve öğe başına seçim, madde 110).
    var shortTitle: LKey {
        switch self {
        case .keepBoth: .sameNameShortKeepBoth
        case .skip: .sameNameShortSkip
        case .resume: .sameNameShortResume
        case .replace: .sameNameShortReplace
        }
    }
}

/// Aynı adlı öğeler için verilen seçim: hepsine bir seçim ya da ada göre öğe başına (madde 110). Sorulmayan (çakışmayan)
/// öğelerde seçim kullanılmaz.
struct SameNameChoices: Equatable {
    var all: SameNameChoice
    var perItem: [String: SameNameChoice] = [:]

    func choice(for name: String) -> SameNameChoice { perItem[name] ?? all }

    /// Bir öğe bile yerine konacaksa ayrıca onay gerekir.
    var replaces: Bool { all == .replace || perItem.values.contains(.replace) }
}

/// Aynı adlı öğeler için seçim sayfası.
struct SameNameRequest: Identifiable {
    enum Direction: Equatable {
        case download
        case upload
        /// Madde 104: bir eşitleme yedeğinin sürümü Mac'teki bir klasöre geri yükleniyor (`restore`).
        case restore
    }

    let id = UUID()
    let direction: Direction
    let remote: RemoteConnection
    /// İndirmede uzak öğeler.
    var entries: [RemoteEntry] = []
    /// İndirme klasörü.
    var directory: URL?
    /// İndirme klasörü kurallarının (madde 71) başka klasöre gönderdiği dosyalar: uzak yol → klasör.
    var ruleFolders: [String: URL] = [:]
    var openWhenDone = false
    /// Yüklemede yerel öğeler, uzak klasör ve oradaki öğeler.
    var items: [URL] = []
    var folder = ""
    var existing: [RemoteEntry] = []
    /// Aynı adlı öğeler.
    let conflicts: [String]
    /// Aynı adlı öğelerden biri iki tarafta da klasör: "Sürdür" anlamlıdır.
    let foldersConflict: Bool
    /// İki tarafta da klasör olan aynı adlı öğeler (madde 110: öğe başına seçimde "Sürdür" yalnızca bunlarda sunulur).
    var folderConflicts: Set<String> = []
    /// Yüklemede adı sunucudakinden yalnızca büyük küçük harfle ayrılan öğeler: yüklenen ad → sunucudaki ad (madde 136;
    /// sayfa ikisini de gösterir).
    var serverNames: [String: String] = [:]
    /// Yüklemede sunucudaki adlar büyük küçük harf ayrımsız karşılaştırıldı (madde 136): seçim de aynı kuralla uygulanır.
    var ignoresCase = true
    /// Madde 103: Yükle… penceresinde bu yükleme için seçilen sembolik bağ seçeneği (klasörlere uygulanır); nil: ayar.
    var symlinks: SymlinkMode?
    /// Madde 104: geri yüklenen yedek sürümü.
    var restore: BackupRestore?
}

/// İndirme ve yüklemelerde aynı adlı öğeler (madde 39), "Şuraya İndir…", "Farklı İndir…" ve "İndirince aç" (madde 38).
extension AppModel {
    /// Yerel ad kullanılıyor (kırık sembolik bağlantılar da).
    static func localItemExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func isLocalDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Bağın gösterdiği klasör (bağ izlenir; bağ değilse ya da klasöre gitmiyorsa false).
    static func isLinkedDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    // MARK: İndirme

    /// Uzak öğeleri indirme klasörüne (ya da seçilen klasöre) indirir. Aynı adlı öğe varsa ne yapılacağı sorulur. Klasör
    /// verilmezse indirme klasörü kuralları (madde 71) dosyaları adlarına göre kendi klasörlerine gönderir; klasörler
    /// varsayılan klasöre iner.
    func download(_ entries: [RemoteEntry], to directory: URL? = nil, openWhenDone: Bool = false, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote, !entries.isEmpty else { return }
        let rules = directory == nil ? settings.activeFolderRules : []
        let directory = directory ?? settings.downloadDirectory
        var ruleFolders: [String: URL] = [:]
        for entry in entries where !entry.isDirectory {
            if let rule = DownloadFolderRules.firstMatch(for: entry.name, in: rules) { ruleFolders[entry.path] = rule.targetURL(at: clock()) }
        }
        let folder = { (entry: RemoteEntry) in ruleFolders[entry.path] ?? directory }
        // FAT32 (madde 82): boyutu bilinen ve 4 GiB'tan büyük dosyalar eklenmez ve söylenir (yazma hatası yarıda gelmesin).
        let tooLarge = Set(entries.filter { !$0.isDirectory && destinationFileSystem(of: folder($0)).exceedsFileSize($0.size) }.map(\.path))
        announceTooLargeForDisk(entries.filter { tooLarge.contains($0.path) }.map(\.name))
        let entries = entries.filter { !tooLarge.contains($0.path) }
        guard !entries.isEmpty else { return }
        // Diski takılı olmayan klasör oluşturulmaz (madde 67): aktarım sırası gelince diski bekler.
        for target in Set([directory] + Array(ruleFolders.values)) where !isOnMissingDisk(target) {
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }
        let conflicting = entries.filter { Self.localItemExists(folder($0).appendingPathComponent(localDownloadName($0.name, in: folder($0)))) }
        guard !conflicting.isEmpty else {
            startDownloads(entries, from: remote, to: directory, ruleFolders: ruleFolders, choices: SameNameChoices(all: .keepBoth),
                           openWhenDone: openWhenDone, session: session)
            return
        }
        let folders = conflicting.filter { $0.isDirectory && Self.isLocalDirectory(folder($0).appendingPathComponent(localDownloadName($0.name, in: folder($0)))) }
        session.sameNameRequest = SameNameRequest(
            direction: .download, remote: remote, entries: entries, directory: directory, ruleFolders: ruleFolders, openWhenDone: openWhenDone,
            conflicts: conflicting.map(\.name), foldersConflict: !folders.isEmpty, folderConflicts: Set(folders.map(\.name)))
    }

    /// Sunucudaki öğenin klasördeki adı: "/" ve ":" kullanılmaz; FAT ve exFAT diskinde (madde 82) Windows'un okuyamayacağı
    /// karakterler de "_" olur.
    func localDownloadName(_ name: String, in folder: URL) -> String {
        let base = UniqueName.sanitized(name)
        return destinationFileSystem(of: folder).restrictsNames ? PortableName.sanitized(base) : base
    }

    /// Seçimi uygular. Yerine koyma yalnızca kullanıcı ayrıca onayladıktan sonra yapılır (`replaceConfirmed`).
    /// - Parameter perItem: Öğe başına seçimler (madde 110; ada göre); verilmeyen adlara `choice` uygulanır. Bir öğe bile
    ///   yerine konacaksa onay gerekir.
    func resolveSameName(_ request: SameNameRequest, choice: SameNameChoice, perItem: [String: SameNameChoice] = [:],
                         replaceConfirmed: Bool = false) {
        // Sayfa onu soran oturumdadır (madde 37); bildirim balonu da orada gösterilir (madde 159).
        let asking = browserSessions.first { $0.sameNameRequest?.id == request.id }
        // Madde 487: kayıtlar eklendikten sonra; yüklemesi başlamayan kestirme kopyaları hemen silinir.
        defer { if request.direction == .upload { sheetReleasedShortcutFiles(request.items) } }
        for session in browserSessions where session.sameNameRequest?.id == request.id { session.sameNameRequest = nil }
        if syncBackupsRequest?.sameName?.id == request.id { syncBackupsRequest?.sameName = nil }
        let choices = SameNameChoices(all: choice, perItem: perItem)
        guard !choices.replaces || replaceConfirmed else { return }
        switch request.direction {
        case .restore:
            guard let restore = request.restore else { return }
            let chosen = choices.choice(for: request.conflicts.first ?? "")
            Task { await restoreSyncBackup(restore, choice: chosen) }
        case .download:
            guard let directory = request.directory else { return }
            startDownloads(request.entries, from: request.remote, to: directory, ruleFolders: request.ruleFolders, choices: choices,
                           openWhenDone: request.openWhenDone, session: asking)
        case .upload:
            startUploads(request.items, to: request.remote, folder: request.folder, existing: request.existing, choices: choices,
                         ignoringCase: request.ignoresCase, symlinks: request.symlinks, session: asking)
        }
    }

    private func startDownloads(_ entries: [RemoteEntry], from remote: RemoteConnection, to defaultDirectory: URL,
                                ruleFolders: [String: URL] = [:], choices: SameNameChoices, openWhenDone: Bool, session: BrowserSession?) {
        // Madde 535: bu seçimin indirmeleri bir öbektir (bitişleri tek bildirim).
        currentTransferBatch = UUID()
        defer { currentTransferBatch = nil }
        // Her klasörde verilen adlar (kurallar dosyaları başka klasörlere gönderebilir).
        var reservedNames: [String: Set<String>] = [:]
        var added = 0
        var skipped = 0
        var trashFailures = 0
        // Yerine koymanın Çöp Sepeti'ne taşıdıkları (madde 454: balonun Geri Al düğmesi onları "ad 2" olarak geri koyar).
        var replaced: [TrashedItem] = []
        var diskRenamed: [NameCheckOutcome.Renamed] = []
        for entry in entries {
            let directory = ruleFolders[entry.path] ?? defaultDirectory
            // Bitmemiş sunucu indirmelerinin adları da alınmıştır: rclone bitene kadar "<ad>.<8 onaltılık>.partial" yazar,
            // son ad diskte görünmez; aynı ada ikinci bir indirme ilkinin üzerine sessizce yazardı.
            if reservedNames[directory.path] == nil { reservedNames[directory.path] = unfinishedDownloadNames(in: directory) }
            let reserved = reservedNames[directory.path] ?? []
            let localName = localDownloadName(entry.name, in: directory)
            let existing = directory.appendingPathComponent(localName)
            let choice = choices.choice(for: entry.name)
            var spec: RcloneSpec
            var target: URL
            if !Self.localItemExists(existing) || choice == .keepBoth {
                (spec, target) = RcloneSpec.download(entry, from: remote, to: directory, excluding: reserved, name: localName)
            } else if choice == .resume, entry.isDirectory, Self.isLocalDirectory(existing) {
                target = existing
                spec = RcloneSpec.into(existing, entry: entry, from: remote)
                spec.onlyMissing = true
            } else if choice == .replace {
                do {
                    replaced += try trashRecording(existing)
                } catch {
                    trashFailures += 1
                    continue
                }
                target = existing
                spec = RcloneSpec.into(existing, entry: entry, from: remote)
            } else {
                skipped += 1
                continue
            }
            reservedNames[directory.path, default: []].insert(target.lastPathComponent)
            if localName != UniqueName.sanitized(entry.name) { diskRenamed.append(.init(old: entry.name, new: target.lastPathComponent, forDisk: true)) }
            let id = insertServerDownload(entry, from: remote, directory: directory, target: target, spec: spec, openWhenDone: openWhenDone)
            if ruleFolders[entry.path] != nil, let rule = DownloadFolderRules.firstMatch(for: entry.name, in: settings.activeFolderRules) {
                logFolderRuleApplied(id, rule)
            }
            added += 1
        }
        reportStarted(added: added, skipped: skipped, trashFailures: trashFailures, upload: false, putBack: replaced, session: session)
        announceDiskRenamed(diskRenamed)
    }

    /// Sunucu indirmesinin kaydı (`RcloneSpec.download` ya da `into` ile kurulan iş). Madde 111'in çoğaltması da bu yoldan
    /// duraklatılmış ekler.
    @discardableResult
    func insertServerDownload(_ entry: RemoteEntry, from remote: RemoteConnection, directory: URL, target: URL, spec: RcloneSpec,
                              status: TransferStatus = .queued, openWhenDone: Bool = false, labels: [String] = []) -> TransferID {
        let id = TransferID(engine: .rclone, native: UUID().uuidString)
        insertRecord(TransferRecord(
            id: id, name: entry.name, status: status,
            direction: .download, source: remote.fs + entry.path, directory: directory.path, localPath: target.path,
            totalBytes: entry.isDirectory ? nil : entry.size, sawIncomplete: true, rclone: spec, openWhenDone: openWhenDone, labels: labels
        ))
        return id
    }

    /// "Farklı İndir…": tek öğe tam bu yola indirilir. Kayıt panelinde "Değiştir" onaylandıysa var olan öğe önce Çöp
    /// Sepeti'ne taşınır (hiçbir şey kalıcı olarak silinmez).
    func download(_ entry: RemoteEntry, as target: URL, openWhenDone: Bool, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote else { return }
        let directory = target.deletingLastPathComponent()
        var replaced: [TrashedItem] = []
        if Self.localItemExists(target) {
            do {
                replaced = try trashRecording(target)
            } catch {
                showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.t(.toastTrashFailed, 1)), in: session)
                return
            }
        }
        insertRecord(TransferRecord(
            id: TransferID(engine: .rclone, native: UUID().uuidString), name: target.lastPathComponent, status: .queued,
            direction: .download, source: remote.fs + entry.path, directory: directory.path, localPath: target.path,
            totalBytes: entry.isDirectory ? nil : entry.size, sawIncomplete: true, rclone: RcloneSpec.into(target, entry: entry, from: remote),
            openWhenDone: openWhenDone
        ))
        reportStarted(added: 1, skipped: 0, trashFailures: 0, upload: false, putBack: replaced, session: session)
    }

    /// İndirme bitti ve karantinaya alındı: dosya varsayılan uygulamasıyla, klasör Finder'da açılır. Kod çalıştırabilen
    /// ya da adı uzantısını gizleyen öğeler açılmaz, Finder'da gösterilir. Bildirimdeki Aç (madde 68) da bu yoldan geçer.
    /// Kod çalıştırabilen öğede Gatekeeper değerlendirmeleri kapalıysa (madde 446) kısa bildirim bunu da söyler; durum
    /// yalnızca böyle bir öğe için okunur, zararsız türler hemen açılır.
    /// - Returns: Öğe açıldı (false: yok ya da riskli; riskliyse kısa bildirim söyler).
    @discardableResult
    func openAfterDownload(_ path: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: path.path) else { return false }
        let executable = OpenSafety.executableKind(of: path) != nil
        if executable || OpenSafety.hasDeceptiveCharacters(path.lastPathComponent) {
            let name = OpenSafety.visibleName(path.lastPathComponent)
            let gatekeeperOff = executable ? await refreshGatekeeperStatus() == .disabled : false
            showToast(settings.t(gatekeeperOff ? .openAfterRiskyGatekeeperOff : .openAfterRisky, name),
                      systemImage: "exclamationmark.shield", reveal: path)
            return false
        }
        openDownloaded(path)
        return true
    }

    /// "Bitince Finder'da göster" (madde 127): karantinaya alınmış öğe Finder'da seçilir (açılmaz); yoksa hiçbir şey olmaz.
    func revealAfterDownload(_ path: URL) {
        guard FileManager.default.fileExists(atPath: path.path) else { return }
        revealInFinder(path)
    }

    // MARK: Yükleme

    /// Yerel öğeleri tarayıcıdaki klasöre yükler. Uzak klasörde aynı adlı öğe varsa ne yapılacağı sorulur. Sunucu büyük küçük
    /// harfi ayırmıyorsa (ya da bu bilinmiyorsa) adı yalnızca harfleriyle ayrılan öğe de aynı adlıdır (madde 136): rclone
    /// "Rapor.pdf"i yüklerken sunucudaki "rapor.pdf"nin içeriğini değiştirir, "klasor" sunucudaki "Klasor"a yazılır.
    /// rclone ayrımlı dese de böyle adlar önce sunucuya sorulur (madde 148, `uploadNamesIgnoreCase(on:folder:probing:)`).
    /// Her tarayıcı penceresi kendi klasörüne yükler ve sorusunu kendisi gösterir (madde 37).
    /// - Parameter target: Açık klasörden başka bir klasör ve onun listesi (madde 131: yol çubuğuna bırakılanlar); nil:
    ///   tarayıcının açık klasörü.
    /// - Parameter symlinks: Madde 103: Yükle… penceresinde bu yükleme için seçilen sembolik bağ seçeneği (klasörlere);
    ///   nil: Ayarlar'daki seçenek.
    /// - Returns: Sunucuya sorulan adların görevi (madde 148); başka uygulamalardan gelen yüklemeler (madde 97) onu bekler.
    @discardableResult
    func requestUpload(_ urls: [URL], in session: BrowserSession? = nil, into target: RemoteBrowserState? = nil,
                       symlinks: SymlinkMode? = nil) -> Task<Void, Never>? {
        let session = session ?? mainBrowser
        guard let state = target ?? session.browser else { return nil }
        let items = urls.filter(\.isFileURL)
        // Kişisel veri klasörlerindeki öğeleri rclone'un kum havuzu okumaz (madde 1): yükleme yarıda kalmasın, baştan söylenir.
        // Çok adlı bir dosya korunan yerlerin taranmasını gerektirir: o denetim arka planda biter, yükleme sonra sürer
        // (madde 442). Öteki öğelerin denetimi yalnızca yollara bakar ve hemen biter.
        guard isSandboxed(.rclone), items.contains(where: { PersonalDataLinks.needsIdentityCheck(atPath: $0.path) }) else {
            let protected = isSandboxed(.rclone)
                ? Self.protectedUploads(items, links: personalDataLinks(), home: sandboxHome, sandbox: activeSandboxes[.rclone]) : []
            return continueUpload(items, protected: protected, into: state, in: session, symlinks: symlinks)
        }
        return Task {
            let protected = await protectedUploads(items)
            // Hedef seçildiği klasördür; pencere bu arada kapandıysa söylenecekler ana pencerede söylenir.
            await continueUpload(items, protected: protected, into: state, in: session.isClosed ? mainBrowser : session,
                                 symlinks: symlinks)?.value
        }
    }

    /// Korunan öğeler çıkarılır ve söylenir; geri kalanlar aynı adlı öğeler sorularak yüklenir.
    /// - Returns: Sunucuya sorulan adların görevi (madde 148); yoksa nil.
    @discardableResult
    private func continueUpload(_ checked: [URL], protected: [(item: URL, folder: String)], into state: RemoteBrowserState,
                                in session: BrowserSession, symlinks: SymlinkMode?) -> Task<Void, Never>? {
        var items = checked
        if let first = protected.first {
            items.removeAll { item in protected.contains { $0.item == item } }
            showAlert(AlertItem(title: settings.t(.uploadProtectedTitle),
                                message: settings.t(.uploadProtectedMessage, OpenSafety.visibleName(first.item.lastPathComponent),
                                                    OpenSafety.visibleName(first.folder))), in: session)
        }
        guard !items.isEmpty else { return nil }
        // rclone `‛` (U+201B) içeren yerel adı bulamaz (2026-11-07, `RcloneQuoteName`): böyle bir öğe, ya da içinde böyle bir
        // öğe olan klasör, yüklemeye başlamadan reddedilir ve adı söylenir. Klasörler ana iş parçacığının dışında yürünür.
        // "Bağları izle" ile bağlı klasörlerin içi de yürünür (rclone `copy_links` onları bağın yolunda gönderir).
        let follow = symlinks == .follow
        guard items.contains(where: { Self.isLocalDirectory($0) || (follow && Self.isLinkedDirectory($0)) }) else {
            return continueUploadNames(refusingQuoted(items, found: items.map { RcloneQuoteName.firstPath(in: $0) }, in: session),
                                       into: state, in: session, symlinks: symlinks)
        }
        let walked = items
        return Task {
            let found = await Task.detached { walked.map { RcloneQuoteName.firstPath(in: $0, followLinks: follow) } }.value
            let session = session.isClosed ? mainBrowser : session
            await continueUploadNames(refusingQuoted(walked, found: found, in: session), into: state, in: session,
                                      symlinks: symlinks)?.value
        }
    }

    /// `‛` içeren öğeleri çıkarır ve ilkini adıyla söyler. - Parameter found: Her öğe için `RcloneQuoteName.firstPath`.
    private func refusingQuoted(_ items: [URL], found: [String?], in session: BrowserSession) -> [URL] {
        guard let first = found.compactMap({ $0 }).first else { return items }
        showAlert(AlertItem(title: settings.t(.uploadQuoteNameTitle),
                            message: settings.t(.uploadQuoteNameMessage, OpenSafety.visibleName(first))), in: session)
        appLog.info(.engine, "rclone: an upload whose name contains rclone's quote character was refused")
        return zip(items, found).filter { $0.1 == nil }.map(\.0)
    }

    /// Aynı adlı öğeleri sorar ya da yüklemeyi başlatır (madde 148'in sunucu sorusuyla).
    @discardableResult
    private func continueUploadNames(_ items: [URL], into state: RemoteBrowserState, in session: BrowserSession,
                                     symlinks: SymlinkMode?) -> Task<Void, Never>? {
        guard !items.isEmpty else { return nil }
        let ignoresCase = uploadNamesIgnoreCase(on: state.remote)
        // Madde 148: ayrımlı denen sunucuda adı sunucudakinden yalnızca harfleriyle ayrılan öğeler önce sunucuya sorulur.
        let probes = ignoresCase ? [] : Self.caseVariantNames(items.map(\.lastPathComponent), in: state.entries)
        guard !probes.isEmpty else {
            askOrUpload(items, into: state, ignoringCase: ignoresCase, in: session, symlinks: symlinks)
            return nil
        }
        return Task {
            let ignoresCase = await uploadNamesIgnoreCase(on: state.remote, folder: state.path, probing: probes)
            // Pencere bu arada kapandıysa soru ana pencerede sorulur (yükleme kaybolmaz).
            askOrUpload(items, into: state, ignoringCase: ignoresCase, in: session.isClosed ? mainBrowser : session, symlinks: symlinks)
        }
    }

    /// Madde 103: bağları izleyen (`copy_links`) aktarımın yerel kökü: izlenen klasör yüklemesi ya da Mac'ten sunucuya çift.
    static func followedRoot(of spec: RcloneSpec, direction: TransferDirection) -> String? {
        if let run = spec.sync { return run.mode == .upload && run.symlinks == .follow ? run.localPath : nil }
        return direction == .upload && spec.isDirectory && spec.symlinks == .follow ? spec.srcFs : nil
    }

    /// Adı sunucudaki bir öğeden yalnızca büyük küçük harfle ayrılan, tam adı listede olmayan adlar (madde 148).
    static func caseVariantNames(_ names: [String], in entries: [RemoteEntry]) -> [String] {
        let exact = RemoteNameIndex(entries, ignoringCase: false)
        let folded = RemoteNameIndex(entries, ignoringCase: true)
        var seen = Set<String>()
        return names.filter { exact.entry(named: $0) == nil && folded.entry(named: $0) != nil && seen.insert($0).inserted }
    }

    /// Sunucudaki adlarla çakışan öğeleri sorar, çakışma yoksa yüklemeyi başlatır.
    private func askOrUpload(_ items: [URL], into state: RemoteBrowserState, ignoringCase ignoresCase: Bool, in session: BrowserSession,
                             symlinks: SymlinkMode?) {
        let server = RemoteNameIndex(state.entries, ignoringCase: ignoresCase)
        // Sayfa yalnızca gerçekten sunucudakiyle karşılaşacak öğeleri sorar (madde 86): bu yüklemede aynı adı taşıyan sonraki
        // öğeler ve bitmemiş bir yüklemenin adını taşıyanlar her seçimde yeni ad alır (`startUploads`), sorulmaz.
        var reserved = pendingUploadNames(on: state.remote, folder: state.path)
        let conflicting = items.filter { item in
            let key = UniqueName.caseFolded(item.lastPathComponent)
            return reserved.insert(key).inserted && server.entry(named: item.lastPathComponent) != nil
        }
        guard !conflicting.isEmpty else {
            startUploads(items, to: state.remote, folder: state.path, existing: state.entries, choices: SameNameChoices(all: .keepBoth),
                         ignoringCase: ignoresCase, symlinks: symlinks, session: session)
            return
        }
        var serverNames: [String: String] = [:]
        for item in conflicting {
            if let current = server.entry(named: item.lastPathComponent), current.name != item.lastPathComponent {
                serverNames[item.lastPathComponent] = current.name
            }
        }
        let folders = conflicting.filter { Self.isLocalDirectory($0) && server.entry(named: $0.lastPathComponent)?.isDirectory == true }
        session.sameNameRequest = SameNameRequest(
            direction: .upload, remote: state.remote, items: items, folder: state.path, existing: state.entries,
            conflicts: conflicting.map(\.lastPathComponent), foldersConflict: !folders.isEmpty,
            folderConflicts: Set(folders.map(\.lastPathComponent)), serverNames: serverNames, ignoresCase: ignoresCase,
            symlinks: symlinks)
    }

    /// Bitmemiş (sırada, yüklenen, duraklatılan, diski bekleyen ya da hata veren) yüklemelerin bu uzak klasörde hedeflediği
    /// adlar, büyük küçük harf ayrımsız anahtarlarıyla (madde 86): sürdürülünce ya da yeniden denenince aynı adı yazarlar.
    func pendingUploadNames(on remote: RemoteConnection, folder: String) -> Set<String> {
        let base = RemotePath.normalized(folder)
        var names = Set<String>()
        for record in records.values where record.direction == .upload && record.status != .completed && record.status != .stopped {
            guard let spec = record.rclone, spec.sync == nil, spec.dstFs.hasPrefix(remote.fs) else { continue }
            let path = String(spec.dstFs.dropFirst(remote.fs.count))
            if spec.isDirectory {
                if RemotePath.parent(path) == base { names.insert(UniqueName.caseFolded(RemotePath.lastComponent(path))) }
            } else if RemotePath.normalized(path) == base, let name = spec.dstRemote {
                names.insert(UniqueName.caseFolded(name))
            }
        }
        return names
    }

    /// - Parameter ignoringCase: Sunucudaki adlarla karşılaştırma büyük küçük harf ayrımsız (madde 136). Sunucudaki öğe
    ///   adı yalnızca harfleriyle ayrılarak karşılanırsa yerine koyma ve sürdürme sunucudaki adı hedefler: rclone var olan
    ///   öğeyi her arka uçta tam adıyla bulur, önceki sürümü saklar ve ad sunucudaki gibi kalır.
    private func startUploads(_ items: [URL], to remote: RemoteConnection, folder: String, existing: [RemoteEntry], choices: SameNameChoices,
                              ignoringCase: Bool, symlinks: SymlinkMode? = nil, session: BrowserSession?) {
        // Madde 535: bu bırakmanın ya da seçimin yüklemeleri bir öbektir (bitişleri tek bildirim).
        currentTransferBatch = UUID()
        defer { currentTransferBatch = nil }
        let server = RemoteNameIndex(existing, ignoringCase: ignoringCase)
        // Yeni ad ne sunucudaki adları ne bu yüklemedeki öğelerin kendi adlarını kullanır (büyük küçük harf ayrımsız).
        var taken = server.names.union(items.map(\.lastPathComponent))
        // Hedeflenen adlar (madde 86): bitmemiş yüklemelerinki ve bu yüklemede öncekilere verilenler. Aynı adı taşıyan sonraki
        // öğe, sunucudaki adlar için seçilen ne olursa olsun yeni bir adla yüklenir ("rapor 2.pdf", "Klasör 2"): hiçbir yükleme
        // bir başkasının üzerine yazmaz ya da onunla birleşmez.
        var targeted = pendingUploadNames(on: remote, folder: folder)
        var renamed: [(old: String, new: String)] = []
        var added = 0
        var skipped = 0
        for item in items {
            let isDirectory = Self.isLocalDirectory(item)
            let size = isDirectory ? nil : (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let name = item.lastPathComponent
            var spec = RcloneSpec.upload(item, isDirectory: isDirectory, to: remote, folder: folder)
            var target = name
            if targeted.contains(UniqueName.caseFolded(name)) {
                target = UniqueName.free(name, taken: taken.union(targeted), ignoringCase: true)
                spec = RcloneSpec.upload(item, isDirectory: isDirectory, to: remote, folder: folder, name: target)
                renamed.append((name, target))
            } else if let current = server.entry(named: name) {
                switch choices.choice(for: name) {
                case .keepBoth:
                    target = UniqueName.free(name, taken: taken.union(targeted), ignoringCase: true)
                    spec = RcloneSpec.upload(item, isDirectory: isDirectory, to: remote, folder: folder, name: target)
                case .skip:
                    skipped += 1
                    continue
                case .resume:
                    guard isDirectory, current.isDirectory else {
                        skipped += 1
                        continue
                    }
                    if current.name != name {
                        target = current.name
                        spec = RcloneSpec.upload(item, isDirectory: isDirectory, to: remote, folder: folder, name: target)
                    }
                    spec.onlyMissing = true
                case .replace:
                    // Bir klasör dosyanın (ya da dosya klasörün) yerine konmaz.
                    guard isDirectory == current.isDirectory else {
                        skipped += 1
                        continue
                    }
                    if current.name != name {
                        target = current.name
                        spec = RcloneSpec.upload(item, isDirectory: isDirectory, to: remote, folder: folder, name: target)
                    }
                    spec.replaces = true
                    spec.backup = backup(forItem: target, isDirectory: isDirectory, in: folder, on: remote)
                }
            }
            taken.insert(target)
            targeted.insert(UniqueName.caseFolded(target))
            // Madde 103: pencerede seçilen sembolik bağ seçeneği bu klasör yüklemesine yazılır (ilk başlatma ayarı okumaz).
            if isDirectory, let symlinks { spec.symlinks = symlinks }
            var record = TransferRecord(
                id: TransferID(engine: .rclone, native: UUID().uuidString), name: spec.dstRemote ?? RemotePath.lastComponent(spec.dstFs),
                status: .queued, direction: .upload, source: item.path, directory: item.deletingLastPathComponent().path,
                localPath: item.path, totalBytes: size, sawIncomplete: true, rclone: spec
            )
            // Madde 114: ayar açıkken başlatılan dosya ya da klasör yüklemesi doğrulanınca kaynağı Çöp Sepeti'ne taşınır;
            // klasörün ağaç izi şimdi alınır.
            if settings.trashUploadedAfterVerify, isDirectory || Self.isRegularFile(item) {
                record.trashSourceAfterUpload = true
                if isDirectory { recordUploadTree(item, for: record.id) }
            }
            insertRecord(record)
            added += 1
        }
        reportStarted(added: added, skipped: skipped, trashFailures: 0, upload: true, renamed: renamed, session: session)
    }

    // MARK: Başlarken hedefin yeniden denetimi (madde 522)

    /// Madde 522: sunucu aktarımının hedefi iş başlamadan yeniden denetlenir. Aynı ad sorusu aktarım sıraya girerken
    /// soruldu (yüklemede tarayıcının o anki listesiyle); sırada, duraklatılmış ya da hatalı beklerken hedefe başka bir
    /// istemcinin ya da uygulamanın koyduğu öğe sorusuz ve sürümü saklanmadan değişirdi. Yalnızca üzerine yazması
    /// beklenmeyen (ikisini de tut ya da sorulmadı), hiç başlamamış ya da son denemesi hiç veri taşımadan hata vermiş
    /// aktarımlarda: yerine koyma ve sürdürme kendi akışlarındadır, yarım dosyası olan aktarımın her sürdürülüşünde bakılmaz.
    nonisolated static func rechecksTarget(_ record: TransferRecord) -> Bool {
        guard let spec = record.rclone, spec.sync == nil, spec.replaces != true, spec.onlyMissing != true,
              record.completedBytes == 0 else { return false }
        let events = record.timeline ?? []
        // Klasör aktarımının ilk denemesi hedef klasörü veri gelmeden de oluşturmuş olabilir: klasör yalnızca hiç başlamamışsa
        // yeniden denetlenir (Yeniden Dene kendi klasörünü "ad 2" yapmaz).
        let started = events.contains { $0.kind == .started }
        return !started || (!spec.isDirectory && events.last?.kind == .failed)
    }

    /// İndirmenin yerel hedefi o arada alındıysa aktarım Finder'daki gibi boş bir adla kaydedilir (bitmemiş indirmelerin
    /// adları da alınmış sayılır); sunucuya hiçbir şey sorulmaz.
    func recheckDownloadTarget(_ id: TransferID, spec: inout RcloneSpec) {
        let target = spec.dstRemote.map { URL(fileURLWithPath: spec.dstFs, isDirectory: true).appendingPathComponent($0) }
            ?? URL(fileURLWithPath: spec.dstFs)
        guard Self.localItemExists(target) else { return }
        let directory = target.deletingLastPathComponent()
        let free = UniqueName.available(for: target.lastPathComponent, in: directory,
                                        excluding: unfinishedDownloadNames(in: directory, except: id))
        if spec.dstRemote != nil { spec.dstRemote = free.lastPathComponent } else { spec.dstFs = free.path }
        if records[id]?.name == target.lastPathComponent { records[id]?.name = free.lastPathComponent }
        records[id]?.rclone?.dstFs = spec.dstFs
        records[id]?.rclone?.dstRemote = spec.dstRemote
        records[id]?.localPath = free.path
        recordsDirty = true
        announceTargetTaken(old: target.lastPathComponent, new: free.lastPathComponent)
    }

    /// Yüklemenin hedefi sunucuda bir `operations/stat` ile sorulur (ilk başlatmada tek çağrı). Ad alınmışsa klasör bir kez
    /// listelenir ve yükleme boş bir adla yapılır (bitmemiş yüklemelerin adları da alınmış sayılır, büyük küçük harf
    /// ayrımsız). Soru başarısız olursa yükleme bugünkü gibi başlar (yalnızca yazılabilen klasörler listelenemez); ad
    /// alınmış ama klasör listelenemiyorsa yükleme başlamaz ve nedenini söyler (Yeniden Dene yeniden denetler).
    /// - Returns: Yükleme başlayabilir.
    func recheckUploadTarget(_ id: TransferID, spec: inout RcloneSpec, client: RcloneClient) async -> Bool {
        guard let colon = spec.dstFs.firstIndex(of: ":"), colon > spec.dstFs.startIndex else { return true }
        let remote = RemoteConnection(name: String(spec.dstFs[..<colon]), type: "")
        let base = RemotePath.normalized(String(spec.dstFs[spec.dstFs.index(after: colon)...]))
        let folder = spec.dstRemote == nil ? RemotePath.parent(base) : base
        let name = spec.dstRemote ?? RemotePath.lastComponent(base)
        guard !name.isEmpty else { return true }
        do {
            guard try await client.stat(remote, path: RemotePath.join(folder, name)) != nil else { return true }
        } catch {
            let (kind, detail) = AppLog.describe(error)
            appLog.warning(.transfer, "Could not check an upload's target before it started (\(kind)); it starts as before", detail: detail)
            return true
        }
        let names: [String]
        do {
            names = try await client.list(remote, path: folder).map(\.name)
        } catch {
            records[id]?.status = .failed
            records[id]?.errorMessage = settings.t(.errorTargetTaken, OpenSafety.visibleName(name))
            recordsDirty = true
            appLog.info(.transfer, "An upload's target name was taken after it was added and its folder could not be listed; it did not start")
            return false
        }
        // rclone'un yerel arka ucu macOS'te `operations/stat`'ta harf ayrımsız arar (madde 150): adları ayıran bir yerde
        // "Rapor.pdf" sorulunca "rapor.pdf"yi verir. Ad ancak bağlantının kuralıyla gerçekten alınmışsa değiştirilir.
        let ignoresCase = await uploadNamesIgnoreCase(on: remote, folder: folder, probing: [])
        let key = UniqueName.caseFolded(name)
        guard names.contains(where: { ignoresCase ? UniqueName.caseFolded($0) == key : $0 == name }) else { return true }
        let free = UniqueName.free(name, taken: Set(names).union(pendingUploadNames(on: remote, folder: folder)), ignoringCase: true)
        if spec.dstRemote != nil { spec.dstRemote = free } else { spec.dstFs = remote.fs + RemotePath.join(folder, free) }
        records[id]?.name = free
        records[id]?.rclone?.dstFs = spec.dstFs
        records[id]?.rclone?.dstRemote = spec.dstRemote
        recordsDirty = true
        announceTargetTaken(old: name, new: free)
        return true
    }

    private func announceTargetTaken(old: String, new: String) {
        appLog.info(.transfer, "A transfer's target name was taken after it was added; it is saved under a free name")
        showToast(settings.t(.toastTargetTakenRenamed, OpenSafety.visibleName(old), OpenSafety.visibleName(new)), systemImage: "doc.on.doc")
    }

    /// - Parameter renamed: Adını başka bir yükleme kullandığı için yeni adla yüklenen öğeler (madde 86): kullanıcı sayfada
    ///   sorulmadığı bu adı bildirimden öğrenir (satır da yeni adı gösterir).
    /// - Parameter session: İşlemi yapan tarayıcı: balon orada gösterilir (madde 159).
    private func reportStarted(added: Int, skipped: Int, trashFailures: Int, upload: Bool, renamed: [(old: String, new: String)] = [],
                               putBack: [TrashedItem] = [], session: BrowserSession?) {
        if trashFailures > 0 {
            showToast(settings.t(.toastTrashFailed, trashFailures), systemImage: "exclamationmark.triangle", in: session)
        } else if renamed.count == 1, let only = renamed.first {
            showToast(settings.t(.toastUploadRenamed, OpenSafety.visibleName(only.old), OpenSafety.visibleName(only.new)),
                      systemImage: "doc.on.doc", in: session)
        } else if renamed.count > 1 {
            showToast(settings.t(.toastUploadRenamedMany, renamed.count), systemImage: "doc.on.doc", in: session)
        } else if added > 0 {
            showToast(settings.t(upload ? .toastUploadAdded : .toastAdded, added),
                      systemImage: upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill", putBack: putBack, in: session)
        } else if skipped > 0 {
            showToast(settings.t(.toastSkipped, skipped), systemImage: "forward", in: session)
        }
        if added > 0 { Task { await refresh() } }
    }
}

/// Madde 103: Yükle… penceresinin sembolik bağ seçeneği (bu yüklemenin klasörlerine; Ayarlar'daki seçenekle başlar).
enum UploadPanel {
    /// Pencerenin ek görünümü: etiket ve seçenekler (sırası `SymlinkMode.allCases`).
    static func symlinkOption(_ settings: AppSettings) -> (view: NSView, popUp: NSPopUpButton) {
        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.addItems(withTitles: SymlinkMode.allCases.map { settings.t($0.titleKey) })
        popUp.selectItem(at: SymlinkMode.allCases.firstIndex(of: settings.uploadSymlinks) ?? 0)
        popUp.setAccessibilityIdentifier("descarcator.upload.symlinks")
        let label = NSTextField(labelWithString: settings.t(.settingsUploadSymlinks))
        popUp.setAccessibilityTitle(label.stringValue)
        let stack = NSStackView(views: [label, popUp])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        return (stack, popUp)
    }

    /// Seçilen seçenek (geçersiz seçimde Ayarlar'daki).
    static func chosen(_ popUp: NSPopUpButton, settings: AppSettings) -> SymlinkMode {
        let index = popUp.indexOfSelectedItem
        return SymlinkMode.allCases.indices.contains(index) ? SymlinkMode.allCases[index] : settings.uploadSymlinks
    }
}

/// "Şuraya İndir…" ve "Farklı İndir…" panelleri, "İndirince aç" seçeneğiyle.
enum DownloadPanels {
    private static func openOption(_ settings: AppSettings) -> NSButton {
        let button = NSButton(checkboxWithTitle: settings.t(.openAfterDownload), target: nil, action: nil)
        button.state = .off
        return button
    }

    static func chooseFolder(for entries: [RemoteEntry], model: AppModel, session: BrowserSession) {
        let settings = model.settings
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.downloadDirectory
        panel.prompt = settings.t(.browserDownload)
        let option = openOption(settings)
        panel.accessoryView = option
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.download(entries, to: folder, openWhenDone: option.state == .on, in: session)
    }

    static func chooseName(for entry: RemoteEntry, model: AppModel, session: BrowserSession) {
        let settings = model.settings
        let panel = NSSavePanel()
        panel.directoryURL = settings.downloadDirectory
        panel.nameFieldStringValue = UniqueName.sanitized(entry.name)
        panel.canCreateDirectories = true
        panel.prompt = settings.t(.browserDownload)
        if !entry.isDirectory, let type = UTType(filenameExtension: (entry.name as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
            panel.allowsOtherFileTypes = true
        }
        let option = openOption(settings)
        panel.accessoryView = option
        // Panel aynı adlı öğe için kendisi "Değiştir?" diye sorar; onaylanırsa var olan öğe Çöp Sepeti'ne taşınır.
        guard panel.runModal() == .OK, let target = panel.url else { return }
        model.download(entry, as: target, openWhenDone: option.state == .on, in: session)
    }
}
