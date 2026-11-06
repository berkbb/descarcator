// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation
@preconcurrency import UserNotifications

/// Çıkış hazırlığının adım süreleri (milisaniye; birimler yoksa nil).
struct QuitTimings: Equatable {
    var aria2: Int
    var transmission: Int
    var rclone: Int
    var volumes: Int?
    var total: Int
}

extension UnmountResult {
    /// Günlükteki adı (ileti ayrıntıya gider).
    var logName: String {
        switch self {
        case .unmounted: "unmounted"
        case .busy: "busy"
        case .failed: "failed"
        }
    }
}

// MARK: - Uygulama günlüğü (Arhivar'dan uyarlandı)

/// Uygulamanın kendi olaylarının günlüğe yazılması. Kural: özet (Konsol'da açık) hiçbir zaman adres, yol, dosya adı ya
/// da gizli değer içermez; ad, kaynak ve hata iletileri ayrıntıya gider ve `AppLog` onları yazmadan önce arındırır.
extension AppModel {
    /// Bağlı Finder birimlerinin sayısı (çıkış günlüğü).
    var mountedVolumeCount: Int { volumes.filter(\.isMounted).count }

    /// Oturumun ilk satırı: sürüm, sistem, mimari, motor kum havuzları (başka bir Mac'te görülen sorunun ortamı).
    func logLaunchStarted() {
        let system = ProcessInfo.processInfo
        let os = system.operatingSystemVersion
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let sandboxes = EngineKind.allCases.map { "\($0.rawValue) \(isSandboxed($0) ? "on" : "off")" }.joined(separator: ", ")
        appLog.info(.app, "Descarcator \(AppInfo.version) (\(AppInfo.build)) launching on macOS \(os.majorVersion).\(os.minorVersion)."
                    + "\(os.patchVersion), \(architecture), \(system.activeProcessorCount) processors; engine sandbox: \(sandboxes); "
                    + "verbose engine logs \(settings.verboseEngineLogs ? "on" : "off")")
    }

    /// Açılışın motor kısmı bitti: süre ve her motorun durumu (sürüm ya da hata).
    func logLaunchFinished() {
        let elapsed = launchStarted.map { AppLog.milliseconds(since: $0) } ?? 0
        let states = EngineKind.allCases.map { kind -> String in
            switch engineStates[kind] ?? .stopped {
            case .running(let version): "\(kind.rawValue) \(version)"
            case .failed: "\(kind.rawValue) failed"
            case .starting: "\(kind.rawValue) starting"
            case .stopped: "\(kind.rawValue) not running"
            }
        }.joined(separator: ", ")
        let allRunning = EngineKind.allCases.allSatisfy { engineStates[$0]?.isRunning == true }
        appLog.log(allRunning ? .info : .warning, .app,
                   "Launch finished in \(elapsed) ms: \(states); \(records.count) transfer record(s)")
    }

    /// Motorun bu açılıştaki gizli değerleri (RPC parolası, vekil sunucu parolaları) uygulama günlüğünden de silinir.
    func registerLogSecrets(_ kind: EngineKind) async {
        let secrets: [String] = switch kind {
        case .aria2: await aria2.logSecrets
        case .transmission: await transmission.logSecrets
        case .rclone: await rclone.logSecrets
        }
        appLog.addSecrets(secrets + (engineProxy?.passwords ?? []))
    }

    /// Gösterilen uyarı: özet uyarının dil tablosundaki anahtarıdır (ad, yol içermez), başlık ve ileti ayrıntıdadır.
    func logAlert(_ alert: AlertItem) {
        let key = alertKey(for: alert.title).map { ": \($0)" } ?? ""
        let level: AppLog.Level = alert.isDestructive || alert.title == settings.t(.errorTitle) ? .error : .warning
        appLog.log(level, .app, "Alert shown\(key)", detail: alert.title + "\n" + alert.message)
    }

    /// Kodun gösterdiği kalıcı bir uyarı (NSAlert; ör. çıkış onayı).
    func logSystemAlert(_ key: LKey, detail: String) {
        appLog.info(.app, "Alert shown: \(key.rawValue)", detail: detail)
    }

    /// Başlığın dil tablosundaki anahtarı: düz başlıklar tam eşleşir, biçimli başlıklar (`%@`, `%ld`) sabit baş ve son
    /// parçalarıyla. Bulunamazsa nil.
    func alertKey(for title: String) -> String? {
        guard let table = settings.strings.tables[settings.languageCode] else { return nil }
        let candidates = table.filter { key, value in
            if value == title { return true }
            let parts = value.split(separator: Self.formatSpecifier, omittingEmptySubsequences: false).map(String.init)
            guard parts.count > 1, let first = parts.first, let last = parts.last, !(first + last).isEmpty else { return false }
            return title.hasPrefix(first) && title.hasSuffix(last) && title.count >= first.count + last.count
        }
        // Tam eşleşme önce; aynı metni taşıyan anahtarlarda sıra sabittir.
        // Aynı metin birkaç anahtarda olabilir ("Error": `errorTitle`, `appLogLevelError`): başlık anahtarları önce.
        func ordered(_ keys: [String]) -> [String] {
            keys.sorted { ($0.hasSuffix("Title") ? 0 : 1, $0) < ($1.hasSuffix("Title") ? 0 : 1, $1) }
        }
        return ordered(candidates.filter { $0.value == title }.map(\.key)).first ?? ordered(candidates.map(\.key)).first
    }

    private static let formatSpecifier = /%(?:\d+\$)?(?:@|ld|d|lld|f|\.\d+f)/

    private func transferKind(_ id: TransferID, _ direction: TransferDirection) -> String {
        "\(id.engine.rawValue) \(direction == .upload ? "upload" : "download")"
    }

    private func transferCategory(_ id: TransferID) -> AppLog.Category {
        id.engine == .transmission ? .torrent : .transfer
    }

    /// Ayrıntı: kimlik, ad, kaynak ve klasör (hepsi `AppLog` tarafından arındırılır; özet bunları hiç içermez).
    private func transferDetail(_ record: TransferRecord, error: String? = nil) -> String {
        var lines = ["id: \(record.id.description)", "name: \(record.name)"]
        if let source = record.source { lines.append("source: \(source)") }
        if let directory = record.directory { lines.append("folder: \(directory)") }
        if let error, !error.isEmpty { lines.append("error: \(error)") }
        return lines.joined(separator: "\n")
    }

    func logTransferAdded(_ record: TransferRecord) {
        appLog.info(transferCategory(record.id), "Transfer added: \(transferKind(record.id, record.direction))", detail: transferDetail(record))
    }

    func logTransferFinished(_ record: TransferRecord) {
        appLog.info(transferCategory(record.id), "Transfer finished: \(transferKind(record.id, record.direction))", detail: transferDetail(record))
    }

    /// aria2'nin listelemediği bitmemiş kaydın kararı (madde 59): özet yalnızca sonuç ve neden (yol ya da ad yok).
    func logUnlistedDownload(_ record: TransferRecord, _ decision: Aria2Leftover.Decision, addedAgain: Bool = false) {
        let outcome = switch decision {
        case .finished: "finished (complete file, no control file\(record.expectedChecksum == nil ? "" : ", checksum matches"))"
        case .checksumMismatch: "failed (complete file, checksum does not match)"
        case .unfinished(let reason): "\(addedAgain ? "added again" : "missing in engine") (\(reason.rawValue))"
        }
        appLog.info(.transfer, "aria2 no longer lists an unfinished download: \(outcome)", detail: transferDetail(record))
    }

    /// macOS'un gizlilik koruması indirme klasörüne yazdırmadı (madde 447): özet yalnızca yerin türü ve motor, yol yazılmaz.
    func logBlockedByMacOS(_ id: TransferID, place: FolderPrivacy.Place) {
        appLog.warning(transferCategory(id), "macOS blocked access to a download folder (\(place.rawValue), \(id.engine.rawValue))",
                       detail: "id: \(id.description)")
    }

    /// Bildirim düğmesi (madde 68): özet yalnızca düğme ve motor, ayrıntı yalnızca kimlik (yol ya da ad yok).
    func logNotificationButton(_ button: NotificationButton, _ id: TransferID) {
        appLog.info(transferCategory(id), "Notification button: \(button.logName) (\(id.engine.rawValue))", detail: "id: \(id.description)")
    }

    /// Arşiv bir uygulamaya verildi (madde 70): özet yalnızca eylem, uygulamanın türü (Arhivar ya da varsayılan uygulama) ve
    /// sayı; uygulamanın paket kimliği ayrıntıdadır (dosya adları ve yollar hiç yazılmaz).
    /// - Parameter background: madde 76, Arhivar'a penceresiz istekle verildi (Finder hizmeti değil).
    func logArchiveHandoff(_ kind: ArchiveAction.Kind, app: ArchiveApp, count: Int, automatic: Bool, succeeded: Bool,
                           background: Bool = false) {
        let action = kind == .extractHere ? "extract here" : "open"
        let target = app.isArhivar ? "Arhivar" : "the default app"
        let summary = "Archives \(automatic ? "extracted automatically" : "handed over"): \(action) with \(target)"
            + (background ? " in the background" : "") + ", \(count)" + (succeeded ? "" : ", the app did not take them")
        appLog.log(succeeded ? .info : .warning, .app, summary, detail: "app: \(app.bundleIdentifier ?? "unknown")")
    }

    /// Arhivar'ın penceresiz isteğe arşiv başına sonucu (madde 76): yalnızca sayılar, yol ya da ad yok. Çıkarılamayan ya da
    /// Arhivar'ın arşiv saymadığı varsa uyarı.
    func logArhivarResults(_ statuses: [ArhivarExtractHandoff.Status], automatic: Bool) {
        let counts = ArhivarExtractHandoff.Status.allCases.map { status in "\(statuses.filter { $0 == status }.count) \(status.rawValue)" }
        let summary = "Arhivar finished \(automatic ? "an automatic" : "a") background extract of \(statuses.count) archive(s): "
            + counts.joined(separator: ", ")
        appLog.log(statuses.contains(where: \.isFailure) ? .warning : .info, .app, summary)
    }

    /// Arhivar penceresiz isteği almadı (madde 76); Finder hizmeti denenir. Yalnızca hata alanı ve kodu yazılır.
    func logArhivarRequestRefused(_ error: Error) {
        let error = error as NSError
        appLog.warning(.app, "Arhivar did not take the background extract request (\(error.domain) \(error.code)); trying the Finder service")
    }

    /// Arhivar'ın "Buraya Çıkar" hizmetinin ana iş parçacığını tuttuğu süre (madde 460): yalnızca süre ve arşiv sayısı, yol
    /// ya da ad yok. Eşiğin üstünde uyarı (Arhivar'ın yavaş istek uyarısıyla aynı 500 ms).
    func logArchiveServiceDuration(_ milliseconds: Int, count: Int) {
        let slow = milliseconds > Self.archiveServiceSlowMilliseconds
        let summary = "Archive service call took \(milliseconds) ms for \(count) archive(s)"
            + (slow ? ", over \(Self.archiveServiceSlowMilliseconds) ms on the main thread" : "")
        appLog.log(slow ? .warning : .info, .app, summary)
    }

    /// Önceki oturumdan (öldürülen uygulamadan) kalıp açılışta durdurulan motorlar (madde 94): her biri için bir satır. Ad
    /// yalnızca motorun çalıştırılabilir dosyasının adıdır (`aria2c`, `rclone`…); beklenmeyen bir ad "engine" yazılır, yol
    /// hiçbir zaman yazılmaz.
    func logReapedEngines(_ reaped: [ChildProcessGuard.Record]) {
        for record in reaped {
            appLog.warning(.engine, "Stopped \(Self.reapedEngineName(record.name)) (process \(record.pid)) left running by a session "
                           + "that ended without quitting")
        }
    }

    /// Kayıttaki adın günlüğe yazılan biçimi: kısa, yalnızca harf, rakam, "-", "_" ve "." (yol ya da başka bir şey değil).
    static func reapedEngineName(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard !name.isEmpty, name.count <= 64, name != ".", name != "..", name.unicodeScalars.allSatisfy(allowed.contains) else { return "engine" }
        return name
    }

    /// İndirme bitince çıkarılmadı (madde 70): özet motor ve neden, ayrıntı yalnızca kimlik.
    func logAutoExtractSkipped(_ id: TransferID, _ reason: AutoExtractSkip) {
        appLog.info(transferCategory(id), "Automatic extraction skipped (\(id.engine.rawValue)): \(reason.rawValue)", detail: "id: \(id.description)")
    }

    func logTransferFailed(_ record: TransferRecord) {
        appLog.warning(transferCategory(record.id), "Transfer failed: \(transferKind(record.id, record.direction))",
                       detail: transferDetail(record, error: record.errorMessage
                           ?? (record.note == .checksumMismatch ? "checksum mismatch (aria2 error 32)" : nil)))
    }

    /// Disk bekleme (madde 67): özet yalnızca motor, neden ve bayt sayıları; birimin adı (kişisel olabilir) ve yollar
    /// ayrıntıdadır.
    func logDiskWait(_ record: TransferRecord, _ wait: DiskWait) {
        let reason = switch wait.reason {
        case .diskMissing: "its disk is not connected"
        case .notEnoughSpace:
            "not enough free space (needs \(wait.needed.map { "\($0) bytes" } ?? "an unknown size"), \(wait.available ?? 0) bytes free)"
        }
        appLog.info(transferCategory(record.id), "Transfer waiting for its disk: \(transferKind(record.id, record.direction)), \(reason)",
                    detail: "volume: \(wait.volume.name)\n" + transferDetail(record))
    }

    func logDiskResumed(_ record: TransferRecord, _ wait: DiskWait) {
        let waited = Int(max(0, clock().timeIntervalSince(wait.since)))
        appLog.info(transferCategory(record.id),
                    "Transfer resumed after waiting \(waited) s for its disk: \(transferKind(record.id, record.direction))",
                    detail: "volume: \(wait.volume.name)\n" + transferDetail(record))
    }

    func logTransfersRemoved(_ chosen: [Transfer], trashData: Bool, stopped: Bool) {
        guard !chosen.isEmpty else { return }
        let verb = stopped ? "stopped" : "removed"
        let detail = chosen.map { "\($0.id.description) \($0.name)" }.joined(separator: "\n")
        appLog.info(.transfer, "Transfer(s) \(verb): \(chosen.count)\(trashData ? ", data moved to the Trash" : "")", detail: detail)
    }

    /// Bildirim gönderilemedi: izin yok (bu açılışta bir kez yazılır).
    func logNotificationRefused(_ detail: String?) {
        guard !loggedNotificationRefusal else { return }
        loggedNotificationRefusal = true
        appLog.warning(.app, "Notifications are not allowed; a notification was not shown", detail: detail)
    }

    /// Bildirim izninin durumu (açılışta bir kez).
    func logNotificationPermission(_ settings: UNNotificationSettings) {
        guard !loggedNotificationPermission else { return }
        loggedNotificationPermission = true
        let status = switch settings.authorizationStatus {
        case .authorized: "allowed"
        case .denied: "denied"
        case .notDetermined: "not asked yet"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
        let badges = settings.badgeSetting == .enabled ? "on" : "off"
        appLog.log(settings.authorizationStatus == .denied ? .warning : .info, .app,
                   "Notification permission: \(status), alerts \(settings.alertSetting == .enabled ? "on" : "off"), badges \(badges)")
    }
}
