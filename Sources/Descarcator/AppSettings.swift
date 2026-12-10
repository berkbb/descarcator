// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation
import Observation
import SwiftUI

/// Açık, koyu veya sistemi izleyen (otomatik) görünüm.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var titleKey: LKey {
        switch self {
        case .system: .appearanceSystem
        case .light: .appearanceLight
        case .dark: .appearanceDark
        }
    }

    var systemImage: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Kullanıcı tercihleri (UserDefaults) ve yerelleştirilmiş metinler için tek kaynak.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private enum Key {
        static let language = "language"
        static let appearance = "appearance"
        static let notifyOnFinish = "notifyOnFinish"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let showDockProgress = "showDockProgress"
        static let showDockSpeed = "showDockSpeed"
        static let showMenuBarSpeed = "showMenuBarSpeed"
        static let preventSleep = "preventSleep"
        static let keepDisplayAwake = "keepDisplayAwake"
        static let pauseOnCriticalBattery = "pauseOnCriticalBattery"
        static let confirmQuit = "confirmQuit"
        static let holdToQuit = "holdToQuit"
        static let downloadDirectory = "downloadDirectory"
        static let maxActiveDownloads = "maxActiveDownloads"
        static let connectionsPerServer = "connectionsPerServer"
        static let downloadLimitKB = "downloadLimitKB"
        static let uploadLimitKB = "uploadLimitKB"
        static let seedRatioEnabled = "seedRatioEnabled"
        static let seedRatioLimit = "seedRatioLimit"
        static let peerPort = "peerPort"
        static let portForwarding = "portForwarding"
        static let dht = "dht"
        static let pex = "pex"
        static let lpd = "lpd"
        static let encryption = "encryption"
        static let rcloneConfigPath = "rcloneConfigPath"
        static let rcloneEncryptConfig = "rcloneEncryptConfig"
        static let customEnginePaths = "customEnginePaths"
        static let remoteStartFolders = "remoteStartFolders"
        static let confirmDisconnect = "confirmDisconnect"
        static let discoverNearbyServers = "discoverNearbyServers"
        static let keepRemoteVersions = "keepRemoteVersions"
        static let mountFolderPath = "mountFolderPath"
        static let mountCachePath = "mountCachePath"
        static let mountReadOnly = "mountReadOnly"
        static let mountCacheMaxAgeDays = "mountCacheMaxAgeDays"
        static let mountCacheMaxSizeGB = "mountCacheMaxSizeGB"
        static let remountAtLaunch = "remountAtLaunch"
        static let mountedVolumes = "mountedVolumes"
        static let notifyVolumes = "notifyVolumes"
        static let mountSkipDotFiles = "mountSkipDotFiles"
        static let reopenLastConnection = "reopenLastConnection"
        static let lastConnection = "lastConnection"
        static let lastConnectionPath = "lastConnectionPath"
        static let lastConnectionShown = "lastConnectionShown"
        static let connectionHistory = "connectionHistory"
        static let lastBrowserWindows = "lastBrowserWindows"
        static let unsandboxedEngines = "unsandboxedEngines"
        static let startAddedTorrents = "startAddedTorrents"
        static let showAddTorrentWindow = "showAddTorrentWindow"
        static let idleSeedingEnabled = "idleSeedingEnabled"
        static let idleSeedingMinutes = "idleSeedingMinutes"
        static let removeFinishedSeeding = "removeFinishedSeeding"
        static let seedQueueEnabled = "seedQueueEnabled"
        static let seedQueueSize = "seedQueueSize"
        static let stalledQueueEnabled = "stalledQueueEnabled"
        static let stalledMinutes = "stalledMinutes"
        static let peerPortRandomOnStart = "peerPortRandomOnStart"
        static let utpEnabled = "utpEnabled"
        static let peerLimitGlobal = "peerLimitGlobal"
        static let peerLimitPerTorrent = "peerLimitPerTorrent"
        static let blocklistEnabled = "blocklistEnabled"
        static let blocklistURL = "blocklistURL"
        static let blocklistWeekly = "blocklistWeekly"
        static let blocklistLastUpdate = "blocklistLastUpdate"
        static let extraTrackers = "extraTrackers"
        static let recentDownloadFolders = "recentDownloadFolders"
        static let incompleteDirectoryPath = "incompleteDirectoryPath"
        static let browserShowsHiddenFiles = "browserShowsHiddenFiles"
        static let transferExclusionsEnabled = "transferExclusionsEnabled"
        static let transferExclusionPatterns = "transferExclusionPatterns"
        static let uploadSymlinks = "uploadSymlinks"
        static let altSpeedEnabled = "altSpeedEnabled"
        static let altDownloadLimitKB = "altDownloadLimitKB"
        static let altUploadLimitKB = "altUploadLimitKB"
        static let altSpeedScheduled = "altSpeedScheduled"
        static let altSpeedDays = "altSpeedDays"
        static let altSpeedStart = "altSpeedStart"
        static let altSpeedEnd = "altSpeedEnd"
        static let useSystemProxy = "useSystemProxy"
        static let aria2ConnectTimeout = "aria2ConnectTimeout"
        static let aria2Timeout = "aria2Timeout"
        static let aria2MaxTries = "aria2MaxTries"
        static let aria2RetryWait = "aria2RetryWait"
        static let rcloneConnectTimeout = "rcloneConnectTimeout"
        static let rcloneTimeout = "rcloneTimeout"
        static let rcloneRetries = "rcloneRetries"
        static let rcloneLowLevelRetries = "rcloneLowLevelRetries"
        static let rcloneRetrySleep = "rcloneRetrySleep"
        static let verboseEngineLogs = "verboseEngineLogs"
        static let labelGroups = "labelGroups"
        static let transferSortKey = "transferSortKey"
        static let transferSortAscending = "transferSortAscending"
        static let compactRows = "compactRows"
        static let showPieceBar = "showPieceBar"
        static let watchFolderPath = "watchFolderPath"
        static let trashAddedTorrentFiles = "trashAddedTorrentFiles"
        static let verifyAfterDownload = "verifyAfterDownload"
        static let resumeInterruptedAtLaunch = "resumeInterruptedAtLaunch"
        static let finishSound = "finishSound"
        static let extractArchivesWhenDone = "extractArchivesWhenDone"
        static let revealAfterDownload = "revealAfterDownload"
        static let confirmDropUploads = "confirmDropUploads"
        static let sameNameDefault = "sameNameDefault"
        static let trashUploadedAfterVerify = "trashUploadedAfterVerify"
        static let folderRulesEnabled = "folderRulesEnabled"
        static let folderRules = "folderRules"
        static let keepTransferHistory = "keepTransferHistory"
        static let keyboardShortcuts = "keyboardShortcuts"
        static let retentionRule = "retentionRule"
        static let serverRetentionConsent = "serverRetentionConsent"
        static let retentionVersionFolders = "retentionVersionFolders"
        static let syncBackupsOutOfTimeMachine = "syncBackupsOutOfTimeMachine"
        static let syncReminderDays = "syncReminderDays"
        static let engineBackgroundPriority = "engineBackgroundPriority"
        static let ejectWhenDoneDisks = "ejectWhenDoneDisks"
        static let sleepWhileSeeding = "sleepWhileSeeding"
        static let ejectStopsSeeding = "ejectStopsSeeding"
        static let queueHeld = "queueHeld"
        /// Uygulama güncellemeleri (Verificator'dan uyarlandı).
        static let checkUpdatesAtLaunch = "checkUpdatesAtLaunch"
        static let updateConsentAsked = "updateConsentAsked"
        /// Madde 499: bir tercih değildir, `all`'da yoktur (`storedScheduledPause`).
        static let scheduledPause = "scheduledPause"
        /// Madde 517: `scheduledPause` gibi bir tercih değildir (`storedScheduledResume`).
        static let scheduledResume = "scheduledResume"
        /// Uygulama içi motor güncellemesinin yedek yere kurduğu kopyaların kaydı: `scheduledPause` gibi bir tercih
        /// değildir (`managedEngine`).
        static let managedEngines = "managedEngines"
        static let all = [
            language, appearance, notifyOnFinish, showMenuBarIcon, showDockProgress, showDockSpeed, showMenuBarSpeed, preventSleep,
            keepDisplayAwake, pauseOnCriticalBattery, queueHeld, confirmQuit, holdToQuit, downloadDirectory, maxActiveDownloads, connectionsPerServer, downloadLimitKB, uploadLimitKB, seedRatioEnabled,
            seedRatioLimit, peerPort, portForwarding, dht, pex, lpd, encryption, rcloneConfigPath, rcloneEncryptConfig,
            customEnginePaths, remoteStartFolders, confirmDisconnect, discoverNearbyServers, keepRemoteVersions,
            mountFolderPath, mountCachePath, mountReadOnly, mountCacheMaxAgeDays, mountCacheMaxSizeGB, remountAtLaunch,
            mountedVolumes, notifyVolumes, mountSkipDotFiles, reopenLastConnection, lastConnection, lastConnectionPath,
            lastConnectionShown, connectionHistory, lastBrowserWindows, unsandboxedEngines, startAddedTorrents, showAddTorrentWindow,
            idleSeedingEnabled, idleSeedingMinutes, removeFinishedSeeding, seedQueueEnabled, seedQueueSize, stalledQueueEnabled,
            stalledMinutes, peerPortRandomOnStart, utpEnabled, peerLimitGlobal, peerLimitPerTorrent, blocklistEnabled, blocklistURL,
            blocklistWeekly, blocklistLastUpdate, extraTrackers, recentDownloadFolders, incompleteDirectoryPath, browserShowsHiddenFiles,
            transferExclusionsEnabled, transferExclusionPatterns, uploadSymlinks, altSpeedEnabled, altDownloadLimitKB, altUploadLimitKB,
            altSpeedScheduled, altSpeedDays, altSpeedStart, altSpeedEnd, useSystemProxy,
            aria2ConnectTimeout, aria2Timeout, aria2MaxTries, aria2RetryWait, rcloneConnectTimeout, rcloneTimeout, rcloneRetries,
            rcloneLowLevelRetries, rcloneRetrySleep, verboseEngineLogs, labelGroups, transferSortKey, transferSortAscending,
            compactRows, showPieceBar, watchFolderPath, trashAddedTorrentFiles, verifyAfterDownload, finishSound,
            extractArchivesWhenDone, folderRulesEnabled, folderRules, keepTransferHistory, keyboardShortcuts, retentionRule, serverRetentionConsent,
            retentionVersionFolders, syncBackupsOutOfTimeMachine, syncReminderDays, engineBackgroundPriority, ejectWhenDoneDisks, sleepWhileSeeding,
            ejectStopsSeeding, resumeInterruptedAtLaunch, revealAfterDownload, confirmDropUploads, sameNameDefault, trashUploadedAfterVerify,
            checkUpdatesAtLaunch, updateConsentAsked,
        ]
    }

    /// Ayarlarda sunulan sınırlar.
    static let activeDownloadRange = 1...20
    static let connectionsRange = 1...16
    static let speedLimitRange = 0...1_000_000
    static let peerPortRange = 1024...65535

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let strings: StringTable

    var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Key.language)
            applySystemLanguage()
        }
    }
    var appearance: AppAppearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: Key.appearance)
            applyAppearance()
        }
    }
    /// İndirme bitince ya da hata verince macOS bildirimi.
    var notifyOnFinish: Bool { didSet { defaults.set(notifyOnFinish, forKey: Key.notifyOnFinish) } }
    /// Menü çubuğu simgesi. Açıkken son pencere kapanınca uygulama (ve torrent gönderimi) çalışmayı sürdürür.
    var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: Key.showMenuBarIcon) } }
    /// Dock simgesinde toplam ilerleme ve etkin aktarım sayısı.
    var showDockProgress: Bool { didSet { defaults.set(showDockProgress, forKey: Key.showDockProgress) } }
    /// Dock simgesinde ve menü çubuğunda canlı indirme/yükleme hızı.
    var showDockSpeed: Bool { didSet { defaults.set(showDockSpeed, forKey: Key.showDockSpeed) } }
    var showMenuBarSpeed: Bool { didSet { defaults.set(showMenuBarSpeed, forKey: Key.showMenuBarSpeed) } }
    /// Aktarım sürerken Mac boşta uyumasın (`caffeinate -i` karşılığı); gönderim (seeding) uyanık tutmaz.
    var preventSleep: Bool { didSet { defaults.set(preventSleep, forKey: Key.preventSleep) } }
    /// Uyku engeli tutulurken ekran da açık kalsın (`caffeinate -d` karşılığı); varsayılan kapalı. Eski sürümlerde anahtar
    /// yoktur: kapalı sayılır.
    var keepDisplayAwake: Bool { didSet { defaults.set(keepDisplayAwake, forKey: Key.keepDisplayAwake) } }
    /// Pil kritik seviyedeyken (pille çalışırken %10'un altında) aktarımlar duraklasın ve sıradan yeni aktarım başlamasın
    /// (madde 445); varsayılan açık. Eski sürümlerde anahtar yoktur: açık sayılır.
    var pauseOnCriticalBattery: Bool { didSet { defaults.set(pauseOnCriticalBattery, forKey: Key.pauseOnCriticalBattery) } }
    /// Etkin aktarım varken çıkmadan önce sor.
    var confirmQuit: Bool { didSet { defaults.set(confirmQuit, forKey: Key.confirmQuit) } }
    /// Chrome'daki gibi: ⌘Q yaklaşık bir saniye basılı tutulunca çıkılır (basılı tutmak onay sayılır). Kapalıyken ⌘Q, Çık
    /// menü öğesi gibi davranır.
    var holdToQuit: Bool { didSet { defaults.set(holdToQuit, forKey: Key.holdToQuit) } }
    /// Yeni indirmelerin varsayılan klasörü.
    var downloadDirectory: URL { didSet { defaults.set(downloadDirectory.path, forKey: Key.downloadDirectory) } }
    /// Açılışta GitHub'daki son sürüm sorulur (varsayılan kapalı: kullanıcı açmadıkça uygulama kendiliğinden GitHub'a
    /// bağlanmaz). `updateConsentAsked`: kullanıcı bu seçeneği kendisi değiştirdi (Verificator'daki gibi saklanır).
    var checkUpdatesAtLaunch: Bool { didSet { defaults.set(checkUpdatesAtLaunch, forKey: Key.checkUpdatesAtLaunch) } }
    var updateConsentAsked: Bool { didSet { defaults.set(updateConsentAsked, forKey: Key.updateConsentAsked) } }
    /// Kuyruk bekletiliyor (madde 105, Copiator `queueHeld`): sıradaki aktarımlar başlamaz, sürenler sürer. Kalıcıdır.
    var queueHeld: Bool { didSet { defaults.set(queueHeld, forKey: Key.queueHeld) } }
    /// Sonra Duraklat'ın zamanı ve hedefleri (madde 499): çıkışta kaybolmasın diye saklanır (`AppModel.scheduledPause`'un
    /// kopyası). Bir tercih değildir: `Key.all`'da yoktur, Tüm Ayarları Sıfırla silmez, dışa aktarılmaz ve tanılama raporunda
    /// aktarım kimlikleri görünmez. Okunamayan değer yok sayılır.
    var storedScheduledPause: ScheduledPause? {
        get { storedSchedule(Key.scheduledPause) }
        set { storeSchedule(newValue, Key.scheduledPause) }
    }
    /// Sonra Sürdür'ün zamanı ve hedefleri (madde 517): `storedScheduledPause` ile aynı biçim ve aynı kurallar.
    var storedScheduledResume: ScheduledPause? {
        get { storedSchedule(Key.scheduledResume) }
        set { storeSchedule(newValue, Key.scheduledResume) }
    }

    /// Uygulama içi güncellemenin, paket değiştirilemediğinde `<destek>/engine` klasörüne kurduğu motor kopyasının kaydı
    /// (sürüm ve SHA-256; kopya yalnızca özeti bu kayıtla aynıyken çalıştırılır). Bir tercih değildir: `Key.all`'da
    /// yoktur, Tüm Ayarları Sıfırla silmez, dışa aktarılmaz. Okunamayan değer yok sayılır.
    func managedEngine(_ kind: EngineKind) -> ManagedEngine? {
        guard let stored = defaults.dictionary(forKey: Key.managedEngines)?[kind.rawValue] as? [String: String],
              let version = stored["version"], let digest = stored["sha256"], !version.isEmpty, !digest.isEmpty else { return nil }
        return ManagedEngine(version: version, sha256: digest)
    }

    func setManagedEngine(_ value: ManagedEngine?, for kind: EngineKind) {
        var stored = defaults.dictionary(forKey: Key.managedEngines) ?? [:]
        stored[kind.rawValue] = value.map { ["version": $0.version, "sha256": $0.sha256] }
        if stored.isEmpty { defaults.removeObject(forKey: Key.managedEngines) } else { defaults.set(stored, forKey: Key.managedEngines) }
    }

    private func storedSchedule(_ key: String) -> ScheduledPause? {
        guard let stored = defaults.dictionary(forKey: key), let seconds = stored["date"] as? Double,
              seconds.isFinite else { return nil }
        let targets = (stored["targets"] as? [String]).map { Set($0.compactMap(TransferID.init(string:))) }
        return ScheduledPause(date: Date(timeIntervalSince1970: seconds), targets: targets)
    }

    private func storeSchedule(_ value: ScheduledPause?, _ key: String) {
        guard let value else {
            defaults.removeObject(forKey: key)
            return
        }
        var stored: [String: Any] = ["date": value.date.timeIntervalSince1970]
        if let targets = value.targets { stored["targets"] = targets.map(\.description).sorted() }
        defaults.set(stored, forKey: key)
    }
    /// Aynı anda en çok kaç indirme (her motorda ayrı uygulanır).
    var maxActiveDownloads: Int { didSet { defaults.set(maxActiveDownloads, forKey: Key.maxActiveDownloads) } }
    /// aria2: bir sunucuya en çok bağlantı (dosya parçalara bölünür).
    var connectionsPerServer: Int { didSet { defaults.set(connectionsPerServer, forKey: Key.connectionsPerServer) } }
    /// KB/sn (1000 bayt); 0 sınırsız. Her motora ayrı uygulanır.
    var downloadLimitKB: Int { didSet { defaults.set(downloadLimitKB, forKey: Key.downloadLimitKB) } }
    var uploadLimitKB: Int { didSet { defaults.set(uploadLimitKB, forKey: Key.uploadLimitKB) } }
    /// Alternatif hız kipi (madde 14, "kaplumbağa"): açıkken kendi sınırları (KB/sn, en az 1) normal sınırların yerine
    /// geçer. Zamanlama açıksa kip başlangıçta açılır, bitişte kapanır; arada elle değiştirilebilir (Transmission'daki gibi).
    var altSpeedEnabled: Bool { didSet { defaults.set(altSpeedEnabled, forKey: Key.altSpeedEnabled) } }
    var altDownloadLimitKB: Int { didSet { defaults.set(altDownloadLimitKB, forKey: Key.altDownloadLimitKB) } }
    var altUploadLimitKB: Int { didSet { defaults.set(altUploadLimitKB, forKey: Key.altUploadLimitKB) } }
    var altSpeedScheduled: Bool { didSet { defaults.set(altSpeedScheduled, forKey: Key.altSpeedScheduled) } }
    /// Zamanlamanın günleri (Transmission'ın bit maskesi: Pazar 1 … Cumartesi 64) ve saatleri (gece yarısından dakika).
    var altSpeedDays: Int { didSet { defaults.set(altSpeedDays, forKey: Key.altSpeedDays) } }
    var altSpeedStart: Int { didSet { defaults.set(altSpeedStart, forKey: Key.altSpeedStart) } }
    var altSpeedEnd: Int { didSet { defaults.set(altSpeedEnd, forKey: Key.altSpeedEnd) } }

    /// macOS'in vekil sunucu ayarları motorlara verilir (madde 48; varsayılan açık, Safari gibi).
    var useSystemProxy: Bool { didSet { defaults.set(useSystemProxy, forKey: Key.useSystemProxy) } }

    /// Ayrıntılı motor günlüğü (madde 51; varsayılan kapalı): motorlar ayrıntılı düzeyde çalışır, arındırılmış satırlar
    /// uygulamanın günlük klasörüne yazılır. Değişince motorlar boşaldıklarında yeniden başlar.
    var verboseEngineLogs: Bool { didSet { defaults.set(verboseEngineLogs, forKey: Key.verboseEngineLogs) } }

    /// Etiket grupları (madde 21): etiket ve isteğe bağlı indirme klasörü. Ayarlar sıfırlanınca da kalır (kullanıcının
    /// verisidir; aktarımların etiketleri de kalır).
    var labelGroups: [LabelGroup] { didSet { defaults.set(LabelGroup.encode(labelGroups), forKey: Key.labelGroups) } }

    /// Listenin sıralaması (madde 26; varsayılan liste sırası).
    var transferSortKey: TransferSortKey { didSet { defaults.set(transferSortKey.rawValue, forKey: Key.transferSortKey) } }
    var transferSortAscending: Bool { didSet { defaults.set(transferSortAscending, forKey: Key.transferSortAscending) } }
    /// Sık satırlar: tek satırlık ad, durum ve ince ilerleme çubuğu.
    var compactRows: Bool { didSet { defaults.set(compactRows, forKey: Key.compactRows) } }
    /// Bitmemiş torrentlerin satırında parça çubuğu (normal satırlarda).
    var showPieceBar: Bool { didSet { defaults.set(showPieceBar, forKey: Key.showPieceBar) } }

    /// İzleme klasörü (madde 19; nil kapalı): klasöre konan .torrent dosyalarını uygulama ekler (daemon'un `watch-dir`'i
    /// her zaman kapalıdır).
    var watchFolderPath: String? { didSet { defaults.set(watchFolderPath, forKey: Key.watchFolderPath) } }
    var watchFolder: URL? { watchFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    /// Eklenen .torrent dosyaları (kullanıcının açtığı ya da izleme klasörüne konan) eklenince Çöp Sepeti'ne taşınır
    /// (madde 27; varsayılan kapalı; hiçbir zaman silinmez).
    var trashAddedTorrentFiles: Bool { didSet { defaults.set(trashAddedTorrentFiles, forKey: Key.trashAddedTorrentFiles) } }
    /// İndirme bitince yerel veriyi doğrula (madde 24; varsayılan kapalı): torrentlerde `torrent-verify`, rclone'da özet ya
    /// da boyut karşılaştırması; aria2'de karşılaştırılacak özet yoktur.
    var verifyAfterDownload: Bool { didSet { defaults.set(verifyAfterDownload, forKey: Key.verifyAfterDownload) } }
    /// Uygulama kapanırken yarıda kalan rclone aktarımları açılışta sıraya geri girer (madde 108; varsayılan kapalı:
    /// duraklatılmış kalır ve Sürdür'ü bekler). Klasör eşitleme çalışmaları kendi zamanlamasıyla çalışır.
    var resumeInterruptedAtLaunch: Bool { didSet { defaults.set(resumeInterruptedAtLaunch, forKey: Key.resumeInterruptedAtLaunch) } }
    /// İndirme ya da gönderim bitince ses (madde 24; varsayılan kapalı): bildirimin sesidir, macOS'in Odak ve bildirim
    /// ayarları geçerlidir.
    var finishSound: Bool { didSet { defaults.set(finishSound, forKey: Key.finishSound) } }
    /// İndirme bitince arşivleri çıkar (madde 70; varsayılan kapalı): Arhivar kuruluysa onun Buraya Çıkar'ı, değilse türün
    /// varsayılan uygulaması.
    var extractArchivesWhenDone: Bool { didSet { defaults.set(extractArchivesWhenDone, forKey: Key.extractArchivesWhenDone) } }
    /// Biten bağlantı ve torrent indirmelerini Finder'da göster (madde 127; varsayılan kapalı): karantinadan sonra, "İndirince
    /// aç" seçilmemişse.
    var revealAfterDownload: Bool { didSet { defaults.set(revealAfterDownload, forKey: Key.revealAfterDownload) } }
    /// İndirme klasörü kuralları (madde 71; varsayılan kapalı, kural yok): dosya türüne ya da uzantısına göre varsayılan
    /// klasörün yerine geçen klasör. Kurallar ayarlar sıfırlanınca kalır (etiket grupları gibi), yalnızca kapanır.
    var folderRulesEnabled: Bool { didSet { defaults.set(folderRulesEnabled, forKey: Key.folderRulesEnabled) } }
    /// Aktarım geçmişi (madde 72; varsayılan açık): kapalıyken geçmişe hiçbir şey yazılmaz, var olan geçmiş görülür ve
    /// temizlenebilir.
    var keepTransferHistory: Bool { didSet { defaults.set(keepTransferHistory, forKey: Key.keepTransferHistory) } }
    var folderRules: [DownloadFolderRule] { didSet { defaults.set(DownloadFolderRules.encode(folderRules), forKey: Key.folderRules) } }
    /// Değiştirilen menü kısayolları (madde 121); yalnızca varsayılandan farklı olanlar saklanır.
    var shortcutBindings: ShortcutBindings { didSet { defaults.set(shortcutBindings.encoded(), forKey: Key.keyboardShortcuts) } }
    /// Eklemelerde uygulanan kurallar: ayar kapalıyken hiçbiri.
    var activeFolderRules: [DownloadFolderRule] { folderRulesEnabled ? folderRules : [] }

    var transferSort: TransferSort {
        get { TransferSort(key: transferSortKey, ascending: transferSortAscending) }
        set {
            transferSortKey = newValue.key
            transferSortAscending = newValue.ascending
        }
    }

    /// Zaman aşımları ve yeniden denemeler (madde 49; saniye). Varsayılanlar motorların önceki değerleridir.
    var aria2ConnectTimeout: Int { didSet { defaults.set(aria2ConnectTimeout, forKey: Key.aria2ConnectTimeout) } }
    var aria2Timeout: Int { didSet { defaults.set(aria2Timeout, forKey: Key.aria2Timeout) } }
    var aria2MaxTries: Int { didSet { defaults.set(aria2MaxTries, forKey: Key.aria2MaxTries) } }
    var aria2RetryWait: Int { didSet { defaults.set(aria2RetryWait, forKey: Key.aria2RetryWait) } }
    var rcloneConnectTimeout: Int { didSet { defaults.set(rcloneConnectTimeout, forKey: Key.rcloneConnectTimeout) } }
    var rcloneTimeout: Int { didSet { defaults.set(rcloneTimeout, forKey: Key.rcloneTimeout) } }
    var rcloneRetries: Int { didSet { defaults.set(rcloneRetries, forKey: Key.rcloneRetries) } }
    var rcloneLowLevelRetries: Int { didSet { defaults.set(rcloneLowLevelRetries, forKey: Key.rcloneLowLevelRetries) } }
    var rcloneRetrySleep: Int { didSet { defaults.set(rcloneRetrySleep, forKey: Key.rcloneRetrySleep) } }

    var aria2Timeouts: Aria2Timeouts {
        Aria2Timeouts(connectTimeout: aria2ConnectTimeout, timeout: aria2Timeout, maxTries: aria2MaxTries, retryWait: aria2RetryWait)
    }

    var rcloneTimeouts: RcloneTimeouts {
        RcloneTimeouts(connectTimeout: rcloneConnectTimeout, timeout: rcloneTimeout, retries: rcloneRetries,
                       lowLevelRetries: rcloneLowLevelRetries, retrySleep: rcloneRetrySleep)
    }

    /// Zaman aşımlarını motorların önceki değerlerine döndürür.
    func resetTimeouts() {
        let aria2 = Aria2Timeouts.standard
        aria2ConnectTimeout = aria2.connectTimeout
        aria2Timeout = aria2.timeout
        aria2MaxTries = aria2.maxTries
        aria2RetryWait = aria2.retryWait
        let rclone = RcloneTimeouts.standard
        rcloneConnectTimeout = rclone.connectTimeout
        rcloneTimeout = rclone.timeout
        rcloneRetries = rclone.retries
        rcloneLowLevelRetries = rclone.lowLevelRetries
        rcloneRetrySleep = rclone.retrySleep
    }

    var altSpeedSchedule: SpeedSchedule { SpeedSchedule(days: altSpeedDays, start: altSpeedStart, end: altSpeedEnd) }

    /// Normal sınırlar (bayt/sn).
    var normalLimits: SpeedLimits { SpeedLimits(downloadKB: downloadLimitKB, uploadKB: uploadLimitKB) }
    var alternativeLimits: SpeedLimits { SpeedLimits(downloadKB: altDownloadLimitKB, uploadKB: altUploadLimitKB) }
    /// Şu an geçerli sınırların tek kaynağı (aria2 ve rclone'a doğrudan, Transmission'a kip ve iki sınır olarak gider).
    var limitsInEffect: SpeedLimits {
        AlternativeSpeed.inEffect(normal: normalLimits, alternative: alternativeLimits, isOn: altSpeedEnabled)
    }
    /// Torrent gönderimi bu orana ulaşınca durur.
    /// Eklenen torrentler hemen başlar (Transmission'ın start-added-torrents'i; ekleme penceresinde varsayılan).
    var startAddedTorrents: Bool { didSet { defaults.set(startAddedTorrents, forKey: Key.startAddedTorrents) } }
    /// .torrent dosyaları ve magnet bağlantıları açılınca ekleme penceresi gösterilir (klasör, dosyalar, başlatma).
    var showAddTorrentWindow: Bool { didSet { defaults.set(showAddTorrentWindow, forKey: Key.showAddTorrentWindow) } }
    var seedRatioEnabled: Bool { didSet { defaults.set(seedRatioEnabled, forKey: Key.seedRatioEnabled) } }
    var seedRatioLimit: Double { didSet { defaults.set(seedRatioLimit, forKey: Key.seedRatioLimit) } }
    /// Gönderim bu kadar dakika boşta kalınca (veri giden eş yok) durur (madde 16).
    var idleSeedingEnabled: Bool { didSet { defaults.set(idleSeedingEnabled, forKey: Key.idleSeedingEnabled) } }
    var idleSeedingMinutes: Int { didSet { defaults.set(idleSeedingMinutes, forKey: Key.idleSeedingMinutes) } }
    /// Gönderimi sınırına ulaşıp duran torrent listeden kaldırılır; verisine dokunulmaz.
    var removeFinishedSeeding: Bool { didSet { defaults.set(removeFinishedSeeding, forKey: Key.removeFinishedSeeding) } }
    /// Aynı anda en çok kaç torrent gönderilir (gönderim sırası).
    var seedQueueEnabled: Bool { didSet { defaults.set(seedQueueEnabled, forKey: Key.seedQueueEnabled) } }
    var seedQueueSize: Int { didSet { defaults.set(seedQueueSize, forKey: Key.seedQueueSize) } }
    /// Bu kadar dakika veri alıp göndermeyen torrent sırada yer tutmaz (Transmission'ın varsayılanı: açık, 30 dk).
    var stalledQueueEnabled: Bool { didSet { defaults.set(stalledQueueEnabled, forKey: Key.stalledQueueEnabled) } }
    var stalledMinutes: Int { didSet { defaults.set(stalledMinutes, forKey: Key.stalledMinutes) } }
    var peerPort: Int { didSet { defaults.set(peerPort, forKey: Key.peerPort) } }
    /// Transmission her başladığında rastgele bir eş kapısı seçer (madde 17).
    var peerPortRandomOnStart: Bool { didSet { defaults.set(peerPortRandomOnStart, forKey: Key.peerPortRandomOnStart) } }
    var utpEnabled: Bool { didSet { defaults.set(utpEnabled, forKey: Key.utpEnabled) } }
    /// En çok eş bağlantısı: bütün torrentlerde ve torrent başına (yeni torrentlerin varsayılanı).
    var peerLimitGlobal: Int { didSet { defaults.set(peerLimitGlobal, forKey: Key.peerLimitGlobal) } }
    var peerLimitPerTorrent: Int { didSet { defaults.set(peerLimitPerTorrent, forKey: Key.peerLimitPerTorrent) } }
    /// Eş engelleme listesi (madde 20): açık mı, adresi (yalnızca https), haftalık güncelleme ve son başarılı güncelleme.
    var blocklistEnabled: Bool { didSet { defaults.set(blocklistEnabled, forKey: Key.blocklistEnabled) } }
    var blocklistURL: String { didSet { defaults.set(blocklistURL, forKey: Key.blocklistURL) } }
    var blocklistWeekly: Bool { didSet { defaults.set(blocklistWeekly, forKey: Key.blocklistWeekly) } }
    var blocklistLastUpdate: Date? { didSet { defaults.set(blocklistLastUpdate, forKey: Key.blocklistLastUpdate) } }
    /// Ek izleyiciler (madde 513): her açık torrente eklenen, doğrulanmış izleyici adresleri (`ExtraTrackers`).
    var extraTrackers: [String] { didSet { defaults.set(extraTrackers, forKey: Key.extraTrackers) } }
    /// Son kullanılan indirme klasörleri (madde 515): ekleme pencerelerinde seçilenler.
    var recentDownloadFolders: RecentFolders {
        didSet { defaults.set(recentDownloadFolders.paths, forKey: Key.recentDownloadFolders) }
    }
    var portForwarding: Bool { didSet { defaults.set(portForwarding, forKey: Key.portForwarding) } }
    var dht: Bool { didSet { defaults.set(dht, forKey: Key.dht) } }
    var pex: Bool { didSet { defaults.set(pex, forKey: Key.pex) } }
    var lpd: Bool { didSet { defaults.set(lpd, forKey: Key.lpd) } }
    var encryption: TransmissionConfiguration.Encryption { didSet { defaults.set(encryption.rawValue, forKey: Key.encryption) } }
    /// Torrentlerin indiği yarım indirme klasörü (madde 22); bitince kendi klasörlerine taşınırlar. nil: kapalı (varsayılan;
    /// hiçbir zaman kendiliğinden ~/Downloads'a ya da başka bir yere ayarlanmaz, kullanıcı seçer).
    var incompleteDirectoryPath: String? { didSet { defaults.set(incompleteDirectoryPath, forKey: Key.incompleteDirectoryPath) } }

    var incompleteDirectory: URL? {
        incompleteDirectoryPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Seçilen rclone yapılandırma dosyası; nil ise rclone'un varsayılanı (~/.config/rclone/rclone.conf).
    var rcloneConfigPath: String? { didSet { defaults.set(rcloneConfigPath, forKey: Key.rcloneConfigPath) } }
    /// rclone yapılandırması anahtar zincirindeki bir parolayla şifrelensin mi. nil: henüz sorulmadı (boş ya da yeni
    /// yapılandırma sormadan şifrelenir; bağlantı içeren düz metin dosya için bir kez sorulur).
    var rcloneEncryptConfig: Bool? { didSet { defaults.set(rcloneEncryptConfig, forKey: Key.rcloneEncryptConfig) } }
    /// Paketteki motor yerine kullanılacak çalıştırılabilir dosyalar.
    var customEnginePaths: [String: String] { didSet { defaults.set(customEnginePaths, forKey: Key.customEnginePaths) } }
    /// Kum havuzu kapatılan motorlar (madde 1; `EngineKind.rawValue`). Varsayılan: hepsi kum havuzunda. Finder birimleri
    /// rclone'un ayarını izler.
    var unsandboxedEngines: Set<String> { didSet { defaults.set(unsandboxedEngines.sorted(), forKey: Key.unsandboxedEngines) } }
    /// Yerel ağdaki sunucuları Bonjour ile bul (kullanıcı açar; macOS ilk taramada yerel ağ izni ister).
    var discoverNearbyServers: Bool { didSet { defaults.set(discoverNearbyServers, forKey: Key.discoverNearbyServers) } }
    /// Aktarım yokken de bağlantıyı kesmeden önce sor (Cyberduck ve Mountain Duck'taki gibi; varsayılan kapalı).
    var confirmDisconnect: Bool { didSet { defaults.set(confirmDisconnect, forKey: Key.confirmDisconnect) } }
    /// Bırakılan öğeleri yüklemeden önce sor (madde 128; varsayılan kapalı): herkese açık bir sunucuya yanlışlıkla bırakılan
    /// dosya geri alınamaz.
    var confirmDropUploads: Bool { didSet { defaults.set(confirmDropUploads, forKey: Key.confirmDropUploads) } }
    /// Aynı adlı öğeler sayfasında önceden seçili seçim (madde 110; varsayılan İkisini de tut, Copiator
    /// `defaultConflictPolicy`). Sayfa yine sorar; yerine koyma hiçbir zaman önceden seçilmez (okunursa İkisini de tut).
    var sameNameDefault: SameNameChoice { didSet { defaults.set(sameNameDefault.rawValue, forKey: Key.sameNameDefault) } }
    /// Yüklenen dosyaları doğrulanınca Çöp Sepeti'ne taşı (madde 114; varsayılan kapalı, açılırken onaylanır): dosyalar ve
    /// klasörler (`UploadFolderTrash`), yalnızca sunucudaki kopyanın özeti aynı çıkınca; hiçbir şey silinmez.
    var trashUploadedAfterVerify: Bool { didSet { defaults.set(trashUploadedAfterVerify, forKey: Key.trashUploadedAfterVerify) } }
    /// Sunucudaki bir dosyanın üzerine yazılırken (yükleme, düzenleme, sürüm geri yükleme) önceki sürüm
    /// ".descarcator-versions" klasöründe saklansın (Cyberduck ve Mountain Duck'taki sürüm saklama gibi; varsayılan kapalı:
    /// web barındırmada bu klasör web'den erişilebilir olabilir, eski PHP dosyaları çalıştırılabilir kalır).
    var keepRemoteVersions: Bool { didSet { defaults.set(keepRemoteVersions, forKey: Key.keepRemoteVersions) } }
    /// Saklanan sürümlerin ve eşitleme yedeklerinin tutma kuralı (madde 100; bütün kurallar kapalı varsayılan: hiçbir
    /// şey kaldırılmaz). Mac'te fazlası Çöp Sepeti'ne taşınır; sunucuda yalnızca `serverRetentionConsent`'teki bağlantılarda.
    var retentionRule: RetentionRule {
        didSet { defaults.set(try? JSONEncoder().encode(retentionRule), forKey: Key.retentionRule) }
    }
    /// Sunucuda kalıcı kaldırmaya onay verilen bağlantıların adları (madde 100; boş varsayılan). Onay olmadan sunucuda
    /// hiçbir sürüm ya da yedek kaldırılmaz; bağlantı silinince onayı da silinir.
    var serverRetentionConsent: Set<String> {
        didSet { defaults.set(serverRetentionConsent.sorted(), forKey: Key.serverRetentionConsent) }
    }
    /// Descarcator'ın sürüm sakladığı klasörler ("bağlantı:klasör", en yenisi önce, en çok
    /// `AppModel.retentionVersionFolderLimit`): düşürülen kuralın önizlemesi (madde 231) sürümleri bunlarda sayar.
    var retentionVersionFolders: [String] {
        didSet { defaults.set(retentionVersionFolders, forKey: Key.retentionVersionFolders) }
    }
    /// Mac'teki eşitleme yedekleri (`<destek>/SyncBackups`) Time Machine dışında tutulsun (madde 458; varsayılan kapalı:
    /// yedekler Time Machine'e de girer).
    var syncBackupsOutOfTimeMachine: Bool {
        didSet { defaults.set(syncBackupsOutOfTimeMachine, forKey: Key.syncBackupsOutOfTimeMachine) }
    }
    /// Madde 116: elle çalışan bir çift bu kadar gün başarıyla eşitlenmediyse hatırlatılır (`SyncReminder`); 0 kapalı.
    /// Eski sürümlerde anahtar yoktur: varsayılan 7 gün.
    var syncReminderDays: Int { didSet { defaults.set(syncReminderDays, forKey: Key.syncReminderDays) } }
    /// Madde 119: motorlar (aria2, transmission-daemon, rclone rcd) macOS'un arka plan sınıfında başlatılır
    /// (`Process.qualityOfService = .background`; disk G/Ç'si ve işlemci önceliği düşer). Yalnızca motorun bir sonraki
    /// başlatılışında geçerlidir; Finder birimleri etkilenmez. Varsayılan kapalı.
    var engineBackgroundPriority: Bool {
        didSet { defaults.set(engineBackgroundPriority, forKey: Key.engineBackgroundPriority) }
    }
    /// "Bitince diski çıkar" (madde 80; varsayılan hiçbiri): seçilen disklerin birim UUID'si → Finder'daki adı. Diske
    /// yazan aktarımlar bitince disk çıkarılır.
    var ejectWhenDoneDisks: [String: String] { didSet { defaults.set(ejectWhenDoneDisks, forKey: Key.ejectWhenDoneDisks) } }
    /// "Bitince Mac'i uyut" (madde 101) gönderen torrentleri beklemez (varsayılan kapalı: gönderim sürerken uyutulmaz).
    var sleepWhileSeeding: Bool { didSet { defaults.set(sleepWhileSeeding, forKey: Key.sleepWhileSeeding) } }
    /// Madde 493: "bitince çıkar" seçilen diskte gönderen torrentler diski tutmaz; diğer işler bitince durdurulur, disk çıkarılır.
    var ejectStopsSeeding: Bool { didSet { defaults.set(ejectStopsSeeding, forKey: Key.ejectStopsSeeding) } }
    /// Tarayıcı adı "." ile başlayan öğeleri de gösterir (madde 29; ⌘⇧.). Varsayılan açık: önceki sürümler hepsini
    /// gösteriyordu ve web barındırmada `.htaccess` gibi dosyalar görünür olmalı.
    var browserShowsHiddenFiles: Bool { didSet { defaults.set(browserShowsHiddenFiles, forKey: Key.browserShowsHiddenFiles) } }
    /// Klasör yüklemelerinde, indirmelerinde ve eşitlemelerinde adları atlanır (madde 40; varsayılan açık).
    var transferExclusionsEnabled: Bool { didSet { defaults.set(transferExclusionsEnabled, forKey: Key.transferExclusionsEnabled) } }
    /// Atlanan desenler (her biri bir ad ya da köke göre yol; `TransferExclusions`). Varsayılanlar `.DS_Store`, `._*`,
    /// macOS'in öbür üst veri adları ve `.git`.
    var transferExclusionPatterns: [String] {
        didSet { defaults.set(transferExclusionPatterns, forKey: Key.transferExclusionPatterns) }
    }
    /// İşlere verilen desenler (süzgeç kapalıysa boş).
    var activeTransferExclusions: [String] { transferExclusionsEnabled ? transferExclusionPatterns : [] }

    func resetTransferExclusions() { transferExclusionPatterns = TransferExclusions.defaultPatterns }

    /// Klasör yüklemelerinde yerel sembolik bağlar (madde 103; varsayılan atla, atlananlar sonuçta sayılır).
    var uploadSymlinks: SymlinkMode { didSet { defaults.set(uploadSymlinks.rawValue, forKey: Key.uploadSymlinks) } }

    /// Bağlantı adına göre tarayıcının açılışta gösterdiği klasör (rclone yapılandırmasına yazılmaz).
    var remoteStartFolders: [String: String] { didSet { defaults.set(remoteStartFolders, forKey: Key.remoteStartFolders) } }

    // MARK: Finder'da bağlanan birimler (madde 44, 45)

    /// Birimlerin bağlandığı klasör; nil ise `<destek>/Volumes.noindex`.
    var mountFolderPath: String? { didSet { defaults.set(mountFolderPath, forKey: Key.mountFolderPath) } }
    /// Birimlerin önbellek klasörü (yüklenmemiş değişiklikler de burada); nil ise `<destek>/VolumeCache.noindex`.
    var mountCachePath: String? { didSet { defaults.set(mountCachePath, forKey: Key.mountCachePath) } }
    /// Birimler yalnızca okunur bağlanır.
    var mountReadOnly: Bool { didSet { defaults.set(mountReadOnly, forKey: Key.mountReadOnly) } }
    /// Bu kadar gündür açılmayan dosyalar önbellekten çıkarılır.
    var mountCacheMaxAgeDays: Int { didSet { defaults.set(mountCacheMaxAgeDays, forKey: Key.mountCacheMaxAgeDays) } }
    /// Önbelleğin en büyük boyutu (GB); 0 sınırsız.
    var mountCacheMaxSizeGB: Int { didSet { defaults.set(mountCacheMaxSizeGB, forKey: Key.mountCacheMaxSizeGB) } }
    /// Açılışta, çıkarken bağlı olan birimler yeniden bağlanır.
    var remountAtLaunch: Bool { didSet { defaults.set(remountAtLaunch, forKey: Key.remountAtLaunch) } }
    /// Kullanıcının bağladığı ve kendisi kaldırmadığı birimler (bağlantı adı → bağlama noktası). Çıkışta silinmez: açılışta
    /// yeniden bağlanır; yollar ölü bağlamaların kurtarılmasında da kullanılır.
    var mountedVolumes: [String: String] { didSet { defaults.set(mountedVolumes, forKey: Key.mountedVolumes) } }
    /// Birim bağlanınca, kaldırılınca ya da önbellekten yükleme başarısız olunca bildirim.
    var notifyVolumes: Bool { didSet { defaults.set(notifyVolumes, forKey: Key.notifyVolumes) } }
    /// Birimlerden adı "." ile başlayan hiçbir dosya yüklenmez (`.htaccess` de). Kapalıyken yalnızca macOS'in ve
    /// uygulamaların kendileri için yazdığı adlar yüklenmez (`VolumeUploadFilter`). Varsayılan kapalı: web sunucularında
    /// `.htaccess`, `.well-known/`, `.user.ini` ve `.env` gerekir.
    var mountSkipDotFiles: Bool { didSet { defaults.set(mountSkipDotFiles, forKey: Key.mountSkipDotFiles) } }

    // MARK: Çalışma alanı ve geçmiş (madde 41, 52)

    /// Açılışta son bağlantı ve klasör yeniden açılır (Cyberduck'taki "çalışma alanını kaydet").
    var reopenLastConnection: Bool { didSet { defaults.set(reopenLastConnection, forKey: Key.reopenLastConnection) } }
    /// Tarayıcıda en son açık olan bağlantı ve klasör.
    var lastConnection: String? { didSet { defaults.set(lastConnection, forKey: Key.lastConnection) } }
    var lastConnectionPath: String? { didSet { defaults.set(lastConnectionPath, forKey: Key.lastConnectionPath) } }
    /// Çıkarken kenar çubuğunda bağlantı seçiliydi (tarayıcı gösteriliyordu).
    var lastConnectionShown: Bool { didSet { defaults.set(lastConnectionShown, forKey: Key.lastConnectionShown) } }
    /// Son açılan bağlantılar ve klasörler.
    var connectionHistory: ConnectionHistory {
        didSet { defaults.set(connectionHistory.propertyList, forKey: Key.connectionHistory) }
    }
    /// Çıkarken açık olan tarayıcı pencerelerinin bağlantısı ve klasörü, açıldıkları sırayla (madde 161).
    var lastBrowserWindows: [BrowserWindowPlace] {
        didSet { defaults.set(lastBrowserWindows.map(\.propertyList), forKey: Key.lastBrowserWindows) }
    }

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        strings = StringTable(bundle: bundle)
        language = AppLanguage(rawValue: defaults.string(forKey: Key.language) ?? "") ?? .tr
        appearance = AppAppearance(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system
        notifyOnFinish = defaults.object(forKey: Key.notifyOnFinish) as? Bool ?? true
        showMenuBarIcon = defaults.object(forKey: Key.showMenuBarIcon) as? Bool ?? true
        showDockProgress = defaults.object(forKey: Key.showDockProgress) as? Bool ?? true
        showDockSpeed = defaults.object(forKey: Key.showDockSpeed) as? Bool ?? true
        showMenuBarSpeed = defaults.object(forKey: Key.showMenuBarSpeed) as? Bool ?? true
        preventSleep = defaults.object(forKey: Key.preventSleep) as? Bool ?? true
        keepDisplayAwake = defaults.object(forKey: Key.keepDisplayAwake) as? Bool ?? false
        pauseOnCriticalBattery = defaults.object(forKey: Key.pauseOnCriticalBattery) as? Bool ?? true
        confirmQuit = defaults.object(forKey: Key.confirmQuit) as? Bool ?? true
        holdToQuit = defaults.object(forKey: Key.holdToQuit) as? Bool ?? true
        downloadDirectory = defaults.string(forKey: Key.downloadDirectory).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.systemDownloadsDirectory
        maxActiveDownloads = Self.clamp(defaults.object(forKey: Key.maxActiveDownloads) as? Int ?? 5, Self.activeDownloadRange)
        queueHeld = defaults.object(forKey: Key.queueHeld) as? Bool ?? false
        connectionsPerServer = Self.clamp(defaults.object(forKey: Key.connectionsPerServer) as? Int ?? 8, Self.connectionsRange)
        downloadLimitKB = Self.clamp(defaults.object(forKey: Key.downloadLimitKB) as? Int ?? 0, Self.speedLimitRange)
        uploadLimitKB = Self.clamp(defaults.object(forKey: Key.uploadLimitKB) as? Int ?? 0, Self.speedLimitRange)
        altSpeedEnabled = defaults.object(forKey: Key.altSpeedEnabled) as? Bool ?? false
        altDownloadLimitKB = Self.clamp(defaults.object(forKey: Key.altDownloadLimitKB) as? Int ?? AlternativeSpeed.defaultLimitKB,
                                        AlternativeSpeed.limitRange)
        altUploadLimitKB = Self.clamp(defaults.object(forKey: Key.altUploadLimitKB) as? Int ?? AlternativeSpeed.defaultLimitKB,
                                      AlternativeSpeed.limitRange)
        altSpeedScheduled = defaults.object(forKey: Key.altSpeedScheduled) as? Bool ?? false
        altSpeedDays = (defaults.object(forKey: Key.altSpeedDays) as? Int ?? SpeedSchedule.everyDay) & SpeedSchedule.everyDay
        altSpeedStart = Self.clamp(defaults.object(forKey: Key.altSpeedStart) as? Int ?? SpeedSchedule.defaultStart, SpeedSchedule.minuteRange)
        altSpeedEnd = Self.clamp(defaults.object(forKey: Key.altSpeedEnd) as? Int ?? SpeedSchedule.defaultEnd, SpeedSchedule.minuteRange)
        useSystemProxy = defaults.object(forKey: Key.useSystemProxy) as? Bool ?? false
        verboseEngineLogs = defaults.object(forKey: Key.verboseEngineLogs) as? Bool ?? false
        labelGroups = LabelGroup.decode(defaults.data(forKey: Key.labelGroups))
        transferSortKey = TransferSortKey(rawValue: defaults.string(forKey: Key.transferSortKey) ?? "") ?? .queue
        transferSortAscending = defaults.object(forKey: Key.transferSortAscending) as? Bool ?? true
        compactRows = defaults.object(forKey: Key.compactRows) as? Bool ?? false
        showPieceBar = defaults.object(forKey: Key.showPieceBar) as? Bool ?? true
        watchFolderPath = defaults.string(forKey: Key.watchFolderPath).flatMap { $0.hasPrefix("/") ? $0 : nil }
        trashAddedTorrentFiles = defaults.object(forKey: Key.trashAddedTorrentFiles) as? Bool ?? false
        verifyAfterDownload = defaults.object(forKey: Key.verifyAfterDownload) as? Bool ?? false
        resumeInterruptedAtLaunch = defaults.object(forKey: Key.resumeInterruptedAtLaunch) as? Bool ?? false
        finishSound = defaults.object(forKey: Key.finishSound) as? Bool ?? false
        extractArchivesWhenDone = defaults.object(forKey: Key.extractArchivesWhenDone) as? Bool ?? false
        revealAfterDownload = defaults.object(forKey: Key.revealAfterDownload) as? Bool ?? false
        folderRulesEnabled = defaults.object(forKey: Key.folderRulesEnabled) as? Bool ?? false
        folderRules = DownloadFolderRules.decode(defaults.data(forKey: Key.folderRules))
        keepTransferHistory = defaults.object(forKey: Key.keepTransferHistory) as? Bool ?? true
        shortcutBindings = ShortcutBindings.decode(defaults.data(forKey: Key.keyboardShortcuts))
        func stored(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int { Self.clamp(defaults.object(forKey: key) as? Int ?? fallback, range) }
        aria2ConnectTimeout = stored(Key.aria2ConnectTimeout, Aria2Timeouts.standard.connectTimeout, Aria2Timeouts.connectTimeoutRange)
        aria2Timeout = stored(Key.aria2Timeout, Aria2Timeouts.standard.timeout, Aria2Timeouts.timeoutRange)
        aria2MaxTries = stored(Key.aria2MaxTries, Aria2Timeouts.standard.maxTries, Aria2Timeouts.maxTriesRange)
        aria2RetryWait = stored(Key.aria2RetryWait, Aria2Timeouts.standard.retryWait, Aria2Timeouts.retryWaitRange)
        rcloneConnectTimeout = stored(Key.rcloneConnectTimeout, RcloneTimeouts.standard.connectTimeout, RcloneTimeouts.connectTimeoutRange)
        rcloneTimeout = stored(Key.rcloneTimeout, RcloneTimeouts.standard.timeout, RcloneTimeouts.timeoutRange)
        rcloneRetries = stored(Key.rcloneRetries, RcloneTimeouts.standard.retries, RcloneTimeouts.retriesRange)
        rcloneLowLevelRetries = stored(Key.rcloneLowLevelRetries, RcloneTimeouts.standard.lowLevelRetries, RcloneTimeouts.lowLevelRetriesRange)
        rcloneRetrySleep = stored(Key.rcloneRetrySleep, RcloneTimeouts.standard.retrySleep, RcloneTimeouts.retrySleepRange)
        startAddedTorrents = defaults.object(forKey: Key.startAddedTorrents) as? Bool ?? true
        showAddTorrentWindow = defaults.object(forKey: Key.showAddTorrentWindow) as? Bool ?? true
        seedRatioEnabled = defaults.object(forKey: Key.seedRatioEnabled) as? Bool ?? false
        seedRatioLimit = min(max(defaults.object(forKey: Key.seedRatioLimit) as? Double ?? 2, 0.1), 100)
        idleSeedingEnabled = defaults.object(forKey: Key.idleSeedingEnabled) as? Bool ?? false
        idleSeedingMinutes = Self.clamp(defaults.object(forKey: Key.idleSeedingMinutes) as? Int ?? 30,
                                        TransmissionConfiguration.Settings.idleRange)
        removeFinishedSeeding = defaults.object(forKey: Key.removeFinishedSeeding) as? Bool ?? false
        seedQueueEnabled = defaults.object(forKey: Key.seedQueueEnabled) as? Bool ?? false
        seedQueueSize = Self.clamp(defaults.object(forKey: Key.seedQueueSize) as? Int ?? 10, TransmissionConfiguration.Settings.queueRange)
        stalledQueueEnabled = defaults.object(forKey: Key.stalledQueueEnabled) as? Bool ?? true
        stalledMinutes = Self.clamp(defaults.object(forKey: Key.stalledMinutes) as? Int ?? 30, TransmissionConfiguration.Settings.stalledRange)
        peerPort = Self.clamp(defaults.object(forKey: Key.peerPort) as? Int ?? 51413, Self.peerPortRange)
        peerPortRandomOnStart = defaults.object(forKey: Key.peerPortRandomOnStart) as? Bool ?? false
        utpEnabled = defaults.object(forKey: Key.utpEnabled) as? Bool ?? true
        peerLimitGlobal = Self.clamp(defaults.object(forKey: Key.peerLimitGlobal) as? Int ?? 200,
                                     TransmissionConfiguration.Settings.peerLimitGlobalRange)
        peerLimitPerTorrent = Self.clamp(defaults.object(forKey: Key.peerLimitPerTorrent) as? Int ?? 50,
                                         TransmissionConfiguration.Settings.peerLimitPerTorrentRange)
        blocklistEnabled = defaults.object(forKey: Key.blocklistEnabled) as? Bool ?? false
        blocklistURL = String((defaults.string(forKey: Key.blocklistURL) ?? "").prefix(Blocklist.maxLength))
        blocklistWeekly = defaults.object(forKey: Key.blocklistWeekly) as? Bool ?? true
        checkUpdatesAtLaunch = defaults.object(forKey: Key.checkUpdatesAtLaunch) as? Bool ?? false
        updateConsentAsked = defaults.object(forKey: Key.updateConsentAsked) as? Bool ?? false
        blocklistLastUpdate = defaults.object(forKey: Key.blocklistLastUpdate) as? Date
        extraTrackers = ExtraTrackers.parse((defaults.stringArray(forKey: Key.extraTrackers) ?? []).joined(separator: "\n")).addresses
        recentDownloadFolders = RecentFolders(stored: defaults.stringArray(forKey: Key.recentDownloadFolders))
        incompleteDirectoryPath = defaults.string(forKey: Key.incompleteDirectoryPath).flatMap { $0.hasPrefix("/") ? $0 : nil }
        portForwarding = defaults.object(forKey: Key.portForwarding) as? Bool ?? true
        dht = defaults.object(forKey: Key.dht) as? Bool ?? true
        pex = defaults.object(forKey: Key.pex) as? Bool ?? true
        lpd = defaults.object(forKey: Key.lpd) as? Bool ?? true
        encryption = TransmissionConfiguration.Encryption(rawValue: defaults.object(forKey: Key.encryption) as? Int ?? 1) ?? .preferred
        rcloneConfigPath = defaults.string(forKey: Key.rcloneConfigPath)
        rcloneEncryptConfig = defaults.object(forKey: Key.rcloneEncryptConfig) as? Bool
        customEnginePaths = (defaults.dictionary(forKey: Key.customEnginePaths) as? [String: String]) ?? [:]
        unsandboxedEngines = Set((defaults.stringArray(forKey: Key.unsandboxedEngines) ?? []).filter { EngineKind(rawValue: $0) != nil })
        remoteStartFolders = (defaults.dictionary(forKey: Key.remoteStartFolders) as? [String: String]) ?? [:]
        confirmDisconnect = defaults.object(forKey: Key.confirmDisconnect) as? Bool ?? false
        confirmDropUploads = defaults.object(forKey: Key.confirmDropUploads) as? Bool ?? false
        sameNameDefault = SameNameChoice(rawValue: defaults.string(forKey: Key.sameNameDefault) ?? "")
            .flatMap { SameNameChoice.defaultChoices.contains($0) ? $0 : nil } ?? .keepBoth
        trashUploadedAfterVerify = defaults.object(forKey: Key.trashUploadedAfterVerify) as? Bool ?? false
        discoverNearbyServers = defaults.object(forKey: Key.discoverNearbyServers) as? Bool ?? false
        keepRemoteVersions = defaults.object(forKey: Key.keepRemoteVersions) as? Bool ?? false
        retentionRule = defaults.data(forKey: Key.retentionRule).flatMap { try? JSONDecoder().decode(RetentionRule.self, from: $0) } ?? .off
        serverRetentionConsent = Set(defaults.stringArray(forKey: Key.serverRetentionConsent) ?? [])
        retentionVersionFolders = defaults.stringArray(forKey: Key.retentionVersionFolders) ?? []
        syncBackupsOutOfTimeMachine = defaults.object(forKey: Key.syncBackupsOutOfTimeMachine) as? Bool ?? false
        syncReminderDays = SyncReminder.sanitized(defaults.object(forKey: Key.syncReminderDays) as? Int)
        engineBackgroundPriority = defaults.object(forKey: Key.engineBackgroundPriority) as? Bool ?? false
        ejectWhenDoneDisks = (defaults.dictionary(forKey: Key.ejectWhenDoneDisks) as? [String: String]) ?? [:]
        sleepWhileSeeding = defaults.object(forKey: Key.sleepWhileSeeding) as? Bool ?? false
        ejectStopsSeeding = defaults.object(forKey: Key.ejectStopsSeeding) as? Bool ?? false
        browserShowsHiddenFiles = defaults.object(forKey: Key.browserShowsHiddenFiles) as? Bool ?? true
        transferExclusionsEnabled = defaults.object(forKey: Key.transferExclusionsEnabled) as? Bool ?? true
        uploadSymlinks = defaults.string(forKey: Key.uploadSymlinks).flatMap(SymlinkMode.init(rawValue:)) ?? .skip
        transferExclusionPatterns = (defaults.stringArray(forKey: Key.transferExclusionPatterns)?.filter(TransferExclusions.isValid))
            ?? TransferExclusions.defaultPatterns
        mountFolderPath = defaults.string(forKey: Key.mountFolderPath)
        mountCachePath = defaults.string(forKey: Key.mountCachePath)
        mountReadOnly = defaults.object(forKey: Key.mountReadOnly) as? Bool ?? false
        mountCacheMaxAgeDays = Self.clamp(defaults.object(forKey: Key.mountCacheMaxAgeDays) as? Int ?? Self.defaultCacheMaxAgeDays,
                                          MountOptions.cacheMaxAgeRange)
        mountCacheMaxSizeGB = Self.clamp(defaults.object(forKey: Key.mountCacheMaxSizeGB) as? Int ?? Self.defaultCacheMaxSizeGB,
                                         MountOptions.cacheMaxSizeRange)
        remountAtLaunch = defaults.object(forKey: Key.remountAtLaunch) as? Bool ?? true
        mountedVolumes = (defaults.dictionary(forKey: Key.mountedVolumes) as? [String: String]) ?? [:]
        notifyVolumes = defaults.object(forKey: Key.notifyVolumes) as? Bool ?? true
        mountSkipDotFiles = defaults.object(forKey: Key.mountSkipDotFiles) as? Bool ?? false
        reopenLastConnection = defaults.object(forKey: Key.reopenLastConnection) as? Bool ?? true
        lastConnection = defaults.string(forKey: Key.lastConnection)
        lastConnectionPath = defaults.string(forKey: Key.lastConnectionPath)
        lastConnectionShown = defaults.object(forKey: Key.lastConnectionShown) as? Bool ?? false
        connectionHistory = ConnectionHistory(propertyList: defaults.array(forKey: Key.connectionHistory))
        lastBrowserWindows = BrowserWindowPlace.list(propertyList: defaults.array(forKey: Key.lastBrowserWindows))
    }

    /// Önbellek varsayılanları: 30 günde açılmayan dosyalar çıkarılır, en çok 10 GB.
    static let defaultCacheMaxAgeDays = 30
    static let defaultCacheMaxSizeGB = 10

    static var systemDownloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    func resetAll() {
        language = .tr
        appearance = .system
        notifyOnFinish = true
        showMenuBarIcon = true
        showDockProgress = true
        showDockSpeed = true
        showMenuBarSpeed = true
        preventSleep = true
        keepDisplayAwake = false
        pauseOnCriticalBattery = true
        confirmQuit = true
        holdToQuit = true
        downloadDirectory = Self.systemDownloadsDirectory
        maxActiveDownloads = 5
        queueHeld = false
        connectionsPerServer = 8
        downloadLimitKB = 0
        uploadLimitKB = 0
        altSpeedEnabled = false
        altDownloadLimitKB = AlternativeSpeed.defaultLimitKB
        altUploadLimitKB = AlternativeSpeed.defaultLimitKB
        altSpeedScheduled = false
        altSpeedDays = SpeedSchedule.everyDay
        altSpeedStart = SpeedSchedule.defaultStart
        altSpeedEnd = SpeedSchedule.defaultEnd
        useSystemProxy = false
        verboseEngineLogs = false
        resetTimeouts()
        startAddedTorrents = true
        showAddTorrentWindow = true
        seedRatioEnabled = false
        seedRatioLimit = 2
        idleSeedingEnabled = false
        idleSeedingMinutes = 30
        removeFinishedSeeding = false
        seedQueueEnabled = false
        seedQueueSize = 10
        stalledQueueEnabled = true
        stalledMinutes = 30
        peerPort = 51413
        peerPortRandomOnStart = false
        utpEnabled = true
        peerLimitGlobal = 200
        peerLimitPerTorrent = 50
        blocklistEnabled = false
        blocklistURL = ""
        blocklistWeekly = true
        blocklistLastUpdate = nil
        extraTrackers = []
        recentDownloadFolders = RecentFolders()
        checkUpdatesAtLaunch = false
        updateConsentAsked = false
        incompleteDirectoryPath = nil
        portForwarding = true
        dht = true
        pex = true
        lpd = true
        encryption = .preferred
        rcloneConfigPath = nil
        rcloneEncryptConfig = nil
        customEnginePaths = [:]
        unsandboxedEngines = []
        remoteStartFolders = [:]
        confirmDisconnect = false
        confirmDropUploads = false
        sameNameDefault = .keepBoth
        trashUploadedAfterVerify = false
        discoverNearbyServers = false
        keepRemoteVersions = false
        retentionRule = .off
        serverRetentionConsent = []
        retentionVersionFolders = []
        syncBackupsOutOfTimeMachine = false
        syncReminderDays = SyncReminder.defaultDays
        engineBackgroundPriority = false
        ejectWhenDoneDisks = [:]
        sleepWhileSeeding = false
        ejectStopsSeeding = false
        browserShowsHiddenFiles = true
        transferExclusionsEnabled = true
        transferExclusionPatterns = TransferExclusions.defaultPatterns
        uploadSymlinks = .skip
        mountFolderPath = nil
        mountCachePath = nil
        mountReadOnly = false
        mountCacheMaxAgeDays = Self.defaultCacheMaxAgeDays
        mountCacheMaxSizeGB = Self.defaultCacheMaxSizeGB
        remountAtLaunch = true
        notifyVolumes = true
        mountSkipDotFiles = false
        reopenLastConnection = true
        connectionHistory = ConnectionHistory()
        transferSortKey = .queue
        transferSortAscending = true
        compactRows = false
        showPieceBar = true
        watchFolderPath = nil
        trashAddedTorrentFiles = false
        verifyAfterDownload = false
        resumeInterruptedAtLaunch = false
        finishSound = false
        extractArchivesWhenDone = false
        revealAfterDownload = false
        folderRulesEnabled = false
        keepTransferHistory = true
        shortcutBindings = ShortcutBindings()
        // Bağlı birimlerin listesi (`mountedVolumes`) ve son bağlantı silinmez: birimler hâlâ bağlı olabilir; liste
        // kaldırılınca ve çıkışta güncellenir.
        // Özellik gözlemcileri değerleri yeniden yazdı; ilk kurulumdaki gibi hiçbir tercih kalmasın.
        // "AppleLanguages" en sonda silinir: dil atanırken yeniden yazılıyordu.
        // Etiket grupları da kalır (madde 21): aktarımların etiketleri silinmediği gibi grupların klasörleri de silinmez.
        // Klasör kuralları da kalır (madde 71); kurallar yukarıda kapatıldı.
        Key.all.filter { ![Key.mountedVolumes, Key.lastConnection, Key.lastConnectionPath, Key.lastConnectionShown, Key.lastBrowserWindows,
                           Key.labelGroups, Key.folderRules].contains($0) }
            .forEach(defaults.removeObject(forKey:))
        defaults.removeObject(forKey: "AppleLanguages")
    }

    // MARK: - Motor ayarları

    /// aria2'nin kendi alternatif kipi yoktur: şu an geçerli sınırlar (`limitsInEffect`) verilir.
    var aria2Settings: Aria2Configuration.Settings {
        let limits = limitsInEffect
        return Aria2Configuration.Settings(
            maxConcurrent: maxActiveDownloads, connectionsPerServer: connectionsPerServer,
            downloadLimit: limits.download, uploadLimit: limits.upload
        )
    }

    /// Transmission alternatif kipi kendisi uygular (`alt-speed-*`): normal sınırlar, alternatif sınırlar ve kip ayrı
    /// verilir; sonuç `limitsInEffect` ile aynıdır.
    var transmissionSettings: TransmissionConfiguration.Settings {
        TransmissionConfiguration.Settings(
            downloadQueueSize: maxActiveDownloads, downloadLimit: normalLimits.download,
            uploadLimit: normalLimits.upload, seedRatioLimit: seedRatioEnabled ? seedRatioLimit : nil,
            peerPort: peerPort, portForwarding: portForwarding, dht: dht, pex: pex, lpd: lpd, encryption: encryption,
            startAddedTorrents: startAddedTorrents, idleSeedingLimit: idleSeedingEnabled ? idleSeedingMinutes : nil,
            seedQueueSize: seedQueueEnabled ? seedQueueSize : nil, stalledMinutes: stalledQueueEnabled ? stalledMinutes : nil,
            utp: utpEnabled, peerLimitGlobal: peerLimitGlobal,
            peerLimitPerTorrent: peerLimitPerTorrent, blocklistURL: blocklistEnabled ? Blocklist.validatedURL(blocklistURL) : nil,
            altSpeedEnabled: altSpeedEnabled, altDownloadLimit: alternativeLimits.download, altUploadLimit: alternativeLimits.upload,
            extraTrackers: extraTrackers
        )
    }

    var rcloneConfigURL: URL {
        rcloneConfigPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? RcloneConfigLocation.defaultURL()
    }

    /// Ayarların UserDefaults anahtarları ve saklanan değerleri (madde 118: tanılama raporunun ayar bölümü).
    static var storedKeys: [String] { Key.all }
    func storedValue(_ key: String) -> Any? { defaults.object(forKey: key) }

    func customEnginePath(_ kind: EngineKind) -> String? { customEnginePaths[kind.rawValue] }

    /// Motor kum havuzunda mı çalışır (madde 1).
    func isSandboxed(_ kind: EngineKind) -> Bool { !unsandboxedEngines.contains(kind.rawValue) }

    func setSandboxed(_ sandboxed: Bool, for kind: EngineKind) {
        if sandboxed { unsandboxedEngines.remove(kind.rawValue) } else { unsandboxedEngines.insert(kind.rawValue) }
    }

    /// Bağlantının başlangıç klasörü ("" kök).
    func startFolder(for remote: String) -> String { RemotePath.normalized(remoteStartFolders[remote] ?? "") }

    func setStartFolder(_ path: String?, for remote: String) {
        let normalized = RemotePath.normalized(path ?? "")
        if normalized.isEmpty { remoteStartFolders.removeValue(forKey: remote) } else { remoteStartFolders[remote] = normalized }
    }

    func setCustomEnginePath(_ path: String?, for kind: EngineKind) {
        if let path, !path.isEmpty { customEnginePaths[kind.rawValue] = path } else { customEnginePaths.removeValue(forKey: kind.rawValue) }
    }

    /// Tüm pencerelere (Ayarlar ve Hakkında dahil) seçilen görünümü uygular.
    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    /// AppKit'in sistem menüleri bir sonraki açılışta seçilen dili kullansın.
    private func applySystemLanguage() {
        if language == .system {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([language.rawValue], forKey: "AppleLanguages")
        }
    }

    // MARK: - Yerelleştirme ve biçimlendirme

    var languageCode: String { language.resolvedCode() }
    var locale: Locale { Locale(identifier: languageCode) }

    func t(_ key: LKey) -> String {
        strings.string(key, language: languageCode)
    }

    func t(_ key: LKey, _ arguments: any CVarArg...) -> String {
        String(format: t(key), locale: locale, arguments: arguments)
    }

    /// "0 kB" (bazı dillerde "Zero kB" yazılırdı).
    func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    func speed(_ value: Int64) -> String {
        t(.speedFormat, bytes(value))
    }

    func date(_ value: Date?) -> String {
        guard let value else { return "" }
        return value.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }

    func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...1)).locale(locale))
    }

    func ratio(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)).locale(locale))
    }

    /// Kalan süre: "3 dk 12 sn", "1 sa 4 dk", "2 gün 3 sa".
    func duration(seconds: Int) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 86_400 ? [.days, .hours] : seconds >= 3600 ? [.hours, .minutes] : [.minutes, .seconds]
        return Duration.seconds(seconds).formatted(.units(allowed: units, width: .abbreviated).locale(locale))
    }

    func status(_ status: TransferStatus) -> String { t(status.titleKey) }

    /// Diski bekleyen aktarımın satırdaki metni (madde 67): "“USB” diski bekleniyor" ya da "Boş alan bekleniyor (gereken
    /// 2 GB, boş 1 GB)". Birim adı kullanıcınındır: `OpenSafety.visibleName` ile gösterilir.
    func diskWait(_ wait: DiskWait) -> String {
        let name = OpenSafety.visibleName(wait.volume.name)
        switch wait.reason {
        case .diskMissing: return t(.diskWaitMissing, name)
        case .notEnoughSpace:
            let free = bytes(wait.available ?? 0)
            // Madde 270: birim yer bildirdiği hâlde yazmadı; satır beklenen artışı söyler.
            if let more = wait.growthStillNeeded { return t(.diskWaitSpaceGrowth, bytes(more), free) }
            guard let needed = wait.needed else { return t(.diskWaitSpaceUnknown, name, free) }
            return t(.diskWaitSpace, bytes(needed), free)
        }
    }

    /// Bekleyen satırın ipucunun ve Ayrıntılar'ın açıklaması: birim yer bildirdiği hâlde yazmadıysa (madde 270) hatadaki
    /// boş alan ve sürmesi için gereken boş alan, yoksa "disk gelince ya da yer açılınca sürer".
    func diskWaitHelp(_ wait: DiskWait) -> String {
        guard wait.growthStillNeeded != nil, let atFailure = wait.freeAtFailure, let target = wait.freeToResume else { return t(.diskWaitHelp) }
        return t(.diskWaitSpaceRefusedHelp, bytes(atFailure), bytes(target))
    }

    func note(_ note: TransferNote) -> String {
        switch note {
        case .interrupted: t(.noteInterrupted)
        case .missingInEngine: t(.noteMissingInEngine)
        case .restartsCurrentFile: t(.noteRestartsCurrentFile)
        case .waitingForFolderAccess: t(.noteWaitingForFolderAccess)
        case .queuedToSeed: t(.noteQueuedToSeed)
        case .stalled: t(.noteStalled)
        case .pausedWhileWaitingForDisk: t(.notePausedWhileWaitingForDisk)
        case .checksumMismatch: t(.noteChecksumMismatch)
        case .noSpaceDespiteFreeSpace: t(.noteNoSpaceDespiteFreeSpace)
        case .tooLargeForFat: t(.noteTooLargeForFat)
        case .blockedByMacOS: t(.noteBlockedByMacOS)
        case .dataInTrash: t(.noteDataInTrash)
        case .folderNotCreated: t(.noteFolderNotCreated)
        case .folderNotWritable: t(.noteFolderNotWritable)
        case .dataPartlyInTrash: t(.noteDataPartlyInTrash)
        case .heldInQueue: t(.noteHeldInQueue)
        case .waitingForServer: t(.noteWaitingForServer)
        case .uploadSourceChanged: t(.noteUploadSourceChanged)
        case .fileNameTooLong: t(.noteFileNameTooLong)
        case .engineNotRunning: t(.noteEngineNotRunning)
        case .folderInAppData: t(.noteFolderInAppData)
        case .waitingForFileAccess: t(.noteWaitingForFileAccess)
        }
    }

    /// Seçilen klasöre neden yazılamayacağı (madde 129).
    func chosenFolderProblem(_ problem: FolderPrivacy.WriteProblem) -> String {
        switch problem {
        case .readOnlyVolume: t(.chosenFolderReadOnlyVolume)
        case .locked: t(.chosenFolderLocked)
        case .noPermission: t(.chosenFolderNoPermission)
        }
    }

    /// Motor hatasının kullanıcıya gösterilen açıklaması.
    func engineError(_ error: Error) -> String {
        switch error {
        case EngineError.notFound(let kind): t(.errorEngineNotFound, kind.displayName)
        case EngineError.launchFailed(let message): t(.errorEngineLaunch, OpenSafety.visibleName(message))
        case EngineError.notResponding(let message):
            message.isEmpty ? t(.errorEngineNotResponding) : t(.errorEngineNotResponding) + "\n" + OpenSafety.visibleName(message)
        case EngineError.invalidPath: t(.errorInvalidPath)
        case EngineError.sandboxUnavailable: t(.errorSandboxUnavailable)
        case EngineError.sandboxFailed(let message): t(.errorSandboxFailed, OpenSafety.visibleName(message))
        case RPCError.unauthorized: t(.errorUnauthorized)
        case RPCError.unreachable: t(.errorEngineUnreachable)
        case RPCError.engine(let message): OpenSafety.visibleName(message)
        case RPCError.http(let status): t(.errorHTTP, status)
        case RPCError.invalidResponse: t(.errorInvalidResponse)
        case RcloneConfigError.passwordMissing: t(.errorRclonePasswordMissing)
        case RcloneConfigError.keychainFailed: t(.errorKeychain)
        case RcloneConfigError.unsupportedPassword: t(.errorRclonePasswordCharacters)
        case ConnectionChangeError.transfersActive: t(.connectionRenameBusy)
        case ConnectionChangeError.mounted: t(.connectionMounted)
        case RemoteFileError.exists(let name): t(.errorRemoteExists, OpenSafety.visibleName(name))
        case RemoteFileError.tooLarge(let limit): t(.errorRemoteTooLarge, bytes(limit))
        case FilePromiseError.folder(let name): t(.dragOutFolderRefused, OpenSafety.visibleName(name))
        case FilePromiseError.timedOut(let seconds): t(.dragOutTimedOut, max(1, seconds / 60))
        case RemoteFileError.invalidName: t(.errorRemoteInvalidName)
        case RemoteFileError.controlCharacters: t(.errorRemoteNameControl)
        case ChecksumRetryError.notMovedToTrash(let name): t(.checksumRetryTrashFailed, OpenSafety.visibleName(name))
        case MetalinkAddError.refused(let name): t(.errorMetalinkRefused, OpenSafety.visibleName(name), MetalinkDocument.maxFiles)
        case MetalinkAddError.httpStatus(let name, let status): t(.errorMetalinkDownload, OpenSafety.visibleName(name), "HTTP \(status)")
        case MetalinkAddError.tooLarge(let name, let limit):
            t(.errorMetalinkDownload, OpenSafety.visibleName(name), t(.errorMetalinkTooLarge, bytes(Int64(limit))))
        case MetalinkAddError.unreachable(let name, let message):
            t(.errorMetalinkDownload, OpenSafety.visibleName(name), OpenSafety.visibleName(message))
        case MetalinkAddError.retryRefused(let name): t(.errorMetalinkRetry, OpenSafety.visibleName(name))
        case RcloneConfigError.encryptionFailed(let message):
            message.isEmpty ? t(.errorRcloneEncryption) : t(.errorRcloneEncryption) + "\n" + OpenSafety.visibleName(message)
        default: OpenSafety.visibleName(error.localizedDescription)
        }
    }

    /// Profilin menüde ve sayfada gösterilen adı.
    func profileName(_ profile: ConnectionProfile) -> String { profile.nameKey.map { t($0) } ?? profile.name }

    /// Alanın bu profildeki adı (ör. B2'de "Uygulama anahtarı kimliği").
    func fieldTitle(_ field: ConnectionField, in profile: ConnectionProfile) -> String { t(profile.titles[field] ?? field.titleKey) }

    func connectionProblem(_ problem: ConnectionDraft.Problem, profile: ConnectionProfile? = nil) -> String {
        switch problem {
        case .invalidName: t(.connectionProblemName)
        case .nameInUse: t(.connectionProblemNameInUse)
        case .missing(let field): t(.connectionProblemMissing, profile.map { fieldTitle(field, in: $0) } ?? t(field.titleKey))
        case .invalidPort: t(.connectionProblemPort)
        case .invalidURL: t(.connectionProblemURL)
        }
    }

    /// rclone yapılandırma sorusunun başlığı ve açıklaması. Bilinen sorular çevrilir; bilinmeyenlerde rclone'un kendi
    /// metni gösterilir (motor iletileri gibi).
    func setupQuestion(_ step: RcloneConfigStep) -> (title: String, detail: String?) {
        let lines = step.help.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Satır sonları korunur; her satırdaki gizli karakterler görünür yapılır.
        let rest = lines.dropFirst().map(OpenSafety.visibleName).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let engineDetail = rest.isEmpty ? nil : rest
        switch step.option {
        case "config_shared_client_id": return (t(.setupSharedClientID), t(.setupSharedClientIDDetail))
        case "client_id": return (t(.fieldClientID), nil)
        case "client_secret": return (t(.fieldClientSecret), nil)
        case "config_change_team_drive": return (t(.setupSharedDrive), nil)
        case "config_team_drive": return (t(.setupChooseSharedDrive), nil)
        case "config_type": return (t(.setupOneDriveType), nil)
        case "config_driveid": return (t(.setupChooseDrive), nil)
        // "Drive OK?" ardından rclone'un bulduğu drive'ın adı, türü ve adresi gelir.
        case "config_drive_ok": return (t(.setupDriveOK), engineDetail)
        case "config_site_url": return (t(.setupSiteURL), nil)
        case "config_sharepoint_url": return (t(.setupSharePointPath), nil)
        case "config_search_term": return (t(.setupSearchTerm), nil)
        case "config_site": return (t(.setupChooseSite), nil)
        case "config_driveid_fixed": return (t(.setupDriveID), nil)
        case "config_siteid": return (t(.setupSiteID), nil)
        case "config_refresh_token": return (t(.setupReplaceToken), nil)
        // iCloud Drive: Apple'ın güvenilir aygıtlara gönderdiği doğrulama kodu.
        case "config_2fa": return (t(.fieldTwoFactor), t(.setupTwoFactorDetail))
        default: return (OpenSafety.visibleName(lines.first ?? step.option ?? ""), engineDetail)
        }
    }

    /// Adsız OneDrive drive'ı: kimliği ve (biliniyorsa) türü.
    func unnamedDrive(_ choice: RcloneConfigStep.Choice) -> String {
        let id = OpenSafety.visibleName(choice.value)
        return t(.setupUnnamedDrive, DriveChoices.type(of: choice).map { "\(id) (\(OpenSafety.visibleName($0)))" } ?? id)
    }

    /// Seçeneğin gösterilen adı: evet/hayır ve OneDrive bağlantı türleri çevrilir; drive ve site adları olduğu gibi kalır.
    func setupChoice(_ choice: RcloneConfigStep.Choice, of step: RcloneConfigStep) -> String {
        if step.type == "bool" {
            switch choice.value {
            case "true": return t(.setupYes)
            case "false": return t(.setupNo)
            default: break
            }
        }
        if step.option == "config_type" {
            switch choice.value {
            case "onedrive": return t(.setupTypeOneDrive)
            case "sharepoint": return t(.setupTypeSharePointRoot)
            case "url": return t(.setupTypeSiteURL)
            case "search": return t(.setupTypeSearch)
            case "driveid": return t(.setupTypeDriveID)
            case "siteid": return t(.setupTypeSiteID)
            case "path": return t(.setupTypePath)
            default: break
            }
        }
        return OpenSafety.visibleName(choice.help.split(separator: "\n").first.map(String.init) ?? choice.value)
    }
}

extension TransferStatus {
    var titleKey: LKey {
        switch self {
        case .queued: .statusQueued
        case .fetchingMetadata: .statusFetchingMetadata
        case .checking: .statusChecking
        case .downloading: .statusDownloading
        case .uploading: .statusUploading
        case .seeding: .statusSeeding
        case .paused: .statusPaused
        case .completed: .statusCompleted
        case .failed: .statusFailed
        case .stopped: .statusStopped
        case .waitingForDisk: .statusWaitingForDisk
        }
    }
}

extension TransferFilter {
    var titleKey: LKey {
        switch self {
        case .all: .filterAll
        case .downloading: .filterDownloading
        case .seeding: .filterSeeding
        case .paused: .filterPaused
        case .completed: .filterCompleted
        case .failed: .filterFailed
        case .waitingForDisk: .filterWaitingForDisk
        }
    }

    /// Süzgeçte aktarım yokken gösterilen başlık ("Duraklatılan aktarım yok") ve açıklama.
    var emptyTitleKey: LKey {
        switch self {
        case .all: .emptyAllTitle
        case .downloading: .emptyActiveTitle
        case .seeding: .emptySeedingTitle
        case .paused: .emptyPausedTitle
        case .completed: .emptyCompletedTitle
        case .failed: .emptyFailedTitle
        case .waitingForDisk: .emptyWaitingForDiskTitle
        }
    }

    var emptyMessageKey: LKey {
        switch self {
        case .all: .emptyAllMessage
        case .downloading: .emptyActiveMessage
        case .seeding: .emptySeedingMessage
        case .paused: .emptyPausedMessage
        case .completed: .emptyCompletedMessage
        case .failed: .emptyFailedMessage
        case .waitingForDisk: .emptyWaitingForDiskMessage
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .downloading: "arrow.down.circle"
        case .seeding: "arrow.up.circle"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        case .waitingForDisk: "externaldrive.badge.exclamationmark"
        }
    }
}

extension EngineKind {
    /// Motorun ne yaptığını anlatan kısa açıklama.
    var roleKey: LKey {
        switch self {
        case .aria2: .engineRoleAria2
        case .transmission: .engineRoleTransmission
        case .rclone: .engineRoleRclone
        }
    }

    var systemImage: String {
        switch self {
        case .aria2: "arrow.down.circle"
        case .transmission: "point.3.connected.trianglepath.dotted"
        case .rclone: "externaldrive.connected.to.line.below"
        }
    }
}

extension ConnectionField {
    var titleKey: LKey {
        switch self {
        case .host: .fieldHost
        case .port: .fieldPort
        case .user: .fieldUser
        case .password: .fieldPassword
        case .keyFile: .fieldKeyFile
        case .url: .fieldURL
        case .vendor: .fieldVendor
        case .accessKey: .fieldAccessKey
        case .secretKey: .fieldSecretKey
        case .region: .fieldRegion
        case .endpoint: .fieldEndpoint
        case .domain: .fieldDomain
        case .clientID: .fieldClientID
        case .clientSecret: .fieldClientSecret
        case .account: .fieldAccount
        case .key: .fieldKey
        case .sasURL: .fieldSASURL
        case .authURL: .fieldAuthURL
        case .tenant: .fieldTenant
        case .tenantDomain: .fieldTenantDomain
        case .site: .fieldSite
        case .apiKey: .fieldAPIKey
        case .appleID: .fieldAppleID
        case .twoFactor: .fieldTwoFactor
        case .mailboxPassword: .fieldMailboxPassword
        case .projectNumber: .fieldProjectNumber
        case .serviceAccountFile: .fieldServiceAccountFile
        case .bucketLocation: .fieldBucketLocation
        case .storageClass: .fieldStorageClass
        case .serverSideEncryption: .fieldServerSideEncryption
        case .acl: .fieldObjectACL
        case .bucketACL: .fieldBucketACL
        }
    }
}

extension TransmissionConfiguration.Encryption {
    var titleKey: LKey {
        switch self {
        case .allowed: .encryptionAllowed
        case .preferred: .encryptionPreferred
        case .required: .encryptionRequired
        }
    }
}
