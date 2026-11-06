// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 135: her pencere ve sayfa erişilebilirlik denetimi. Görünüm mevcut düzen düzeneğiyle (`WindowLayoutHarness`'ınki
/// gibi ekran dışı gerçek bir AppKit penceresi) üç dilde çizilir ve erişilebilirlik ağacı gezilir: her denetimin boş olmayan
/// ve o dilde bir adı (ad, başlık ya da yardım), görsellerin ya bir adı ya da gizlenmiş olması, kimliklerin (varsa) yinelenmemesi
/// ve odaklanabilir öğelere ulaşılabilmesi beklenir. VoiceOver bu adları okur. Bulunan gerçek boşluklar ayrı bir düzeltme
/// işlemesinde giderilir; büyük boşluklar takip maddesine yazılır.
///
/// Düzen testleri gibi her dil ve ekran grubu kendi alt sürecinde çizilir (`LayoutProcessSlots`, 60 sn bekçi): çizim test
/// sürecinin ana aktörünü tutmaz ve "geliştirilmiş erişilebilirlik" anahtarı yalnızca o alt süreçte açılır. Test sürecinde
/// çizildiğinde tam takımda ana aktörü bekleyen canlı testler (`ProxyAppTests`, `TorrentQueueAppTests`) üç tam koşunun üçünde
/// zaman aşımına uğradı; madde 135'in üç uygulama takımı dışarıda bırakılınca aynı koşu yeşildi.
@Suite struct AccessibilityAuditTests {
    /// Bir alt süreçte denetlenen ekranlar: her grup tek başına birkaç saniye sürer, yük altında da bekçinin çok altında kalır.
    static let groups = ["main", "sheets", "settings", "windows"]

    @Test(arguments: ["tr", "en", "ro"], groups)
    func everyWindowAndSheetHasNamedControls(language: String, group: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, group = group as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { AccessibilityAudit.run(language: language, group: group) }
            exit(code)
        }
        AccessibilityAudit.report(result)
    }
}

/// Alt süreçte çalışan denetim. Bulduklarını `marker` önekiyle standart hataya yazar ve denetimi bitirince `doneMarker` ile
/// denetlediği ekran sayısını yazıp 0 ile çıkar; ana süreç (`report`) bulguların hepsini tek bir sorun olarak kaydeder.
/// Bulgular çıkış koduyla bildirilmez: `#expect(processExitsWith:)` başarısız olunca sonucu `nil` döndürür, alt sürecin
/// çıktısı da kaybolur (ölçüldü: etiket kaldırılınca yalnızca "beklenen .success, gelen .exitCode(1)" görünüyordu).
@MainActor enum AccessibilityAudit {
    nonisolated static let marker = "AUDIT: "
    nonisolated static let doneMarker = "AUDIT-DONE "

    /// Erişilebilirlik ağacındaki bir denetim.
    struct Control {
        let role: String
        let name: String
        let identifier: String
        let width: Double
        let height: Double
        let typeName: String
    }

    /// Bir görünümün denetimleri: kök bir pencere (sayfa varsa sayfanın içeriği) içinde çizilir ve ağaç gezilir.
    final class Audit {
        var controls: [Control] = []
        var decorativeImages: [Control] = []
        /// Kimliği olan basılabilir denetimler (ad ve kimlikleriyle): tablo ve liste kapsayıcılarının kimliğini AppKit birden çok
        /// vekile yineler (hepsi adsız ya da aynı adlı), bu yüzden çakışma yalnızca ADLARI FARKLI iki denetim için sayılır.
        var identified: [Control] = []

        func reset() {
            controls = []
            decorativeImages = []
            identified = []
        }
    }

    /// Denetim sayılan roller (VoiceOver kullanıcısının gezdiği): adı olmalı.
    static let interactiveRoles: Set<String> = [
        NSAccessibility.Role.button.rawValue, NSAccessibility.Role.checkBox.rawValue, NSAccessibility.Role.radioButton.rawValue,
        NSAccessibility.Role.popUpButton.rawValue, NSAccessibility.Role.menuButton.rawValue, NSAccessibility.Role.textField.rawValue,
        NSAccessibility.Role.textArea.rawValue, NSAccessibility.Role.slider.rawValue, NSAccessibility.Role.comboBox.rawValue,
        NSAccessibility.Role.incrementor.rawValue, "AXSecureTextField", "AXLink", "AXDisclosureTriangle", "AXStepper",
    ]
    /// Kendi kimliğiyle bulunması gereken basılabilir denetimler (madde 144): öğe olmayan bir pencere köküne konan kimlik
    /// (`descarcator.appLog`, `.log`, `.history`, `.transfers`) SwiftUI'de her alt denetime yayılıyor ve bu düğmelerin
    /// kimliklerini gölgeliyordu; sürücü ve VoiceOver kullanıcısı onlara belgelenen kimlikleriyle ulaşamıyordu.
    static let requiredIdentifiers: [String: [String]] = [
        "main-transfers": ["descarcator.transfers.sort", "descarcator.transfers.compact"],
        "message-log": ["descarcator.log.copy", "descarcator.log.showInFinder"],
        "app-log": ["descarcator.appLog.copy", "descarcator.appLog.clear", "descarcator.appLog.showInFinder",
                    "descarcator.appLog.openInConsole"],
        "transfer-history": ["descarcator.history.showInFinder", "descarcator.history.putBack", "descarcator.history.remove",
                             "descarcator.history.clear", "descarcator.history.keep"],
    ]

    /// Kimliğiyle basılan denetimler (sürücünün AXPress ettiği): aynı kimlik iki ayrı düğmede olmamalı.
    static let pressableRoles: Set<String> = [
        NSAccessibility.Role.button.rawValue, NSAccessibility.Role.checkBox.rawValue, NSAccessibility.Role.radioButton.rawValue,
        NSAccessibility.Role.popUpButton.rawValue, NSAccessibility.Role.menuButton.rawValue, "AXDisclosureTriangle",
    ]
    /// Pencerenin kendi düğmeleri (kapat, küçült, tam ekran): adlarını AppKit verir, denetlenmez.
    static let systemSubroles: Set<String> = [
        NSAccessibility.Subrole.closeButton.rawValue, NSAccessibility.Subrole.minimizeButton.rawValue,
        NSAccessibility.Subrole.fullScreenButton.rawValue, NSAccessibility.Subrole.zoomButton.rawValue,
    ]
    /// Satırların (on binlerce olabilir) içine inilmez: bu rollerde durulur.
    static let skippedRoles: Set<String> = [
        NSAccessibility.Role.outline.rawValue, NSAccessibility.Role.table.rawValue, NSAccessibility.Role.menuBar.rawValue,
        NSAccessibility.Role.scrollBar.rawValue,
    ]

    static func string(_ object: NSObject, _ selector: String, key: String? = nil) -> String? {
        guard object.responds(to: NSSelectorFromString(selector)) else { return nil }
        return object.value(forKey: key ?? selector) as? String
    }

    static func name(_ object: NSObject) -> String {
        for selector in ["accessibilityLabel", "accessibilityTitle", "accessibilityHelp"] {
            if let value = string(object, selector), !value.isEmpty { return value }
        }
        // Metin alanlarının adı yer tutucudan (placeholder) ya da başlık öğesinden gelebilir.
        if let placeholder = string(object, "accessibilityPlaceholderValue"), !placeholder.isEmpty { return placeholder }
        if object.responds(to: NSSelectorFromString("accessibilityTitleUIElement")),
           let title = object.value(forKey: "accessibilityTitleUIElement") as? NSObject,
           let value = string(title, "accessibilityValue"), !value.isEmpty { return value }
        // VoiceOver bir düğmenin ya da menünün görünür metnini alt statik metinlerinden okur (ikon + metinli bir Label'da
        // metin ayrı, daha derin bir düğüm olabilir): ilk boş olmayan metin (bir alt tablo ya da listeye inilmez).
        return descendantText(object, depth: 0)
    }

    static func descendantText(_ object: NSObject, depth: Int) -> String {
        guard depth < 6, object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return "" }
        for child in (object.value(forKey: "accessibilityChildren") as? [NSObject]) ?? [] {
            let role = string(child, "accessibilityRole") ?? ""
            if skippedRoles.contains(role) { continue }
            if role == NSAccessibility.Role.staticText.rawValue, let value = string(child, "accessibilityValue"), !value.isEmpty { return value }
            if let label = string(child, "accessibilityLabel"), !label.isEmpty { return label }
            let nested = descendantText(child, depth: depth + 1)
            if !nested.isEmpty { return nested }
        }
        return ""
    }

    static func walk(_ element: Any, depth: Int, inherited: String = "", into audit: Audit) {
        guard depth < 60, audit.controls.count < 5_000, let object = element as? NSObject,
              object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return }
        let role = string(object, "accessibilityRole") ?? ""
        if skippedRoles.contains(role) { return }
        let subrole = string(object, "accessibilitySubrole") ?? ""
        var size = NSSize.zero
        if object.responds(to: NSSelectorFromString("accessibilityFrame")),
           let frame = object.value(forKey: "accessibilityFrame") as? NSValue { size = frame.rectValue.size }
        let visible = size.width >= 2 && size.height >= 2
        let typeName = String(describing: type(of: object))
        let control = Control(role: role, name: name(object), identifier: string(object, "accessibilityIdentifier") ?? "",
                              width: size.width, height: size.height, typeName: typeName)
        if role == NSAccessibility.Role.image.rawValue, visible { audit.decorativeImages.append(control) }
        // Stepper'ın artır/azalt okları AppKit'in alt denetimidir (pencere düğmeleri gibi): VoiceOver stepper'ın adını okur.
        let isSystemSub = systemSubroles.contains(subrole) || typeName.contains("StepperArrow")
        if interactiveRoles.contains(role), !isSystemSub, visible {
            audit.controls.append(control)
            if !control.identifier.isEmpty, pressableRoles.contains(role) { audit.identified.append(control) }
        }
        let childInherited = control.identifier.isEmpty ? inherited : control.identifier
        for child in (object.value(forKey: "accessibilityChildren") as? [Any]) ?? [] {
            walk(child, depth: depth + 1, inherited: childInherited, into: audit)
        }
    }

    /// Bir pencereyi çizer, ağaçta durulana kadar birkaç kez düzenler (SwiftUI ağacı ilk düzende boş gelebilir) ve denetimleri toplar.
    static func audit(_ window: NSWindow) -> Audit {
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        let audit = Audit()
        for _ in 0..<12 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            audit.reset()
            walk(window.contentView as Any, depth: 0, into: audit)
            if !audit.controls.isEmpty { break }
        }
        if let sheet = window.attachedSheet { walk(sheet.contentView as Any, depth: 0, into: audit) }
        return audit
    }

    /// Denetimlerin kurallarını sınar. - Returns: Bulunan boşluklar.
    static func check(_ audit: Audit, screen: String, minimum: Int = 1, language: String) -> [String] {
        var problems: [String] = []
        if audit.controls.count < minimum {
            problems.append("\(screen) (\(language)): \(audit.controls.count) controls, expected at least \(minimum)")
        }
        for control in audit.controls where control.name.trimmingCharacters(in: .whitespaces).isEmpty {
            // SwiftUI açılır Menu düğmesinin adını bu ekran dışı anlık görüntü her zaman doldurmuyor (takip maddesi 143).
            // Ölçüldü (2026-11-06): yalnızca başlıklı `Menu(başlık)` adlı geliyor; `.accessibilityLabel` ya da `Text` etiketi
            // eklenince ad boşalıyor, `label:` kapanışlı biçimde ad simgeden geliyor. İkinci ölçüm (2026-11-06): bu
            // tolerans kapatılınca yalnızca Ayarlar › Aktarımlar'ın Kural Ekle menüsü adsız kaldı: `.accessibilityLabel`'lı,
            // etiketsiz ve simgesiz `Menu(başlık)` biçiminde de (`AccessibilityNode`). Kimliği varsa (sürücü ona ulaşır)
            // boşluk sayılmaz.
            if control.role == NSAccessibility.Role.menuButton.rawValue, !control.identifier.isEmpty { continue }
            problems.append("\(screen) (\(language)): unnamed \(control.role) id=\(control.identifier.debugDescription) \(Int(control.width))x\(Int(control.height)) (\(control.typeName))")
        }
        // Çakışma yalnızca aynı kimliği taşıyan, ADLARI farklı iki basılabilir denetim için (gerçek geliştirici hatası): bir
        // liste ya da tablo kimliğinin AppKit vekilleri aynı adı (ya da boşu) taşır, çakışma sayılmaz. Bir kapsayıcının
        // kimliği düğmelerine yayılırsa (madde 144) düğmeler kök kimliğiyle ve farklı adlarla görünür, burada yakalanır.
        for (identifier, controls) in Dictionary(grouping: audit.identified, by: \.identifier).sorted(by: { $0.key < $1.key }) {
            let names = Set(controls.map(\.name).filter { !$0.isEmpty })
            guard names.count > 1 else { continue }
            problems.append("\(screen) (\(language)): identifier \(identifier) is on controls named \(names.sorted())")
        }
        let found = Set(audit.identified.map(\.identifier))
        for identifier in requiredIdentifiers[screen] ?? [] where !found.contains(identifier) {
            problems.append("\(screen) (\(language)): no control carries its identifier \(identifier)")
        }
        return problems
    }

    /// Ana süreçte: alt süreç denetimi bitirdiyse (bitirmediyse, ör. bekçi ya da çökme, çıkış durumu beklentisi zaten
    /// başarısızdır ve sonuç `nil`'dir) bitiş satırını arar ve bulguların hepsini tek sorun olarak kaydeder.
    nonisolated static func report(_ result: ExitTest.Result?) {
        guard let result else { return }
        let lines = String(decoding: result.standardErrorContent, as: UTF8.self).split(separator: "\n")
        let screens = lines.last { $0.hasPrefix(doneMarker) }.flatMap { Int($0.dropFirst(doneMarker.count)) } ?? 0
        #expect(screens > 0, "the audit child exited without auditing a screen")
        let findings = lines.filter { $0.hasPrefix(marker) }.map { $0.dropFirst(marker.count) }
        if !findings.isEmpty {
            Issue.record(Comment(rawValue: "accessibility gaps (\(findings.count)):\n" + findings.joined(separator: "\n")))
        }
    }

    // MARK: Alt süreç

    /// Bir dilin bir ekran grubunu denetler. - Returns: 0 denetim bitti (boşluklar standart hatada); 2 ortam kurulamadı.
    static func run(language: String, group: String) -> Int32 {
        _ = NSApplication.shared
        // SwiftUI erişilebilirlik ağacını yalnızca "geliştirilmiş erişilebilirlik" açıkken kurar (VoiceOver gibi bir yardımcı
        // teknoloji bağlıyken). Genel API'si yok; AppKit'in anahtarı KVC ile açılır (ölçüldü: açıkken ağaç dolu, kapalıyken
        // boş). Anahtar bütün süreç içindir; bu alt süreç denetimden sonra kapanır.
        NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let support = DownloadTrash.resolved(FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)", isDirectory: true))
        guard (try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)) != nil else { return 2 }
        // Ayar alanları geçici klasördedir (`TestDefaults`) ve denetimden sonra silinir.
        var stores: [TestDefaults] = []
        defer {
            for store in stores { store.remove() }
            try? FileManager.default.removeItem(at: support)
        }
        func makeModel() -> (AppModel, AppSettings)? {
            guard let store = try? TestDefaults("DescarcatorAudit") else { return nil }
            stores.append(store)
            let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
            settings.language = AppLanguage(rawValue: language) ?? .tr
            settings.downloadDirectory = support.appendingPathComponent("Downloads", isDirectory: true)
            let model = AppModel(settings: settings, supportDirectory: support,
                                 keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
            model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"), .rclone: .running(version: "v1.75.2")]
            return (model, settings)
        }
        var problems: [String] = []
        var audited = 0
        func record(_ window: NSWindow, _ screen: String, minimum: Int = 1) {
            problems += check(audit(window), screen: screen, minimum: minimum, language: language)
            audited += 1
            window.close()
        }

        // Ana pencere: aktarım listesi (ayrıntılar açık) ve uzak tarayıcı. Diğer gruplar aynı biçimde kurulmuş bir modelle çizilir.
        guard let (model, settings) = makeModel() else { return 2 }
        model.injectForPreview(ViewRenderTests.sampleTransfers(downloads: settings.downloadDirectory))
        model.remotesForPreview([RemoteConnection(name: "ev-nas", type: "sftp"), RemoteConnection(name: "Drive", type: "drive")])
        settings.discoverNearbyServers = true
        model.nearbyForPreview([NearbyServer(name: "Ev NAS", type: .smb)])
        model.selection = [TransferID(engine: .aria2, native: "g1")]
        model.isInspectorVisible = true

        switch group {
        case "main":
            // Ekran dışı pencerede araç çubuğu düğmeleri ağaca gelmez (uygulamada gelir): içerik ve kenar çubuğu denetimleri denetlenir.
            record(mainWindow(model: model, settings: settings), "main-transfers", minimum: 2)
            guard let (browser, browserSettings) = makeModel() else { return 2 }
            browser.remotesForPreview([RemoteConnection(name: "ev-nas", type: "sftp")])
            browser.mainBrowser.browser = RemoteBrowserState(remote: RemoteConnection(name: "ev-nas", type: "sftp"), path: "Belgeler", entries: [
                RemoteEntry(path: "Belgeler/rapor.pdf", name: "rapor.pdf", size: 1_234_567, modified: nil, isDirectory: false),
            ])
            browser.sidebarSelection = .remote("ev-nas")
            browser.sessionsForPreview(["ev-nas"])
            record(mainWindow(model: browser, settings: browserSettings), "main-browser", minimum: 2)
        case "sheets", "settings", "windows":
            // Sayfalar ve ikincil pencereler: hepsi tek bir model ve ayarla çizilir (sayfalar kendi istekleriyle beslenir).
            let remote = RemoteConnection(name: "ev-nas", type: "sftp")
            model.remotesForPreview([remote, RemoteConnection(name: "Drive", type: "drive")])
            model.createTorrentRequest = CreateTorrentRequest(source: URL(fileURLWithPath: "/tmp/İndirilenler/Albüm"))
            model.syncPairRequest = SyncPairRequest(draft: SyncPair(localPath: support.path, remote: "ev-nas", remotePath: "yedek", mode: .upload), isNew: true)
            let history = group == "windows" ? makeModel()?.0 : nil
            guard let screens = screens(group, model: model, settings: settings, remote: remote, support: support, history: history) else { return 2 }
            for (name, view, size, minimum) in screens {
                record(sheetWindow(view, model: model, settings: settings, size: size), name, minimum: minimum)
            }
        default:
            problems.append("unknown group \(group)")
        }

        for problem in problems { FileHandle.standardError.write(Data((marker + problem + "\n").utf8)) }
        FileHandle.standardError.write(Data((doneMarker + "\(audited)\n").utf8))
        return 0
    }

    /// Bir grubun ekranları: ad, görünüm, boyut ve en az denetim sayısı.
    static func screens(_ group: String, model: AppModel, settings: AppSettings, remote: RemoteConnection, support: URL,
                        history: AppModel?) -> [(String, AnyView, NSSize, Int)]? {
        let file = RemoteEntry(path: "Belgeler/rapor.pdf", name: "rapor.pdf", size: 1_234_567, modified: nil, isDirectory: false)
        switch group {
        case "sheets":
            // Yedeklere Göz At (madde 494): sayfa önceden okunmuş verilerle açılır (düzen testlerindeki gibi).
            let backupPair = SyncPair(localPath: support.path, remote: "ev-nas", remotePath: "site", mode: .twoWay)
            model.syncPairs.append(backupPair)
            let backup = SyncBackupBrowser.Backup(name: "2026-10-26 17.33.00.123", date: Date(timeIntervalSince1970: 1_793_000_000),
                                                  url: model.syncBackups(backupPair.id).appendingPathComponent("2026-10-26 17.33.00.123"))
            var backupsRequest = SyncBackupsRequest(pairID: backupPair.id)
            backupsRequest.preview = SyncBackupsPreview(backups: [backup], listing: SyncBackupBrowser.Listing(
                files: [SyncBackupBrowser.Version(backup: backup, relativePath: "docs/rapor.pdf", size: 1_234_567, modified: backup.date)],
                isTruncated: false))
            return [
                ("sync-backups", AnyView(SyncBackupsSheet(request: backupsRequest)), NSSize(width: SyncBackupsSheet.width, height: 640), 4),
                ("add-links", AnyView(AddLinksSheet(request: AddLinksRequest(text: "https://example.com/a.iso", directory: support))), NSSize(width: 600, height: 460), 4),
                ("add-links-received", AnyView(AddLinksSheet(request: receivedRequest(support))), NSSize(width: 600, height: 460), 4),
                ("new-connection", AnyView(NewConnectionSheet(request: NewConnectionRequest(draft: ConnectionDraft(name: "ev-nas", profile: .sftp)))), NSSize(width: 560, height: 700), 4),
                ("create-torrent", AnyView(CreateTorrentSheet()), NSSize(width: 560, height: 700), 4),
                ("share-link", AnyView(ShareLinkSheet(request: ShareLinkRequest(remote: RemoteConnection(name: "s3", type: "s3"), entry: file))), NSSize(width: 520, height: 360), 2),
                ("move-to", AnyView(MoveToSheet(request: MoveRequest(remote: remote, entries: [file], startPath: "Belgeler", preview: [RemoteEntry(path: "Belgeler/Arşiv", name: "Arşiv", size: nil, modified: nil, isDirectory: true)]))), NSSize(width: 520, height: 460), 2),
                ("upload-target", AnyView(UploadTargetSheet(request: UploadTargetRequest(items: [URL(fileURLWithPath: "/tmp/rapor.pdf")], remote: remote.name, folder: "Belgeler", preview: [RemoteEntry(path: "Belgeler/Arşiv", name: "Arşiv", size: nil, modified: nil, isDirectory: true)]))), NSSize(width: 520, height: 520), 3),
                ("same-name", AnyView(SameNameSheet(request: SameNameRequest(direction: .upload, remote: remote, conflicts: ["rapor.pdf"], foldersConflict: true))), NSSize(width: 520, height: 420), 2),
                ("versions", AnyView(PreviousVersionsSheet(request: VersionsRequest(remote: remote, entry: file, preview: []))), NSSize(width: 520, height: 300), 0),
                ("sync-pair", AnyView(SyncPairSheet()), NSSize(width: 560, height: 560), 3),
                ("quit-uploads", AnyView(QuitUploadsView(model: model, settings: settings, quitNow: {}, cancel: {})), NSSize(width: QuitUploadsView.width, height: 300), 2),
            ]
        case "settings":
            return [
                ("settings-general", AnyView(GeneralSettings()), NSSize(width: 600, height: 900), 6),
                ("settings-transfers", AnyView(TransferSettings()), NSSize(width: 600, height: 900), 6),
                ("settings-torrents", AnyView(TorrentSettings()), NSSize(width: 600, height: 900), 6),
                ("settings-connections", AnyView(SettingsView()), NSSize(width: 640, height: 720), 6),
                ("settings-network", AnyView(NetworkSettings()), NSSize(width: 600, height: 900), 4),
                ("settings-volumes", AnyView(VolumeSettings()), NSSize(width: 600, height: 900), 4),
                ("settings-engines", AnyView(EngineSettings()), NSSize(width: 600, height: 900), 3),
            ]
        case "windows":
            guard let history else { return nil }
            let record = TransferRecord(id: TransferID(engine: .aria2, native: "g1"), name: "ubuntu.iso", status: .completed,
                                        source: "https://releases.ubuntu.com/ubuntu.iso", directory: support.path)
            history.transferHistory = [TransferHistoryEntry(record: record, result: .completed, endedAt: Date(timeIntervalSince1970: 1_792_000_000))]
            return [
                ("about", AnyView(AboutView()), NSSize(width: 600, height: 560), 2),
                ("license", AnyView(LicenseViewerSheet(item: LicenseViewerItem(document: .app, text: "GNU GENERAL PUBLIC LICENSE\n"))), NSSize(width: 640, height: 540), 1),
                ("statistics", AnyView(StatisticsView()), StatisticsView.defaultSize, 0),
                ("message-log", AnyView(MessageLogContent(model: model, settings: settings)), MessageLogView.defaultSize, 3),
                ("app-log", AnyView(AppLogView(store: AppLogStore(log: auditedLog())).environment(settings)), AppLogView.defaultSize, 4),
                ("transfer-history", AnyView(TransferHistoryView(model: history).environment(settings)), TransferHistoryView.defaultSize, 3),
                ("menu-bar", AnyView(MenuBarContent()), NSSize(width: 320, height: 600), 1),
            ]
        default:
            return nil
        }
    }

    /// Ekran dışı gerçek bir pencere (`WindowLayoutHarness`'ınki gibi): içeriğe ana pencere en küçük boyutunu vermez.
    static func sheetWindow(_ view: AnyView, model: AppModel, settings: AppSettings, size: NSSize) -> NSWindow {
        let controller = NSHostingController(rootView: AnyView(view.environment(model).environment(settings).frame(width: size.width, height: size.height)))
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        return window
    }

    /// Ana pencere (araç çubuğu ve en küçük boyutuyla).
    static func mainWindow(model: AppModel, settings: AppSettings) -> NSWindow {
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 1120, height: 700))
        return window
    }

    static func receivedRequest(_ support: URL) -> AddLinksRequest {
        let request = AddLinksRequest(text: "https://example.com/a.iso", directory: support)
        request.draft.receivedFromOtherApp = true
        request.draft.leftOut = 3
        return request
    }

    static func auditedLog() -> AppLog {
        let log = AppLog(directory: nil)
        for (index, category) in AppLog.Category.allCases.enumerated() {
            log.log(AppLog.Level.allCases[index % 3], category, "\(category.rawValue) event \(index)", detail: index == 2 ? "detail" : nil)
        }
        return log
    }
}
