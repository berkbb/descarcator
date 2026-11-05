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
        let settings = model.settings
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
            return settings.t(.intentUploadChoose)
        }
        switch await model.uploadFromOtherApp(items, toRemote: remote.name, folder: folder) {
        case .started(let count): return settings.t(.toastUploadAdded, count)
        case .asking: return settings.t(.intentUploadAsking)
        case .nothingStarted: return settings.t(.intentUploadNothing)
        case .noConnection:
            model.beginUploadTarget(items, folder: folder)
            return settings.t(.intentUploadChoose)
        case .folderFailed(let message): throw Failure(message: settings.t(.intentErrorUploadFolder, message))
        }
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
