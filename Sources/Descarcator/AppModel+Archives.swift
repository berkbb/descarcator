// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Darwin
import DescarcatorCore
import Foundation
import UniformTypeIdentifiers

// MARK: - Biten arşivleri bir arşiv uygulamasına verme (madde 70)

/// Launch Services ile gerçek aramalar. Hiçbiri bir uygulamayı başlatmaz: yalnızca kurulu uygulamaları ve türlerin
/// varsayılanlarını okur.
nonisolated struct WorkspaceArchiveLookup: ArchiveAppLookup {
    func application(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    func applications(toOpen type: UTType) -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: type)
    }

    func defaultApplication(toOpen type: UTType) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: type)
    }

    func displayName(ofApplication url: URL) -> String {
        ArchiveApps.appName(fromDisplayName: FileManager.default.displayName(atPath: url.path))
    }

    func bundleIdentifier(ofApplication url: URL) -> String? {
        Bundle(url: url)?.bundleIdentifier
    }

    /// Arhivar'ın kendi "aynı adlı öğe" tercihi (`overwriteMode`, Arhivar `AppSettings.swift`; varsayılan "rename"):
    /// "replace" seçiliyse Buraya Çıkar indirme klasöründeki aynı adlı öğelerin yerine yazar. Yalnızca okunur, bulunan
    /// uygulamanın kendi alanından (`bundleIdentifier`). Yeni kimlikli Arhivar (≥ 1.5.2) ilk açılışında eski alanın
    /// değerini yalnızca kendi alanında değer yoksa aktarır (`AppSettings.migrateLegacyDefaults`): o zamana dek
    /// kullanacağı değer eski alandakidir. - Parameter preferences: Alan adından ayar alanı (testler `TestDefaults` verir).
    static func arhivarReplacesExisting(bundleIdentifier: String,
                                        preferences: (String) -> UserDefaults? = { UserDefaults(suiteName: $0) }) -> Bool {
        guard let index = ArchiveApps.arhivarBundleIdentifiers.firstIndex(of: bundleIdentifier) else { return false }
        for domain in ArchiveApps.arhivarBundleIdentifiers[index...] {
            if let mode = preferences(domain)?.string(forKey: "overwriteMode") { return mode == "replace" }
        }
        return false
    }
}

/// Arşivleri uygulamaya veren gerçek çağrılar; yalnızca gerçek uygulama paketinde (paket kimliği Descarcator'ınki) çalışır,
/// test süreçlerinde hiçbir uygulamayı açmadan başarısız olur.
enum WorkspaceArchiveHandoff {
    static var isAppBundle: Bool { Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier }

    /// "… ile Aç": Arhivar'da `application(_:open:)` → arşivi penceresinde açar; Arşiv İzlencesi açınca çıkarır.
    static func open(_ urls: [URL], with app: URL, activates: Bool) async throws {
        guard isAppBundle else { throw CocoaError(.featureUnsupported) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration)
    }

    /// Arhivar'ın Finder hizmeti "Extract Here with Arhivar" (ileti `extractHere`): dosya bağlantıları özel bir panoyla
    /// verilir; Arhivar arşivleri sırayla yanlarına çıkarır. Hizmet adı her dilde denenir (önce Info.plist'teki varsayılan).
    static func extractHere(_ urls: [URL], with app: ArchiveApp) -> Bool {
        guard isAppBundle, app.isArhivar, !urls.isEmpty else { return false }
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        guard pasteboard.writeObjects(urls.map { $0 as NSURL }) else {
            pasteboard.releaseGlobally()
            return false
        }
        var delivered = false
        for title in serviceTitles(of: app.url) where !delivered {
            delivered = NSPerformService(title, pasteboard)
        }
        // Hizmet panoyu iletiyi alınca okur; pano bir süre sonra bırakılır.
        Task {
            try? await Task.sleep(for: .seconds(60))
            pasteboard.releaseGlobally()
        }
        return delivered
    }

    /// Hizmetin menü adları: Info.plist'teki varsayılan ve Arhivar'ın her dildeki `ServicesMenu.strings` çevirisi.
    static func serviceTitles(of app: URL) -> [String] {
        var titles = [ArchiveApps.arhivarExtractService]
        guard let bundle = Bundle(url: app) else { return titles }
        for localization in bundle.localizations {
            guard let path = bundle.path(forResource: "ServicesMenu", ofType: "strings", inDirectory: nil, forLocalization: localization),
                  let table = NSDictionary(contentsOfFile: path) as? [String: String],
                  let title = table[ArchiveApps.arhivarExtractService], !titles.contains(title) else { continue }
            titles.append(title)
        }
        return titles
    }
}

/// Arhivar kuruluysa ve arşivin türünü açabiliyorsa o, değilse türün varsayılan uygulaması kullanılır (kullanıcının
/// 2026-10-27 kararı); menü o anda çözülen uygulamanın adını söyler, uygulama yoksa gösterilmez. Arşiv hiçbir zaman
/// değiştirilmez, taşınmaz ya da silinmez; karantina işaretine dokunulmaz (çıkarılanların işaretini uygulama aktarır).
extension AppModel {
    /// Çözülen uygulamanın önbellekte kalma süresi (menüler her satırda ve her yenilemede kurulur).
    static let archiveAppCacheLifetime: TimeInterval = 2
    /// "Buraya Çıkar" hizmet çağrısı bundan uzun sürerse App Log'a uyarı yazılır (madde 460, milisaniye).
    static let archiveServiceSlowMilliseconds = 500

    /// Arşivi açacak uygulama (uzantıya göre kısa süre önbellekte).
    func archiveApp(for url: URL) -> ArchiveApp? {
        let key = url.pathExtension.lowercased()
        let now = Date()
        if let cached = archiveAppCache[key], now.timeIntervalSince(cached.resolvedAt) < Self.archiveAppCacheLifetime,
           now >= cached.resolvedAt {
            return cached.app
        }
        let app = ArchiveApps.resolve(for: url, lookup: archiveLookup, excluding: AppInfo.bundleIdentifier)
        archiveAppCache[key] = (now, app)
        return app
    }

    /// Aktarımın arşiv dosyası: biten bir indirmenin kendi öğesi, adı bir arşivinki ve yerindeyse sıradan bir dosya
    /// (klasör ya da bağlantı değil). Yerinde yoksa `.missing` (tıklanınca söylenir).
    func archiveItem(of transfer: Transfer) -> TransferItemState {
        guard let path = transfer.localPath, ArchiveKinds.isArchive(path) else { return .notEligible }
        let state = itemState(of: transfer)
        guard case .available(let url) = state else { return state }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .notEligible }
        return state
    }

    /// Satır menüsünün arşiv eylemleri: tıklanan satır ya da seçimdeki biten arşivler, listedeki sırayla.
    func archiveActions(for ids: Set<TransferID>) -> [ArchiveAction] {
        // Yalnızca seçilenler sıralanır (görünen sırayla aynı: sıralama eşitlikte liste sırasını korur); 2 000 satırlık
        // listede her satırın menüsü bütün listeyi sıralamasın.
        let chosen = transfers.filter { ids.contains($0.id) && inSidebarScope($0) }
        let archives = settings.transferSort.sorted(chosen).compactMap { transfer -> (id: TransferID, app: ArchiveApp)? in
            guard archiveItem(of: transfer) != .notEligible, let path = transfer.localPath, let app = archiveApp(for: path) else { return nil }
            return (transfer.id, app)
        }
        return ArchiveAction.actions(for: archives)
    }

    func archiveActionTitle(_ action: ArchiveAction) -> String {
        settings.t(action.kind == .open ? .menuOpenInApp : .menuExtractHereWithApp, action.app.name)
    }

    /// Kod çalıştırabilen ya da adı gerçek uzantısını gizleyen öğe ("İndirince aç"ın kuralları): verilmez.
    static func archiveIsRisky(_ url: URL) -> Bool {
        OpenSafety.executableKind(of: url) != nil || OpenSafety.hasDeceptiveCharacters(url.lastPathComponent)
    }

    /// Menüden: aktarımlar tıklama anında yeniden aranır; taşınan öğeler ve riskli adlar kısa bildirimle söylenir, karantina
    /// işaretlemesi sürüyorsa önce o biter.
    func performArchiveAction(_ action: ArchiveAction) async {
        var urls: [URL] = []
        var missing: [Transfer] = []
        var risky: URL?
        for id in action.transfers {
            guard let transfer = transfer(id) else { continue }
            switch archiveItem(of: transfer) {
            case .available(let url):
                await quarantineTasks[id]?.value
                if Self.archiveIsRisky(url) { risky = risky ?? url } else if !urls.contains(url) { urls.append(url) }
            case .missing:
                missing.append(transfer)
            case .notEligible:
                break
            }
        }
        reportMissingItems(missing)
        if let risky {
            showToast(settings.t(.openAfterRisky, OpenSafety.visibleName(risky.lastPathComponent)), systemImage: "exclamationmark.shield",
                      reveal: risky)
        }
        guard !urls.isEmpty else { return }
        // Arhivar penceresinde tek arşiv açılır (menü birden çok arşivle Arhivar'da Aç sunmaz).
        if action.kind == .open, action.app.opensOneArchiveAtATime { urls = Array(urls.prefix(1)) }
        await handArchives(urls, kind: action.kind, app: action.app, automatic: false)
    }

    /// Arşivleri uygulamaya verir. - Returns: uygulama aldı (hata kısa bildirimle söylenir).
    @discardableResult
    func handArchives(_ urls: [URL], kind: ArchiveAction.Kind, app: ArchiveApp, automatic: Bool) async -> Bool {
        var succeeded = true
        switch kind {
        case .extractHere:
            // `NSPerformService` ana iş parçacığında hizmetin yanıtını bekler (madde 460): süre App Log'a yazılır.
            let started = ContinuousClock.now
            succeeded = performArchiveService(urls, app)
            // Madde 493: "bitince çıkar" seçilen disk çıkarma sürerken çıkarılmaz.
            if succeeded, app.isArhivar { noteArhivarExtraction(urls) }
            logArchiveServiceDuration(AppLog.milliseconds(since: started), count: urls.count)
            if !succeeded { showToast(settings.t(.toastArchiveServiceFailed, app.name), systemImage: "exclamationmark.triangle") }
        case .open:
            do {
                try await openWithApplication(urls, app.url, !automatic)
            } catch {
                succeeded = false
                showToast(settings.t(.toastArchiveAppFailed, app.name), systemImage: "exclamationmark.triangle")
            }
        }
        logArchiveHandoff(kind, app: app, count: urls.count, automatic: automatic, succeeded: succeeded)
        return succeeded
    }

    // MARK: İndirme bitince (ayar, varsayılan kapalı)

    /// Bitişte (`complete`, kayıt çağıranın): ayar açıksa ve bu indirme bu oturumda indirildiyse çıkarma bir kez
    /// kararlaştırılır (`archiveHandled` kayıtla saklanır; yeniden açılışta bir daha yapılmaz). "İndirince aç" istenen
    /// indirme çıkarılmaz (kullanıcı onu açmak istedi), klasör eşitlemeleri ve yüklemeler hiç.
    func scheduleAutoExtract(_ record: inout TransferRecord, path: URL) {
        guard settings.extractArchivesWhenDone, !record.archiveHandled, record.direction == .download, record.sawIncomplete,
              record.rclone?.sync == nil, !record.openWhenDone, ArchiveKinds.isArchive(path) else { return }
        record.archiveHandled = true
        let id = record.id
        autoExtractTasks[id] = Task { [weak self] in
            await self?.autoExtract(id)
            self?.autoExtractTasks[id] = nil
        }
    }

    /// Karantina işaretlemesini bekler, sonra aktarımı ve dosyasını yeniden denetler.
    func autoExtract(_ id: TransferID) async {
        await quarantineTasks[id]?.value
        switch autoExtractTarget(id) {
        case .success(let target):
            await handArchives([target.url], kind: target.app.canExtractHere ? .extractHere : .open, app: target.app, automatic: true)
        case .failure(let skip):
            logAutoExtractSkipped(id, skip)
        }
    }

    struct AutoExtractTarget: Equatable {
        var url: URL
        var app: ArchiveApp
    }

    /// Kendiliğinden çıkarılacak dosya ve uygulama, ya da neden çıkarılmadığı.
    func autoExtractTarget(_ id: TransferID) -> Result<AutoExtractTarget, AutoExtractSkip> {
        guard settings.extractArchivesWhenDone else { return .failure(.settingOff) }
        guard let transfer = transfer(id), let record = records[id] else { return .failure(.transferGone) }
        // Özeti uymayan dosya (madde 69) hatalı biter; hiçbir zaman çıkarılmaz.
        guard record.note != .checksumMismatch, transfer.noteKey != .checksumMismatch else { return .failure(.checksumMismatch) }
        guard transfer.status.isDone else { return .failure(.notFinished) }
        let url: URL
        switch archiveItem(of: transfer) {
        case .available(let item): url = item
        case .missing: return .failure(.itemMissing)
        case .notEligible: return .failure(.notAnArchive)
        }
        guard ArchiveKinds.isAutoExtractable(url) else { return .failure(.notAnArchive) }
        // Karantina işareti dosyada gerçekten var (işaretlenemeyen dosya verilmez).
        guard record.quarantined, DownloadQuarantine.value(of: url) != nil else { return .failure(.notQuarantined) }
        guard !Self.archiveIsRisky(url) else { return .failure(.risky) }
        guard let app = archiveApp(for: url) else { return .failure(.noApp) }
        if app.isArhivar {
            // Arhivar aynı adlı öğelerin yerine yazacak biçimde ayarlıysa indirme klasöründeki (gönderilen torrentlerinki de)
            // dosyalar değişebilirdi: kendiliğinden çıkarılmaz.
            // Tercih, bulunan Arhivar'ın kendi alanından okunur (madde 440: 1.5.2'den beri yeni kimlik).
            guard let identifier = app.bundleIdentifier, !arhivarReplacesExisting(identifier) else {
                return .failure(.arhivarReplaces)
            }
        } else if !app.extractsWhenDone {
            return .failure(.defaultAppDoesNotExtract)
        } else if transfer.engine == .transmission {
            // Başka bir uygulama arşivi açtıktan sonra kendi ayarıyla taşıyabilir (Arşiv İzlencesi "Genişlettikten sonra
            // arşivi taşı"): torrentin dosyası gönderilirken değişmemeli.
            return .failure(.torrentNeedsArhivar)
        }
        return .success(AutoExtractTarget(url: url, app: app))
    }

    /// Testler: süren çıkarmalar biter.
    func waitForAutoExtractions() async {
        while let task = autoExtractTasks.values.first { await task.value }
    }
}
