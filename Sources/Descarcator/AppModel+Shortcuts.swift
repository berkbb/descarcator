// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation

/// Kestirmeler ve Siri (madde 6): "Bağlantı Ekle", "Tümünü Duraklat", "Tümünü Sürdür". Eylemler (`AppIntents.swift`)
/// yalnızca buradaki işlevleri çağırır; uygulamanın kendi yolları kullanılır: bağlantılar Finder'dan açılan bir magnet
/// bağlantısı gibi (`open`) ekleme penceresinden ya da doğrudan `add` ile, aynı doğrulama, karantina, yineleme denetimi ve
/// klasör izni akışıyla eklenir; duraklatma ve sürdürme Aktarımlar menüsünün Tümünü Duraklat / Tümünü Sürdür'üdür.
///
/// Girdiye güvenilmez (her yerel otomasyon bir kestirmeyi çalıştırabilir): yalnızca http, https, ftp ve magnet kabul
/// edilir, klasör `ShortcutInput.folderIsAcceptable`'dan geçmelidir; yanıtlar bağlantıyı değil, kimlik bilgisi taşımayan
/// adını söyler (`ShortcutInput.displayName`).
enum ShortcutActions {
    /// Testlerin modeli; uygulamada `AppModel.shared`.
    static var modelOverride: AppModel?
    /// Motorların açılışı en çok bu kadar beklenir (motor başına üç deneme × 20 sn hazır olma süresi ve pay).
    static let launchTimeout: Duration = .seconds(90)

    /// Kestirmenin kullanıcıya söylediği hata (bağlantıyı içermez).
    struct Failure: Error, CustomStringConvertible, Equatable {
        let message: String
        var description: String { message }
    }

    /// Eylemin modeli. Uygulama dışında (test paketi) yalnızca testin verdiği model kullanılır.
    static func model() throws -> AppModel {
        if let modelOverride { return modelOverride }
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else {
            throw Failure(message: AppSettings.shared.t(.intentErrorNotRunning))
        }
        return AppModel.shared
    }

    /// Bağlantı Ekle. - Returns: Kestirmenin göstereceği yanıt.
    static func addLink(_ text: String, folder: URL?, model: AppModel) async throws -> String {
        let settings = model.settings
        let link: ClassifiedLink
        switch ShortcutInput.link(text) {
        case .success(let classified): link = classified
        case .failure(.empty): throw Failure(message: settings.t(.intentErrorEmptyLink))
        case .failure(.unsupported): throw Failure(message: settings.t(.intentErrorUnsupportedLink))
        }
        if let folder, !ShortcutInput.folderIsAcceptable(folder, home: FileManager.default.homeDirectoryForCurrentUser,
                                                         trustedFolders: model.trustedDownloadFolders) {
            throw Failure(message: settings.t(.intentErrorFolder))
        }
        try await waitForEngines(model)
        let name = ShortcutInput.displayName(of: link)
        switch await model.addFromShortcut(link, folder: folder.map { EngineSandbox.resolved($0) }) {
        case .added: return settings.t(.intentAdded, name)
        case .inAddWindow: return settings.t(.intentInAddWindow, name)
        case .duplicate: return settings.t(.intentDuplicate, name)
        case .failed: throw Failure(message: settings.t(.intentErrorAddFailed))
        }
    }

    /// Tümünü Duraklat.
    static func pauseAll(model: AppModel) async throws -> String {
        try await waitForEngines(model)
        return model.settings.t(.intentPaused, await model.pauseAllNow())
    }

    /// Tümünü Sürdür.
    static func resumeAll(model: AppModel) async throws -> String {
        try await waitForEngines(model)
        return model.settings.t(.intentResumed, await model.resumeAllNow())
    }

    /// Dosyaları Yükle (madde 97). Bağlantı adı tam olarak (yoksa büyük küçük harf ayrımsız tek bir adla) bulunursa öğeler
    /// `uploadFromOtherApp` ile o bağlantının klasörüne (verilmezse açık ya da başlangıç klasörüne) yüklenir; bulunamazsa
    /// "Descarcator ile Yükle" sayfası açılır ve kullanıcı seçer. Yanıt yerel yolları ya da bağlantının adını içermez.
    static func uploadFiles(_ urls: [URL], connection: String?, folder: String?, model: AppModel) async throws -> String {
        try await uploadFiles(urls.map(ShortcutFile.url), connection: connection, folder: folder, model: model)
    }

    /// Dosyaları Yükle; diskte yolu olmayan dosyalar (madde 490) önce karantinaya alınmış geçici bir dosyaya yazılır
    /// (`stageShortcutFile`). Kopya, yüklemesi bitince ya da aktarım kaldırılınca; hiçbir şey başlamadıysa hemen; sayfa
    /// kullanıcıyı bekliyorsa yanıtından ya da sayfa kapanınca (madde 487) silinir (`sweepShortcutFiles`).
    static func uploadFiles(_ files: [ShortcutFile], connection: String?, folder: String?, model: AppModel) async throws -> String {
        let settings = model.settings
        var staged: [URL] = []
        let urls = files.compactMap { file -> URL? in
            switch file {
            case .url(let url): return url
            case .data(let data, let name):
                let url = model.stageShortcutFile(data, name: name)
                if let url { staged.append(url) }
                return url
            }
        }
        var waitsForUser = false
        defer { model.releaseShortcutFiles(staged, waitsForUser: waitsForUser) }
        let items = AppModel.uploadableItems(urls)
        guard !items.isEmpty else { throw Failure(message: settings.t(.intentErrorNoFiles)) }
        try await waitForEngines(model)
        guard model.engineStates[.rclone]?.isRunning == true else { throw Failure(message: settings.t(.intentErrorNotRunning)) }
        let wanted = (connection ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = model.remotes.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        let folder = folder.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        guard let remote = model.remotes.first(where: { $0.name == wanted }) ?? (folded.count == 1 ? folded.first : nil) else {
            model.presentMainWindow()
            model.beginUploadTarget(items, folder: folder)
            waitsForUser = true
            return settings.t(.intentUploadChoose)
        }
        switch await model.uploadFromOtherApp(items, toRemote: remote.name, folder: folder) {
        case .started(let count): return settings.t(.toastUploadAdded, count)
        case .asking:
            waitsForUser = true
            return settings.t(.intentUploadAsking)
        case .nothingStarted: return settings.t(.intentUploadNothing)
        case .noConnection:
            model.beginUploadTarget(items, folder: folder)
            waitsForUser = true
            return settings.t(.intentUploadChoose)
        case .folderFailed(let message): throw Failure(message: settings.t(.intentErrorUploadFolder, message))
        }
    }

    // MARK: Tek bir aktarım, eşitleme çifti ya da bağlantı (madde 98)

    /// Kestirmeler'in seçicisindeki aktarımlar; `ids` verilirse yalnızca onlar. Uygulama kestirme için yeni açıldıysa açılış
    /// beklenir (bağlantılar rclone başlayınca, aktarımlar ilk yenilemede listelenir).
    static func transferEntities(_ ids: [String]?, model: AppModel) async -> [TransferEntity] {
        _ = await model.waitForLaunch(timeout: launchTimeout)
        return model.transfers.filter { ids?.contains($0.id.description) ?? true }.map { TransferEntity($0, settings: model.settings) }
    }

    static func syncPairEntities(_ ids: [UUID]?, model: AppModel) async -> [SyncPairEntity] {
        _ = await model.waitForLaunch(timeout: launchTimeout)
        return model.syncPairs.filter { ids?.contains($0.id) ?? true }.map { SyncPairEntity($0, model: model) }
    }

    static func connectionEntities(_ ids: [String]?, model: AppModel) async -> [ConnectionEntity] {
        _ = await model.waitForLaunch(timeout: launchTimeout)
        return model.remotes.filter { ids?.contains($0.name) ?? true }.map(ConnectionEntity.init)
    }

    static func transferEntities(_ ids: [String]?) async throws -> [TransferEntity] { try await transferEntities(ids, model: model()) }
    static func syncPairEntities(_ ids: [UUID]?) async throws -> [SyncPairEntity] { try await syncPairEntities(ids, model: model()) }
    static func connectionEntities(_ ids: [String]?) async throws -> [ConnectionEntity] { try await connectionEntities(ids, model: model()) }

    /// Aktarımı Duraklat: listedeki Duraklat'ın yolu (`pauseTransfers`).
    static func pauseTransfer(_ id: String, model: AppModel) async throws -> String {
        try await waitForEngines(model)
        let transfer = try listedTransfer(id, model: model)
        let name = ShortcutInput.entityName(transfer.name)
        guard AppModel.canPause(transfer) else { return model.settings.t(.intentTransferCannotPause, name) }
        await model.pauseTransfers([transfer.id])
        return model.settings.t(.intentTransferPaused, name)
    }

    /// Aktarımı Sürdür: listedeki Sürdür'ün yolu (`resumeTransfers`: disk, klasör izni ve pil beklemesi denetimleri).
    static func resumeTransfer(_ id: String, model: AppModel) async throws -> String {
        try await waitForEngines(model)
        let transfer = try listedTransfer(id, model: model)
        let name = ShortcutInput.entityName(transfer.name)
        guard AppModel.canResume(transfer) else { return model.settings.t(.intentTransferCannotResume, name) }
        await model.resumeTransfers([transfer.id])
        return model.settings.t(.intentTransferResumed, name)
    }

    private static func listedTransfer(_ id: String, model: AppModel) throws -> Transfer {
        guard let transferID = TransferID(string: id), let transfer = model.transfer(transferID) else {
            throw Failure(message: model.settings.t(.intentErrorTransferGone))
        }
        return transfer
    }

    /// Şimdi Eşitle: `syncNow`'un yolu. Karşılaştırılmamış çiftte ana pencere öne gelir ve karşılaştırma gösterilir.
    static func syncNow(_ id: UUID, model: AppModel) async throws -> String {
        try await waitForEngines(model)
        let settings = model.settings
        guard let pair = model.syncPair(id) else { throw Failure(message: settings.t(.toastNoticeSyncPairGone)) }
        guard model.engineStates[.rclone]?.isRunning == true else { throw Failure(message: settings.t(.intentErrorNotRunning)) }
        let name = SyncPairEntity.name(of: pair)
        // Madde 527: duraklatılmış çalışma sürdürülür (sıraya girer).
        let resumes = model.pausedSyncRun(id) != nil && !model.syncUndoHolds.contains(id)
        if model.isSyncPairBusy(id), !resumes { return settings.t(.syncErrorRunning) }
        model.syncNow(id)
        return settings.t(pair.isReady || resumes ? .intentSyncQueued : .intentSyncCompare, name)
    }

    /// Finder'da Bağla: `mountNow`'un yolu. Bağlanamazsa uyarı ana pencerede gösterilir.
    static func mount(_ name: String, model: AppModel) async throws -> String {
        try await waitForEngines(model)
        let settings = model.settings
        guard model.remotes.contains(where: { $0.name == name }) else { throw Failure(message: settings.t(.intentErrorConnectionGone)) }
        let shown = ShortcutInput.entityName(name)
        guard model.engineStates[.rclone]?.isRunning == true else { throw Failure(message: settings.t(.intentErrorNotRunning)) }
        if let volume = model.volume(name), !volume.isFailed { return settings.t(.intentAlreadyMounted, shown) }
        if await model.mountNow(name) { return settings.t(.intentMounted, shown) }
        model.presentMainWindow()
        throw Failure(message: settings.t(.intentErrorMountFailed, shown))
    }

    /// Bağlamayı Kaldır: birim satırındaki Bağlamayı Kaldır'ın yolu (`requestUnmount` / `unmountOrAsk`). Yüklenmeyi bekleyen
    /// dosya varsa ya da birim kullanımdaysa ana pencere öne gelir ve uygulama sorar.
    static func unmount(_ name: String, model: AppModel) async throws -> String {
        try await waitForEngines(model)
        let settings = model.settings
        let shown = ShortcutInput.entityName(name)
        guard let volume = model.volume(name) else { throw Failure(message: settings.t(.intentErrorNotMounted, shown)) }
        if volume.state == .mounted { await model.unmountOrAsk(name) } else { model.requestUnmount(name) }
        if model.volume(name) == nil { return settings.t(.intentUnmounted, shown) }
        model.presentMainWindow()
        return settings.t(.intentUnmountAsking, shown)
    }

    /// Alternatif Hızı Ayarla: menü çubuğundaki anahtarın yolu (`setAlternativeSpeed`). Motor gerekmez: başlamayan motorlar
    /// geçerli sınırları açılışta okur.
    static func setAlternativeSpeed(_ isOn: Bool, model: AppModel) async throws -> String {
        _ = await model.waitForLaunch(timeout: launchTimeout)
        model.setAlternativeSpeed(isOn)
        return model.settings.t(isOn ? .intentAltSpeedOnDone : .intentAltSpeedOffDone)
    }

    /// Uygulama kestirme için yeni açıldıysa motorlar başlayana kadar beklenir; hiçbiri çalışmıyorsa söylenir.
    static func waitForEngines(_ model: AppModel) async throws {
        guard await model.waitForLaunch(timeout: launchTimeout), !model.isTerminating,
              EngineKind.allCases.contains(where: { model.engineStates[$0]?.isRunning == true }) else {
            throw Failure(message: model.settings.t(.intentErrorNotRunning))
        }
    }
}

extension AppModel {
    /// Kestirmeden eklenen bir bağlantının sonucu.
    enum ShortcutAddOutcome: Equatable {
        case added, duplicate, inAddWindow, failed
    }

    /// Kullanıcının kendi seçtiği indirme klasörleri: varsayılan klasör ve etiket gruplarının klasörleri.
    var trustedDownloadFolders: [URL] {
        [settings.downloadDirectory] + settings.labelGroups.compactMap(\.folderURL) + settings.folderRules.map(\.folderURL)
    }

    /// Açılış bitene kadar bekler (gerekirse açılışı başlatır). - Returns: Süre dolmadan bitti.
    func waitForLaunch(timeout: Duration) async -> Bool {
        if !launchFinished { Task { await launch() } }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !launchFinished {
            guard clock.now < deadline, !isTerminating else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Kestirmenin bağlantısı Finder'dan açılan bir bağlantı gibi eklenir (`open` ile aynı kurallar): ana pencere öne gelir,
    /// kenar çubuğunda seçili etiket ve grubun klasörü uygulanır, "Ekleme penceresini göster" açıksa magnet bağlantıları
    /// ekleme penceresine gider; öbürleri `add` ile (klasör izni, ad denetimi, karantina ve yineleme denetimiyle) eklenir.
    func addFromShortcut(_ link: ClassifiedLink, folder: URL?) async -> ShortcutAddOutcome {
        presentMainWindow()
        let label = currentSidebarLabel
        if link.kind == .magnet, settings.showAddTorrentWindow {
            return beginAddTorrents([link], folder: folder).isEmpty ? .inAddWindow : .failed
        }
        // Klasör verilmediyse ve etiketin klasörü yoksa indirme klasörü kuralları (madde 71) uygulanır.
        let chosen = folder ?? downloadFolder(forLabel: label)
        let directory = chosen ?? settings.downloadDirectory
        let summary = await addCounting([link], directory: directory, labels: label.map { [$0] } ?? [], followsRules: chosen == nil)
        if summary.added > 0 { return .added }
        if summary.duplicates > 0 { return .duplicate }
        return .failed
    }
}
