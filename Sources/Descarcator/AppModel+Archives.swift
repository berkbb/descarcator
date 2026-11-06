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

    /// Madde 76: Arhivar penceresiz Buraya Çıkar'ı destekliyor mu (`ArhivarExtractHandoff.infoKey`). Info.plist ana iş
    /// parçacığı dışında dosyadan okunur (`Bundle` önbelleği güncellenmiş bir uygulamada eski kalabilir); uygulama açılmaz.
    static func supportsBackgroundExtract(_ app: ArchiveApp) async -> Bool {
        guard isAppBundle, app.isArhivar else { return false }
        let plist = app.url.appendingPathComponent("Contents/Info.plist")
        return await Task.detached(priority: .userInitiated) {
            ArhivarExtractHandoff.supports(infoDictionary: NSDictionary(contentsOf: plist) as? [String: Any])
        }.value
    }

    /// Madde 76: penceresiz Buraya Çıkar. Olay (dosyalar + istek kimliği) `OpenConfiguration.appleEvent` ile verilir ve
    /// `openApplication` çağrılır: dosyalar ayrıca verilmez, Launch Services ikinci, işaretsiz bir açma göndermez. Arhivar öne
    /// gelmez; çağrı Arhivar'ın işini beklemez (sonuç dağıtık bildirimle gelir, `observeArhivarResults`).
    static func extractInBackground(_ urls: [URL], with app: ArchiveApp, requestID: String) async throws {
        guard isAppBundle, app.isArhivar, !urls.isEmpty else { throw CocoaError(.featureUnsupported) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.appleEvent = ArhivarExtractHandoff.openEvent(for: urls, requestID: requestID)
        _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
    }

    /// Arhivar'ın Finder hizmeti "Extract Here with Arhivar" (ileti `extractHere`): dosya bağlantıları özel bir panoyla
    /// verilir; Arhivar arşivleri sırayla yanlarına çıkarır. Hizmet adı her dilde denenir (önce Info.plist'teki varsayılan).
    /// Madde 76'dan beri penceresiz isteği desteklemeyen (eski) Arhivar için ve istek alınmadığında kullanılır.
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
        // Madde 77: tek bir biten klasör indirmesinde (çok dosyalı torrent, sunucudan klasör) en üstteki arşivler.
        if chosen.count == 1, let folder = chosen.first, case .available(let url) = itemState(of: folder), Self.isFolder(url) {
            let archives = folderArchives(in: url).compactMap { item in archiveApp(for: item).map { (name: item.lastPathComponent, app: $0) } }
            return ArchiveAction.folderActions(transfer: folder.id, archives: archives)
        }
        let archives = settings.transferSort.sorted(chosen).compactMap { transfer -> (id: TransferID, app: ArchiveApp)? in
            guard archiveItem(of: transfer) != .notEligible, let path = transfer.localPath, let app = archiveApp(for: path) else { return nil }
            return (transfer.id, app)
        }
        return ArchiveAction.actions(for: archives)
    }

    /// Klasör indirmesinde menüde en çok bu kadar arşiv sunulur (ad sırasıyla ilkleri).
    static let folderArchiveLimit = 100

    /// Klasörün en üstündeki arşivler (alt klasörlere inilmez): adı arşivinki olan sıradan dosyalar (bağlantı değil; çok
    /// parçalı arşivlerin yalnızca ilk parçası), Finder'ın ad sırasıyla. `readdir` ile okunur (`DirectoryEntries`).
    func folderArchives(in folder: URL) -> [URL] {
        let names = (DirectoryEntries.names(atPath: folder.path) ?? []).filter { name in
            guard ArchiveKinds.isArchive(URL(fileURLWithPath: name)) else { return false }
            var info = stat()
            return lstat(folder.appendingPathComponent(name).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(Self.folderArchiveLimit)
            .map { folder.appendingPathComponent($0) }
    }

    static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    func archiveActionTitle(_ action: ArchiveAction) -> String {
        if !action.folderItems.isEmpty {
            return settings.t(action.kind == .open ? .menuOpenFolderArchiveInApp : .menuExtractFolderArchivesWithApp, action.app.name)
        }
        return settings.t(action.kind == .open ? .menuOpenInApp : .menuExtractHereWithApp, action.app.name)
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
        var missingInFolder: [String] = []
        for id in action.transfers {
            guard let transfer = transfer(id) else { continue }
            if !action.folderItems.isEmpty {
                // Madde 77: klasördeki arşivler tıklama anında yeniden denetlenir (yerinde, sıradan dosya, arşiv adı).
                switch itemState(of: transfer) {
                case .available(let folder) where Self.isFolder(folder):
                    await quarantineTasks[id]?.value
                    let present = Set(folderArchives(in: folder).map(\.lastPathComponent))
                    for name in action.folderItems {
                        let url = folder.appendingPathComponent(name)
                        guard present.contains(name) else {
                            missingInFolder.append(name)
                            continue
                        }
                        if Self.archiveIsRisky(url) { risky = risky ?? url } else if !urls.contains(url) { urls.append(url) }
                    }
                case .missing:
                    missing.append(transfer)
                default:
                    break
                }
                continue
            }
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
        // Klasörde artık olmayan arşivler adlarıyla söylenir (klasörün kendisi yerinde).
        if let message = missingItemsMessage(missingInFolder, disks: missingInFolder.map { _ in nil }) {
            showToast(message, systemImage: "questionmark.folder")
        }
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
        var background = false
        switch kind {
        case .extractHere:
            // Madde 76: Arhivar destekliyorsa penceresiz istek (beklemez, sonuç arşiv başına sonra gelir); desteklemiyorsa ya
            // da isteği almadıysa Finder hizmeti.
            if app.isArhivar, await arhivarExtractsInBackground(app), await sendArchivesToArhivar(urls, app: app, automatic: automatic) {
                background = true
                noteArhivarExtraction(urls)
                break
            }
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
        logArchiveHandoff(kind, app: app, count: urls.count, automatic: automatic, succeeded: succeeded, background: background)
        return succeeded
    }

    // MARK: Penceresiz Buraya Çıkar (madde 76)

    /// Arhivar'a penceresiz istek gönderilen arşivler: sonuç gelince aynı sırayla eşleşir.
    struct PendingArhivarRequest: Equatable {
        var count: Int
        var appName: String
        var automatic: Bool
    }

    /// İsteği Arhivar'a verir. Sonuç beklenen istek gönderilmeden kaydedilir (yanıt çağrı dönmeden gelebilir).
    /// - Returns: Arhivar isteği aldı; almadıysa çağıran Finder hizmetini dener.
    func sendArchivesToArhivar(_ urls: [URL], app: ArchiveApp, automatic: Bool) async -> Bool {
        observeArhivarResults()
        let requestID = UUID().uuidString
        pendingArhivarRequests[requestID] = PendingArhivarRequest(count: urls.count, appName: app.name, automatic: automatic)
        do {
            try await sendArhivarExtractRequest(urls, app, requestID)
            return true
        } catch {
            pendingArhivarRequests[requestID] = nil
            logArhivarRequestRefused(error)
            return false
        }
    }

    /// Arhivar'ın sonuç bildirimini dinler (yalnızca gerçek pakette; sınamalar `arhivarResultsArrived`'ı kendileri çağırır).
    /// Bildirim oturumdaki her süreçten gelebilir: yalnızca bu oturumda gönderilen bir kimliğin ilk sonucu kullanılır.
    func observeArhivarResults() {
        guard WorkspaceArchiveHandoff.isAppBundle, arhivarResultObserver == nil else { return }
        arhivarResultObserver = DistributedNotificationCenter.default().addObserver(
            forName: ArhivarExtractHandoff.finishedNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let requestID = note.object as? String else { return }
            let codes = ArhivarExtractHandoff.codes(in: note.userInfo)
            MainActor.assumeIsolated { self?.arhivarResultsArrived(requestID: requestID, codes: codes) }
        }
    }

    /// Arhivar'ın arşiv başına sonucu: hizmetin sonucu gibi kullanılır. App Log'a yalnızca sayılar yazılır; çıkarılamayan
    /// (ya da Arhivar'ın arşiv saymadığı) varsa kısa bildirim. Kullanıcının Arhivar'da durdurduğu arşivler söylenmez.
    func arhivarResultsArrived(requestID: String, codes: [String]?) {
        guard let request = pendingArhivarRequests.removeValue(forKey: requestID) else { return }
        guard let statuses = ArhivarExtractHandoff.statuses(codes: codes, count: request.count) else {
            appLog.warning(.app, "Arhivar sent an unreadable result for \(request.count) archive(s)")
            return
        }
        logArhivarResults(statuses, automatic: request.automatic)
        let failed = statuses.filter(\.isFailure).count
        if failed > 0 {
            showToast(settings.t(.toastArhivarExtractFailed, request.appName, failed, statuses.count), systemImage: "exclamationmark.triangle")
        }
    }

    // MARK: İndirme bitince (ayar, varsayılan kapalı)

    /// Bitişte (`complete`, kayıt çağıranın): ayar açıksa ve bu indirme bu oturumda indirildiyse çıkarma bir kez
    /// kararlaştırılır (`archiveHandled` kayıtla saklanır; yeniden açılışta bir daha yapılmaz). "İndirince aç" istenen
    /// indirme çıkarılmaz (kullanıcı onu açmak istedi), klasör eşitlemeleri ve yüklemeler hiç.
    func scheduleAutoExtract(_ record: inout TransferRecord, path: URL) {
        let id = record.id
        // Madde 77: çok parçalı arşivin bir parçası bitti. Takım, her parçası biten bir indirme olunca birinci parçadan bir kez
        // çıkarılır (karar yenileme kayıtları yazdıktan sonra verilir).
        if settings.extractArchivesWhenDone, record.direction == .download, record.rclone?.sync == nil,
           SplitArchiveSet(name: path.lastPathComponent) != nil, autoExtractTasks[id] == nil {
            autoExtractTasks[id] = Task { [weak self] in
                await self?.autoExtractSplitArchive(containing: path)
                self?.autoExtractTasks[id] = nil
            }
            return
        }
        guard settings.extractArchivesWhenDone, !record.archiveHandled, record.direction == .download, record.sawIncomplete,
              record.rclone?.sync == nil, !record.openWhenDone, ArchiveKinds.isArchive(path) else { return }
        record.archiveHandled = true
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
        if ArchiveKinds.isSplitFirstVolume(url) {
            // Madde 77: bütün parçalar biten indirmeler; her biri karantinada ve riskli değil.
            guard let parts = splitArchiveParts(of: transfer) else { return .failure(.splitPartsPending) }
            for part in parts.dropFirst() {
                guard let path = part.localPath, records[part.id]?.quarantined == true, DownloadQuarantine.value(of: path) != nil else {
                    return .failure(.notQuarantined)
                }
                guard !Self.archiveIsRisky(path) else { return .failure(.risky) }
            }
        } else {
            guard ArchiveKinds.isAutoExtractable(url) else { return .failure(.notAnArchive) }
        }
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

    // MARK: Çok parçalı arşivler (madde 77)

    /// Bir parçası biten takım: birinci parçanın aktarımı bu oturumda indirildiyse, "İndirince aç" istenmediyse ve henüz
    /// karar verilmediyse, bütün parçaların karantina işaretlemesi beklenir; takım tamamsa birinci parça bir kez çıkarılır.
    /// Tamam değilse bir şey yazılmaz: son parça bitince yeniden bakılır.
    func autoExtractSplitArchive(containing path: URL) async {
        guard let set = SplitArchiveSet(name: path.lastPathComponent) else { return }
        let folder = path.deletingLastPathComponent().standardizedFileURL.path
        let members = transfers.filter { transfer in
            guard transfer.direction == .download, let url = transfer.localPath?.standardizedFileURL else { return false }
            return url.deletingLastPathComponent().path == folder && set.partNumber(of: url.lastPathComponent) != nil
        }
        guard let first = members.first(where: { set.partNumber(of: $0.localPath?.lastPathComponent ?? "") == 1 }) else { return }
        for member in members { await quarantineTasks[member.id]?.value }
        guard settings.extractArchivesWhenDone, let record = records[first.id], !record.archiveHandled, record.sawIncomplete,
              record.rclone?.sync == nil, !record.openWhenDone, transfer(first.id)?.status.isDone == true,
              splitArchiveParts(of: first) != nil else { return }
        records[first.id]?.archiveHandled = true
        recordsDirty = true
        await autoExtract(first.id)
    }

    /// Birinci parçanın takımı tamamsa parçaların aktarımları (numara sırasıyla), değilse nil: klasördeki parçalar 1…n,
    /// her biri listede biten bir indirmenin yerindeki sıradan dosyası, takımdan bitmemiş indirme yok.
    func splitArchiveParts(of first: Transfer) -> [Transfer]? {
        guard let url = first.localPath?.standardizedFileURL, let set = SplitArchiveSet(name: url.lastPathComponent) else { return nil }
        let folder = url.deletingLastPathComponent()
        guard Self.isFolder(folder), let names = DirectoryEntries.names(atPath: folder.path) else { return nil }
        var finished: [String: Transfer] = [:]
        var pending: Set<String> = []
        for transfer in transfers where transfer.direction == .download {
            guard let path = transfer.localPath?.standardizedFileURL, path.deletingLastPathComponent().path == folder.path,
                  set.partNumber(of: path.lastPathComponent) != nil else { continue }
            var info = stat()
            if case .available = itemState(of: transfer), lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
                finished[path.lastPathComponent.lowercased()] = transfer
            } else {
                pending.insert(path.lastPathComponent)
            }
        }
        guard let parts = SplitArchiveSet.completeParts(firstPart: url.lastPathComponent, folderNames: names,
                                                        finished: Set(finished.keys), pending: pending) else { return nil }
        let result = parts.compactMap { finished[$0.lowercased()] }
        return result.count == parts.count ? result : nil
    }

    /// Testler: süren çıkarmalar biter.
    func waitForAutoExtractions() async {
        while let task = autoExtractTasks.values.first { await task.value }
    }
}
