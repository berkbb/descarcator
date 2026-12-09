// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Bağlantı Ekle sayfasının klasör satırı için kuralların özeti (madde 71).
struct FolderRulePlan: Equatable {
    /// Sayfada gösterilen klasör: bütün bağlantılar aynı kurala uyuyorsa onun klasörü, değilse sayfanın klasörü.
    var folder: URL
    /// Bütün bağlantılar bu kurala uyuyor.
    var rule: DownloadFolderRule?
    /// Kendi kuralının klasörüne giden bağlantılar ve kuralın adını eklenirken bilebilen bağlantılar (http, https, ftp,
    /// Metalink).
    var ruled = 0
    var known = 0
    /// Klasörü dosya listesi bilinince seçilecek torrentler.
    var later = 0
}

// MARK: - İndirme klasörü kuralları (madde 71)

/// Kurallar yalnızca varsayılan indirme klasörünün yerine geçer: eklerken seçilen klasör, kestirmenin verdiği klasör ve
/// bir etiketin klasörü her zaman önce gelir. Ad eklenirken bilinmiyorsa (sunucunun verdiği ad, yönlendirme) ya da
/// indirme bir klasörse kural uygulanmaz. Kural yalnızca veri yazılmadan önce klasörü seçer; inmiş veri hiçbir zaman
/// taşınmaz. Kural klasörü varsayılan klasör gibi kum havuzuna girer (`requiredWritableFolders`, `prepareFolderAccess`)
/// ve diski takılı değilse aktarım diski bekler (madde 67), klasör oluşturulmaz.
extension AppModel {
    /// Bir dosya adının kuralı (ayar kapalıyken nil).
    func folderRule(forName name: String) -> DownloadFolderRule? {
        DownloadFolderRules.firstMatch(for: name, in: settings.activeFolderRules)
    }

    /// Bağlantının eklenirken bilinen adlarına göre kuralı: http/https/ftp'de adresteki ad, Metalink'te dosyaların çoğunu
    /// tutan kural. Torrentlerde nil: kural dosya listesi bilinince ad denetiminde seçilir. - Parameter metalink: Metalink
    /// dosyasının okunmuş içeriği (yeniden okunmasın diye).
    func folderRule(for link: ClassifiedLink, metalink: Data? = nil) -> DownloadFolderRule? {
        let rules = settings.activeFolderRules
        guard !rules.isEmpty else { return nil }
        switch link.kind {
        case .web where metalink == nil:
            return DownloadFolderRules.nameInLink(link.text).flatMap { DownloadFolderRules.firstMatch(for: $0, in: rules) }
        case .web, .metalinkFile:
            // Adresi `.meta4` ile biten bağlantının belgesi uygulamaca indirildiyse (madde 470) onun dosyalarına bakılır.
            // Bağlantı Ekle sayfası her çizimde sorar: Metalink dosyası değişmedikçe yeniden okunup ayrıştırılmaz.
            let url = URL(fileURLWithPath: link.text).resolvingSymlinksInPath()
            let stamp = metalink == nil ? try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) : nil
            if metalink == nil, let cached = metalinkRuleCache, cached.path == url.path, cached.rules == rules,
               cached.modified == stamp?.contentModificationDate, cached.size == stamp?.fileSize {
                return cached.rule
            }
            guard let data = metalink ?? (try? Self.readSmallFile(url)) else { return nil }
            let files = MetalinkFiles.parse(data).map { (name: $0.name, length: $0.length ?? 0) }
            let rule = DownloadFolderRules.dominantMatch(files: files, in: rules)
            if metalink == nil {
                metalinkRuleCache = (url.path, stamp?.contentModificationDate, stamp?.fileSize, rules, rule)
            }
            return rule
        case .magnet, .torrentURL, .torrentFile, .unsupported:
            return nil
        }
    }

    /// Bağlantı Ekle sayfasının klasör satırı: `followsRules` kapalıysa (klasör seçildi, etiketin klasörü) kural yoktur.
    func folderRulePlan(for links: [ClassifiedLink], directory: URL, followsRules: Bool) -> FolderRulePlan {
        var plan = FolderRulePlan(folder: directory)
        let now = clock()
        guard followsRules, settings.folderRulesEnabled, !settings.folderRules.isEmpty else { return plan }
        var rules: [DownloadFolderRule?] = []
        for link in links {
            switch link.kind {
            case .web, .metalinkFile:
                plan.known += 1
                let rule = folderRule(for: link)
                if rule != nil { plan.ruled += 1 }
                rules.append(rule)
            case .magnet, .torrentURL, .torrentFile:
                plan.later += 1
            case .unsupported:
                break
            }
        }
        if plan.later == 0, plan.known > 0, plan.ruled == plan.known, let first = rules.first ?? nil,
           rules.allSatisfy({ $0?.targetURL(at: now) == first.targetURL(at: now) }) {
            plan.rule = first
            plan.folder = first.targetURL(at: now)
        }
        return plan
    }

    /// Kuralın gösterilen adı: yerleşik tür ya da uzantılar (".mkv, .mp4").
    func folderRuleTitle(_ rule: DownloadFolderRule) -> String {
        if rule.usesExtensions { return rule.extensions.isEmpty ? settings.t(.folderRuleKindExtensions) : rule.extensions.map { "." + $0 }.joined(separator: ", ") }
        guard let kind = rule.kind else { return settings.t(.folderRuleKindUnknown) }
        return settings.t(kind.titleKey)
    }

    /// Ekleme penceresindeki .torrent dosyası: hedefi kuralların seçtiği klasör (seçili dosyaların çoğunu tutan kural) ya
    /// da varsayılan klasör. Klasör seçilmişse ya da etiketin klasörü verilmişse dokunulmaz.
    func applyFolderRules(to item: inout PendingTorrent) {
        guard let automatic = item.automaticFolder else {
            item.folderRule = nil
            return
        }
        let chosen = zip(item.files, item.wanted).filter(\.1).map(\.0)
        let files = (chosen.isEmpty ? item.files : chosen).map { (name: $0.path, length: $0.length) }
        item.folderRule = DownloadFolderRules.dominantMatch(files: files, in: settings.activeFolderRules)
        item.destination = item.folderRule?.targetURL(at: clock()) ?? automatic
    }

    /// Ad denetiminde (dosya listesi bilinince): torrentin klasörü kuralla seçilir (seçili dosyaların çoğunu tutan kural).
    /// Torrent hâlâ hazırlık klasöründedir; hedefe hiçbir şey yazılmamıştır. - Returns: Seçilen kural.
    func applyFolderRule(toStaged id: TransferID, files: [TransferFile]) -> DownloadFolderRule? {
        guard records[id]?.nameCheck?.followsFolderRules == true else { return nil }
        // Bir kez karar verilir (disk beklense ya da uygulama yeniden açılsa da).
        records[id]?.nameCheck?.followsFolderRules = false
        recordsDirty = true
        let wanted = files.filter(\.isWanted)
        let candidates = (wanted.isEmpty ? files : wanted).map { (name: $0.path, length: $0.length) }
        guard let rule = DownloadFolderRules.dominantMatch(files: candidates, in: settings.activeFolderRules) else { return nil }
        let folder = rule.targetURL(at: clock())
        let incomplete = incompleteFolder(for: folder)
        records[id]?.directory = (incomplete ?? folder).path
        records[id]?.finalDirectory = incomplete == nil ? nil : folder.path
        logFolderRuleApplied(id, rule)
        // Kuralın klasörü yarım klasörün içinde olabilir (madde 487).
        recheckBackupExclusion()
        return rule
    }

    /// Kum havuzuna önceden giren kural klasörleri: açık kuralların klasörleri (ayar açıkken).
    var folderRuleFolders: [URL] {
        settings.activeFolderRules.filter(\.isEnabled).map(\.folderURL)
    }

    // MARK: Ayarlar

    /// Yeni kural listenin sonuna eklenir (açık). - Returns: Eklenen kural.
    @discardableResult
    func addFolderRule(kind: FileKind?, extensions: [String] = [], folder: URL) -> DownloadFolderRule? {
        guard settings.folderRules.count < DownloadFolderRules.maxRules else { return nil }
        let rule = DownloadFolderRule(kind: kind, extensions: extensions, folder: folder.standardizedFileURL.path)
        settings.folderRules.append(rule)
        return rule
    }

    func updateFolderRule(_ id: UUID, _ change: (inout DownloadFolderRule) -> Void) {
        guard let index = settings.folderRules.firstIndex(where: { $0.id == id }) else { return }
        var rule = settings.folderRules[index]
        change(&rule)
        if rule != settings.folderRules[index] { settings.folderRules[index] = rule }
    }

    /// Kuralı bir sıra yukarı (`by: -1`) ya da aşağı (`by: 1`) taşır.
    func moveFolderRule(_ id: UUID, by offset: Int) {
        guard let index = settings.folderRules.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard settings.folderRules.indices.contains(target) else { return }
        settings.folderRules.swapAt(index, target)
    }

    func removeFolderRule(_ id: UUID) {
        settings.folderRules.removeAll { $0.id == id }
    }

    /// Uygulama günlüğü: özet yalnızca türün ham adı (ya da "extensions"); ayrıntı yalnızca kimlik (yol yazılmaz).
    func logFolderRuleApplied(_ id: TransferID, _ rule: DownloadFolderRule) {
        let kind = rule.usesExtensions ? "extensions" : (rule.kindName ?? "unknown")
        appLog.info(id.engine == .transmission ? .torrent : .transfer, "Folder rule chose the download folder (\(id.engine.rawValue)): \(kind)",
                    detail: "id: \(id.description)")
    }
}

extension FileKind {
    var titleKey: LKey {
        switch self {
        case .video: .folderRuleKindVideo
        case .audio: .folderRuleKindAudio
        case .image: .folderRuleKindImage
        case .archive: .folderRuleKindArchive
        case .diskImage: .folderRuleKindDiskImage
        case .document: .folderRuleKindDocument
        case .application: .folderRuleKindApplication
        }
    }

    var systemImage: String {
        switch self {
        case .video: "film"
        case .audio: "music.note"
        case .image: "photo"
        case .archive: "archivebox"
        case .diskImage: "externaldrive"
        case .document: "doc.text"
        case .application: "app.badge"
        }
    }
}
