// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Ana pencere (uzak tarayıcıda, rclone'un paylaşılan Google istemcisini kullanan bir Drive bağlantısı) ve oturum açma
/// sayfası (istemci kimliği adımı), uygulamadaki gibi araç çubuklu gerçek bir AppKit penceresinde birkaç genişlikte
/// düzenlenir. Sarılan metnin yüksekliği pencerenin boyutuna geri beslenirse AppKit "more Update Constraints in Window
/// passes than there are views" istisnasını atar; uygulamada bu, pencerenin donmasıyla bitmişti. Her durum ayrı bir alt
/// süreçte çalışır (exit test): istisna yalnızca o süreci düşürür, test başarısız olur. Pencere ekranın dışında öne
/// alınır (sayfa ancak görünür pencereye bağlanır), kullanıcı görmez. DESCARCATOR_SNAPSHOT_DIR verilirse son düzen PNG
/// olarak yazılır.
@Suite struct WindowLayoutTests {
    static let widths = [860, 900, 1000, 1120, 1400, 1800, 960]

    /// Durumlar: paylaşılan Google istemcisi uyarısı, istemci kimliği adımı, Descarcator istemcisine geçiş uyarısı ve
    /// yeniden oturum açma sayfası.
    @Test(arguments: ["tr", "en", "ro"], WindowLayoutHarness.Scenario.allCases)
    func remoteBrowserAndSignInSheetLayOutAtEveryWidth(language: String, scenario: WindowLayoutHarness.Scenario) async {
        let widths = Self.widths
        await #expect(processExitsWith: .success) { [language, scenario, widths = widths as [Int]] in
            // Düzen istisnasız döngüye girerse test takılmaz: süreç 97 koduyla biter.
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.run(language: language, scenario: scenario, widths: widths) }
            exit(code)
        }
    }

    /// Bağlantı sayfası küçük ekranlarda ekrana sığar: form uzunsa kendi içinde kaydırılır, düğmeler görünür kalır.
    /// En uzun formlar (S3 varsayılanları açık, Keystone 3, iCloud, SharePoint) 13 inçlik ekranlara yakın yüksekliklerde.
    @Test(arguments: [WindowLayoutHarness.Scenario.firstPageS3UploadDefaults, .firstPageKeystone3, .firstPageICloud,
                      .firstPageSharePoint, .editSignInConnection], [560, 640, 760])
    func connectionSheetFitsSmallScreens(scenario: WindowLayoutHarness.Scenario, screenHeight: Int) async {
        await #expect(processExitsWith: .success) { [scenario, screenHeight] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run {
                WindowLayoutHarness.run(language: "tr", scenario: scenario, widths: [860, 1120], sheetScreenHeight: CGFloat(screenHeight))
            }
            exit(code)
        }
    }

    /// Çıkarken yükleme bekleme penceresi (madde 44): sabit genişlikte, uzun hata metniyle de küçük ekranlara sığar.
    @Test(arguments: ["tr", "en", "ro"], [560, 640, 760])
    func quitUploadsPanelFitsSmallScreens(language: String, screenHeight: Int) async {
        await #expect(processExitsWith: .success) { [language, screenHeight] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runQuitPanel(language: language, screenHeight: CGFloat(screenHeight)) }
            exit(code)
        }
    }

    /// Sabit genişlikli yeni görünümler (Ayarlar › Birimler 600 nk, menü çubuğu penceresi 320 nk; her durumda birimler ve
    /// son açılanlar, uzun adlar) gerçek bir AppKit penceresinde istisnasız düzenlenir ve genişliklerini aşmaz.
    @Test(arguments: ["tr", "en", "ro"])
    func fixedWidthVolumeViewsLayOut(language: String) async {
        await #expect(processExitsWith: .success) { [language] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runFixedWidthViews(language: language) }
            exit(code)
        }
    }

    /// Aktarım satırları, sağdaki düğmeleriyle (Duraklat/Sürdür, Durdur, ✕), her durumda ve uzun adlarla her genişlikte
    /// hücrelerine sığar; ayrıntılar açıkken (en dar liste) de. Düzen istisnasız biter.
    /// Ayrıntılar açıkken ~960 noktadan dar pencere, satırlardan bağımsız olarak (boş listede ve karşılama ekranında da)
    /// AppKit'in düzen döngüsüne girer (yol haritası); bu yüzden o durumda 1000 noktadan geniş pencereler denenir.
    @Test(arguments: ["tr", "en", "ro"], [false, true])
    func transferRowButtonsStayInsideAtEveryWidth(language: String, inspector: Bool) async {
        let widths = inspector ? Self.widths.filter { $0 >= 1000 } : Self.widths
        await #expect(processExitsWith: .success) { [language, inspector, widths = widths as [Int]] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runTransferRows(language: language, inspector: inspector, widths: widths) }
            exit(code)
        }
    }

    /// Kenar çubuğunda bir süzgece tıklamak (fare olaylarıyla) seçimi ve vurguyu değiştirir; ayrıntı alanında o süzgecin
    /// içeriği ya da kendi boş hâli görünür, hiç aktarım yokken de (önceden her süzgeçte karşılama ekranı kalıyordu ve
    /// tıklamak hiçbir şeyi değiştirmiyor gibiydi). Boş hâller ve eşleşmeyen arama her genişlikte istisnasız düzenlenir.
    @Test(arguments: ["tr", "en", "ro"])
    func sidebarFiltersChangeTheContentWhenClicked(language: String) async {
        let widths = Self.widths
        await #expect(processExitsWith: .success) { [language, widths = widths as [Int]] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runFilterClicks(language: language, widths: widths) }
            exit(code)
        }
    }

    /// Uzak tarayıcının sayfaları (önceki sürümler…) küçük ekranlarda da sığar: uzun listeler kendi içinde kaydırılır.
    @Test(arguments: WindowLayoutHarness.Scenario.browserSheets, [560, 640, 760])
    func browserSheetsFitSmallScreens(scenario: WindowLayoutHarness.Scenario, screenHeight: Int) async {
        await #expect(processExitsWith: .success) { [scenario, screenHeight] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run {
                WindowLayoutHarness.run(language: "ro", scenario: scenario, widths: [860, 1120], sheetScreenHeight: CGFloat(screenHeight))
            }
            exit(code)
        }
    }
}

/// Ekranın dışında kalan pencere: AppKit ekrana çekmez.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
enum WindowLayoutHarness {

    enum Scenario: String, CaseIterable, Sendable, Codable {
        /// Uzak tarayıcı, rclone'un paylaşılan Google istemcisini kullanan Drive bağlantısı (uyarı şeridi).
        case browserSharedGoogle
        /// Oturum açma sayfası, paylaşılan istemci sorusu ve Google kılavuzu.
        case signInClientID
        /// Uzak tarayıcı, Descarcator'ın kaydı varken paylaşılan istemcili bağlantı (Yeniden Oturum Aç düğmeli şerit).
        case browserSwitchClient
        /// Yeniden oturum açma sayfası (başlık, alt başlık ve tarayıcı adımı).
        case reauthorization
        /// OneDrive drive sorusu, yalnızca adsız drive'larla: "Diğer drive'lar" açıklaması ve kimlik alanı.
        case oneDriveOtherDrives
        /// Yeni Bağlantı sayfasının ilk adımı, SharePoint (en uzun "… oturum açma hakkında" bağlantısı ve notlar).
        case firstPageSharePoint
        /// Oturum açılan bağlantının düzenlenmesi: yalnızca ad ve başlangıç klasörü, not ve Yeniden Oturum Aç düğmesi.
        case editSignInConnection
        /// En uzun ilk sayfa (OpenStack Swift Keystone 3) ve iCloud Drive'ın uyarı notu.
        case firstPageKeystone3
        case firstPageICloud
        /// Amazon S3, "Yeni yüklemeler için varsayılanlar" bölümü açık (beş alan ve açıklaması).
        case firstPageS3UploadDefaults
        /// Paylaşım bağlantısı sayfası, bağlantı oluşturulmuş (uzun imzalı adres, not, bitiş zamanı).
        case shareLinkCreated
        /// Önceki sürümler sayfası, uzun bir listeyle (kaydırılır).
        case versions
        /// Kenar çubuğunda her durumda düzenleme oturumları (uzun dosya ve bağlantı adları).
        case editingSessions
        /// "Taşı…" sayfası, uzun bir klasör listesiyle.
        case moveTo
        /// Tarayıcıda bir öğenin adı yerinde değiştiriliyor (metin alanı tablo hücresinde).
        case renaming
        /// Aynı adlı öğeler sayfası (yükleme, klasör çakışması: dört seçenek, uzun adlar).
        case sameName
        /// Kenar çubuğunda her durumda Finder birimleri ve son açılanlar (uzun adlar); araç çubuğunda Bağlamayı Kaldır.
        case volumesAndRecent

        /// Uzak tarayıcının açtığı sayfalar (bağlantı sayfası değil).
        static let browserSheets: [Scenario] = [.versions, .moveTo, .sameName]

        var opensSheet: Bool {
            ![.browserSharedGoogle, .browserSwitchClient, .shareLinkCreated, .editingSessions, .renaming, .volumesAndRecent].contains(self)
                && !Self.browserSheets.contains(self)
        }
    }

    /// - Parameter sheetScreenHeight: Verilirse sayfa bu ekran yüksekliğine sığmalıdır.
    /// - Returns: Çıkış kodu (0 başarı; 3 sayfa açılmadı; 4 sayfa ekran yüksekliğini aştı; 5 tarayıcı tablosu bulunamadı).
    static func run(language: String, scenario: Scenario, widths: [Int], sheetScreenHeight: CGFloat? = nil) -> Int32 {
        let suite = "DescarcatorLayout-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        // `client_id` yok: uyarı şeridi gösterilir.
        let drive = RemoteConnection(name: "tst-google", type: "drive")
        model.remotesForPreview([drive])
        model.browser = RemoteBrowserState(remote: drive, path: "", entries: (0..<12).map {
            RemoteEntry(path: "Belge \($0).pdf", name: "Belge \($0).pdf", size: 1_000_000, modified: nil, isDirectory: false)
        })
        model.sidebarSelection = .remote(drive.name)
        // Kenar çubuğunda "Bu ağda": uzun adlı sunucular tek satırda kalır.
        settings.discoverNearbyServers = true
        model.nearbyForPreview([NearbyServer(name: "Ev NAS", type: .sftp),
                                NearbyServer(name: "Çok uzun adlı bir ofis sunucusu (ikinci kat, arşiv odası)", type: .smb)])
        if scenario == .editingSessions { model.editingSessions = sampleEditingSessions(remote: drive) }
        if scenario == .volumesAndRecent {
            let others = [RemoteConnection(name: "babadogan2", type: "ftp"),
                          RemoteConnection(name: "test1-omnedrive with a very long connection name for the sidebar", type: "onedrive")]
            model.remotesForPreview([drive] + others)
            model.volumesForPreview(sampleVolumes(mountedName: drive.name, root: support))
            var history = ConnectionHistory()
            for (remote, path) in [(others[1].name, "Documents/Projects/2026/A folder with a long name that keeps going"),
                                   ("babadogan2", "public_html/wp-content/themes/descarcator"), (drive.name, "")] {
                history.record(remote: remote, path: path)
            }
            settings.connectionHistory = history
        }
        if scenario == .renaming {
            model.browserSelection = ["Belge 3.pdf"]
            model.renamingEntry = "Belge 3.pdf"
        }
        if scenario == .browserSwitchClient || scenario == .reauthorization {
            model.oauthRegistrations = OAuthRegistrations(clients: [.google: OAuthClient(id: "descarcator-duzen", secret: "")])
        }

        _ = NSApplication.shared
        // Uygulamadaki `Window` sahnesi gibi: en küçük boyut, araç çubuğu ve başlık pencereye taşınır.
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, sheetScreenHeight)
            .frame(minWidth: 860, minHeight: 520))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        layOut(window, width: 1120)
        // Finder'a sürükleme, tarayıcının AppKit tablosunu erişilebilirlik kimliğinden bulur.
        if scenario == .browserSharedGoogle, let content = window.contentView, RemoteDragOut.browserTable(in: content, columnTitles: RemoteDragOut.columnTitles(settings)) == nil {
            return 5
        }

        if scenario == .shareLinkCreated {
            let file = RemoteEntry(path: "Belge 1.pdf", name: "Belge 1.pdf", size: 1_000_000, modified: nil, isDirectory: false)
            let url = URL(string: "https://kova.s3.eu-west-1.amazonaws.com/Belge%201.pdf?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAEXAMPLE%2F20261024%2Feu-west-1%2Fs3%2Faws4_request&X-Amz-Date=20261024T182457Z&X-Amz-Expires=604800&X-Amz-SignedHeaders=host&X-Amz-Signature=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")!
            model.shareLinkRequest = ShareLinkRequest(remote: RemoteConnection(name: "s3", type: "s3"), entry: file,
                                                      preview: RemoteShareLink(url: url, expires: Date(timeIntervalSince1970: 1_792_900_000)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard window.attachedSheet != nil else { return 3 }
        } else if Scenario.browserSheets.contains(scenario) {
            presentBrowserSheet(scenario, model: model, remote: drive)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard window.attachedSheet != nil else { return 3 }
        } else if scenario.opensSheet {
            let client = RcloneClient(port: 1, user: "", password: "", transport: LoopbackTransport())
            let setup: RemoteSetup
            if scenario == .reauthorization {
                setup = RemoteSetup(name: "tst-google with a rather long connection name", profile: .googleDrive,
                                    mode: .reauthorize(original: ["type": "drive"]), usesDescarcatorClient: true,
                                    client: client, settings: settings) { _ in }
                setup.showForPreview(.browser(URL(string: "http://127.0.0.1:53682/auth?state=duzen")))
            } else if scenario == .oneDriveOtherDrives {
                setup = RemoteSetup(name: "OneDrive", profile: .oneDrive, client: client, settings: settings) { _ in }
                setup.showForPreview(.question(RcloneConfigStep(
                    state: "driveid_final", option: "config_driveid", help: "Select drive you want to use",
                    choices: [.init(value: "b!BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", help: " (personal)"),
                              .init(value: "b!CCC", help: "")])))
            } else {
                setup = RemoteSetup(name: "Drive", profile: .googleDrive, client: client, settings: settings) { _ in }
                setup.showForPreview(.question(RcloneConfigStep(
                    state: "client_id_warning", option: "config_shared_client_id", type: "bool", defaultValue: "false",
                    choices: [.init(value: "true", help: "Yes"), .init(value: "false", help: "No")], isExclusive: true)))
            }
            let formOnly = [.firstPageSharePoint, .editSignInConnection, .firstPageKeystone3, .firstPageICloud,
                            .firstPageS3UploadDefaults].contains(scenario)
            model.connectionSetupForPreview(formOnly ? nil : setup, configState: .encrypted)
            switch scenario {
            case .firstPageSharePoint:
                model.newConnectionRequest = NewConnectionRequest(draft: ConnectionDraft(name: "SP", profile: .sharePoint))
            case .firstPageKeystone3:
                model.newConnectionRequest = NewConnectionRequest(draft: ConnectionDraft(name: "os", profile: .swiftKeystone3))
            case .firstPageICloud:
                model.newConnectionRequest = NewConnectionRequest(draft: ConnectionDraft(name: "icloud", profile: .iCloudDrive))
            case .firstPageS3UploadDefaults:
                model.newConnectionRequest = NewConnectionRequest(draft: ConnectionDraft(name: "aws", profile: .amazonS3,
                                                                                         values: [.storageClass: "STANDARD_IA"]))
            case .editSignInConnection:
                model.newConnectionRequest = NewConnectionRequest(draft: ConnectionDraft(name: drive.name, profile: .googleDrive),
                                                                  mode: .edit(name: drive.name, section: ["type": "drive"]))
            default:
                model.newConnectionRequest = NewConnectionRequest()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            guard window.attachedSheet != nil else { return 3 }
        }
        for width in widths { layOut(window, width: width) }
        if let limit = sheetScreenHeight, let sheet = window.attachedSheet, sheet.frame.height > limit {
            FileHandle.standardError.write(Data("sheet \(Int(sheet.frame.height)) > screen \(Int(limit))\n".utf8))
            return 4
        }

        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"],
           let view = window.attachedSheet?.contentView ?? window.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let name = "\(language)-window-\(scenario.rawValue).png"
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
        }
        return 0
    }

    /// Her durumda birer Finder birimi (süreç yok; yalnızca kenar çubuğu çizilir).
    static func sampleVolumes(mountedName: String, root: URL) -> [FinderVolume] {
        let point = { (name: String) in root.appendingPathComponent("Volumes.noindex/\(name)", isDirectory: true) }
        return [
            FinderVolume(name: mountedName, mountPoint: point(mountedName), state: .mounted, pendingUploads: 128, failingUploads: 3),
            FinderVolume(name: "babadogan2", mountPoint: point("babadogan2"), state: .waitingForUploads, pendingUploads: 4),
            FinderVolume(name: "a mounting connection with a long name", mountPoint: point("m"), state: .mounting),
            FinderVolume(name: "unmounting", mountPoint: point("u"), state: .unmounting),
            FinderVolume(name: "test1-omnedrive with a very long connection name for the sidebar", mountPoint: point("o"),
                         state: .failed("Failed to create file system: couldn't fetch token: a long server message that goes on")),
        ]
    }

    /// Ayarlar › Birimler ve menü çubuğu penceresi, birimler ve geçmişle. - Returns: 0 başarı; 6 görünüm genişliğini aştı.
    static func runFixedWidthViews(language: String) -> Int32 {
        let suite = "DescarcatorLayout-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        settings.mountFolderPath = "/Users/someone/Library/Mobile Documents/a very long folder name for mounted volumes/Volumes.noindex"
        // "." ile başlayan adları engelleme açık: uyarı notu da sığmalı.
        settings.mountSkipDotFiles = true
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        let long = "test1-omnedrive with a very long connection name for the sidebar"
        model.remotesForPreview([RemoteConnection(name: "tst-google", type: "drive"), RemoteConnection(name: "babadogan2", type: "ftp"),
                                 RemoteConnection(name: long, type: "onedrive"), RemoteConnection(name: "unmounted", type: "sftp")])
        model.volumesForPreview(sampleVolumes(mountedName: "tst-google", root: support))
        var history = ConnectionHistory()
        history.record(remote: long, path: "Documents/Projects/2026/A folder with a long name that keeps going")
        history.record(remote: "babadogan2", path: "public_html")
        settings.connectionHistory = history
        _ = NSApplication.shared
        for (view, width) in [(AnyView(VolumeSettings()), 600), (AnyView(MenuBarContent()), 320)] {
            let controller = NSHostingController(rootView: view.environment(model).environment(settings).frame(width: CGFloat(width)))
            let window = OffscreenWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()
            for _ in 0..<3 {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            // Görünüm genişliğini aşmaz ve içerik gerçekten düzenlendi (birimler ve geçmiş satırları yüksekliği doldurur).
            let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > 200
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let content = window.contentView,
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-fixed-\(width).png"))
            }
            window.close()
            guard fits else {
                FileHandle.standardError.write(Data("view \(Int(window.frame.width))x\(Int(controller.view.fittingSize.height)) for \(width)\n".utf8))
                return 6
            }
        }
        return 0
    }

    /// Çıkış bekleme penceresi uygulamadaki gibi bir panelde: ekran yüksekliğine sığmalı (4) ve düzen istisnasız bitmeli.
    static func runQuitPanel(language: String, screenHeight: CGFloat) -> Int32 {
        let suite = "DescarcatorLayout-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.quitPendingUploads = 1_234
        model.quitUploadProblem = "couldn't upload public_html/wp-content/uploads/2026/10/a-very-long-file-name.jpg: 553 Could not create file: a long server message"
        _ = NSApplication.shared
        let host = NSHostingView(rootView: QuitUploadsView(model: model, settings: settings, quitNow: {}, cancel: {}))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        panel.orderFrontRegardless()
        defer { panel.close() }
        for _ in 0..<3 {
            panel.layoutIfNeeded()
            panel.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        guard panel.frame.width <= QuitUploadsView.width + 1, panel.frame.height <= screenHeight else {
            FileHandle.standardError.write(Data("panel \(Int(panel.frame.width))x\(Int(panel.frame.height)) > screen \(Int(screenHeight))\n".utf8))
            return 4
        }
        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = panel.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(language)-quit-uploads.png"))
        }
        return 0
    }

    /// Ana pencere uygulamadaki gibi (araç çubuğu ve başlık köprülü) ekranın dışında; `body` modeli hazırlar ve pencereyle
    /// çalışır. - Returns: `body`'nin çıkış kodu (2: ayarlar açılamadı).
    static func withMainWindow(language: String, prepare: (AppModel, AppSettings) -> Void,
                               body: (NSWindow, AppModel, AppSettings) -> Int32) -> Int32 {
        let suite = "DescarcatorLayout-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        prepare(model, settings)
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .frame(minWidth: 860, minHeight: 520))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        layOut(window, width: 1120)
        return body(window, model, settings)
    }

    /// Her durumda bir aktarım (uzun adlar, durdurulan dahil): satır düğmelerinin her biçimi görünür.
    static func sampleRowTransfers() -> [Transfer] {
        let long = "Un nume foarte lung pentru o arhivă descărcată de pe un server îndepărtat (copie de rezervă, octombrie 2026).tar.gz"
        let statuses: [(TransferStatus, EngineKind, TransferDirection)] = [
            (.downloading, .aria2, .download), (.queued, .rclone, .download), (.seeding, .transmission, .download),
            (.paused, .aria2, .download), (.uploading, .rclone, .upload), (.failed, .aria2, .download),
            (.completed, .transmission, .download), (.stopped, .rclone, .download),
        ]
        return statuses.enumerated().map { index, item in
            Transfer(id: TransferID(engine: item.1, native: "r\(index)"), name: index.isMultiple(of: 2) ? long : "dosya-\(index).iso",
                     status: item.0, direction: item.2, totalBytes: 6_100_000_000, completedBytes: 2_450_000_000,
                     downloadSpeed: 18_400_000, uploadSpeed: 820_000, etaSeconds: 198, connections: 8, ratio: 1.49,
                     errorMessage: item.0 == .failed ? "Resource not found: a rather long server message that keeps going" : nil,
                     addedAt: Date(timeIntervalSince1970: 1_792_800_000 + Double(index)))
        }
    }

    /// Penceredeki AppKit tabloları (SwiftUI listeleri `NSTableView` alt sınıflarıdır).
    static func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables(in:))
    }

    /// Aktarım listesi: kenar çubuğunun sağındaki tablo (kenar çubuğu en soldadır).
    static func transferTable(in window: NSWindow) -> NSTableView? {
        guard let content = window.contentView else { return nil }
        let candidates = tables(in: content).filter { $0.window != nil && $0.convert($0.bounds, to: nil).minX > 1 }
        return candidates.max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// Kenar çubuğu: en soldaki tablo.
    static func sidebarTable(in window: NSWindow) -> NSTableView? {
        guard let content = window.contentView else { return nil }
        return tables(in: content).filter { $0.window != nil }.min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// Satıra tıklamanın tabloda yaptığı seçim değişikliği: `selectRowIndexes` tablonun temsilcisine tıklamadaki gibi
    /// bildirilir ve SwiftUI seçim bağını günceller. Sentezlenmiş fare olayları kullanılmaz: test süreci etkin uygulama
    /// olmadığından pencere anahtar olamaz ve ilk tıklama yalnızca pencereyi öne almaya harcanır.
    static func click(_ table: NSTableView, row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    private static func settle(_ window: NSWindow) {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        }
    }

    /// Kenar çubuğunun sağındaki alanın (ayrıntı) çizimi.
    static func detailImage(_ window: NSWindow, sidebar: NSTableView) -> Data? {
        guard let content = window.contentView else { return nil }
        let edge = content.convert(sidebar.convert(sidebar.bounds, to: nil), from: nil).maxX + 1
        let rect = NSRect(x: edge, y: 0, width: content.bounds.width - edge, height: content.bounds.height)
        guard let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        content.cacheDisplay(in: rect, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// Süzgeçlere tıklama, vurgu, içerik ve boş hâller.
    /// - Returns: 0 başarı; 10 kenar çubuğu bulunamadı; 11 tıklama süzgeci seçmedi; 12 vurgu seçimi izlemedi;
    ///   13 ayrıntı alanı değişmedi; 14 beklenmeyen boş hâl.
    static func runFilterClicks(language: String, widths: [Int]) -> Int32 {
        withMainWindow(language: language) { model, _ in
            model.injectForPreview([])
            model.sidebarSelection = .filter(.all)
        } body: { window, model, _ in
            settle(window)
            guard let sidebar = sidebarTable(in: window), sidebar.selectedRow >= 0 else { return 10 }
            let allRow = sidebar.selectedRow
            func fail(_ code: Int32, _ message: String) -> Int32 {
                FileHandle.standardError.write(Data("\(message)\n".utf8))
                return code
            }
            // Hiç aktarım yok: her tıklama süzgeci seçer, vurgu izler, ayrıntı alanı değişir.
            var previous = detailImage(window, sidebar: sidebar)
            for (index, filter) in TransferFilter.allCases.enumerated().dropFirst() + [(0, .all)] {
                click(sidebar, row: allRow + index)
                settle(window)
                guard model.sidebarSelection == .filter(filter) else {
                    return fail(11, "click on \(filter) selected \(model.sidebarSelection)")
                }
                guard sidebar.selectedRow == allRow + index else { return fail(12, "highlight \(sidebar.selectedRow) for \(filter)") }
                guard model.transferListEmptyState == (filter == .all ? .welcome : .filter(filter)) else {
                    return fail(14, "\(filter): \(String(describing: model.transferListEmptyState))")
                }
                let image = detailImage(window, sidebar: sidebar)
                guard image != nil, image != previous else { return fail(13, "detail did not change for \(filter)") }
                previous = image
            }
            // Seçim koddan değişince (ör. "Tüm Aktarımları Göster") vurgu da izler.
            model.injectForPreview([Transfer(id: TransferID(engine: .aria2, native: "p"), name: "paused.iso", status: .paused)])
            for (index, filter) in TransferFilter.allCases.enumerated().reversed() {
                model.sidebarSelection = .filter(filter)
                settle(window)
                guard sidebar.selectedRow == allRow + index else { return fail(12, "highlight \(sidebar.selectedRow) for set \(filter)") }
                let expected: TransferListEmptyState? = [.all, .paused].contains(filter) ? nil : .filter(filter)
                guard model.transferListEmptyState == expected else { return fail(14, "\(filter) with a paused transfer") }
                for width in widths { layOut(window, width: width) }
                layOut(window, width: 1120)
            }
            // Eşleşmeyen arama.
            model.sidebarSelection = .filter(.paused)
            settle(window)
            let list = detailImage(window, sidebar: sidebar)
            model.searchText = "a search that matches nothing in the list at all"
            settle(window)
            guard model.transferListEmptyState == .search(query: model.searchText, filter: .paused) else { return fail(14, "search") }
            guard detailImage(window, sidebar: sidebar) != list else { return fail(13, "search result did not change") }
            for width in widths { layOut(window, width: width) }
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = window.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-window-empty-search.png"))
            }
            return 0
        }
    }

    /// Aktarım satırları her genişlikte: liste pencerenin içinde ve her satır (düğmeleriyle) hücresinin genişliğine sığar.
    /// SwiftUI düğmeleri AppKit görünümü olmadığı ve ekran dışı pencerede erişilebilirlik ağacı kurulmadığı için satırın
    /// kendisi hücre genişliğinde ölçülür: sığmayan satır daha geniş bir boyut ister.
    /// - Returns: 0 başarı; 7 liste bulunamadı; 8 satır hücresine sığmıyor; 9 liste pencerenin dışında.
    static func runTransferRows(language: String, inspector: Bool, widths: [Int]) -> Int32 {
        let transfers = sampleRowTransfers()
        return withMainWindow(language: language) { model, _ in
            model.injectForPreview(transfers)
            model.sidebarSelection = .filter(.all)
            model.selection = [transfers[0].id]
            model.isInspectorVisible = inspector
        } body: { window, model, settings in
            for width in widths {
                layOut(window, width: width)
                layOut(window, width: width)
                guard let table = transferTable(in: window), table.numberOfRows == transfers.count,
                      let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) else {
                    FileHandle.standardError.write(Data("no transfer list at \(width)\n".utf8))
                    return 7
                }
                let listFrame = table.convert(table.visibleRect, to: nil)
                guard listFrame.minX >= 0, listFrame.maxX <= window.frame.width + 0.5 else {
                    FileHandle.standardError.write(Data("list \(listFrame) outside \(window.frame.width) at \(width)\n".utf8))
                    return 9
                }
                let available = cell.frame.width
                for transfer in transfers {
                    let row = NSHostingController(rootView: TransferRow(transfer: transfer, model: model, settings: settings))
                    let size = row.sizeThatFits(in: CGSize(width: available, height: .greatestFiniteMagnitude))
                    guard size.width <= available + 0.5 else {
                        FileHandle.standardError.write(Data("row \(transfer.status) needs \(size.width) > \(available) at \(width)\n".utf8))
                        return 8
                    }
                }
            }
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = window.contentView,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-window-rows\(inspector ? "-inspector" : "").png"))
            }
            return 0
        }
    }


    /// Her durumda birer düzenleme oturumu (dosyalar diskte yok; yalnızca kenar çubuğu çizilir).
    static func sampleEditingSessions(remote: RemoteConnection) -> [EditingSession] {
        let states: [EditingSession.State] = [.downloading, .editing, .modified, .uploading, .conflict,
                                              .failed("530 Login incorrect: a long server message that goes on")]
        return states.enumerated().map { index, state in
            let folder = URL(fileURLWithPath: "/tmp/descarcator-layout/\(index)", isDirectory: true)
            let name = index == 2 ? "a-very-long-template-file-name-for-the-theme-header.php" : "index-\(index).php"
            return EditingSession(id: UUID(), remote: remote, path: "public_html/\(name)", folder: folder,
                                  file: folder.appendingPathComponent("edit/\(name)"), state: state)
        }
    }

    /// Uzak tarayıcının sayfasını örnek verilerle açar (rclone'a gidilmez).
    static func presentBrowserSheet(_ scenario: Scenario, model: AppModel, remote: RemoteConnection) {
        let file = RemoteEntry(path: "public_html/index.php", name: "index.php", size: 4_096, modified: nil, isDirectory: false)
        switch scenario {
        case .versions:
            let start = Date(timeIntervalSince1970: 1_792_900_000)
            let versions = (0..<14).map { index in
                RemoteVersion(fs: index.isMultiple(of: 3) ? "\(remote.name),versions=true:" : remote.fs,
                              path: "public_html/.descarcator-versions/index-v\(index).php", size: Int64(4_000 + index),
                              date: start.addingTimeInterval(Double(-index) * 3_600), source: index.isMultiple(of: 3) ? .server : .descarcator)
            }
            model.versionsRequest = VersionsRequest(remote: remote, entry: file, preview: versions)
        case .moveTo:
            let folders = (0..<20).map { RemoteEntry(path: "Klasör \($0)", name: "Klasör \($0) with a fairly long folder name", size: nil,
                                                     modified: nil, isDirectory: true) }
            model.moveRequest = MoveRequest(remote: remote, entries: [file, file], startPath: "public_html/assets/images/2026", preview: folders)
        case .sameName:
            let names = (0..<10).map { "a rather long theme template file name number \($0).php" }
            model.sameNameRequest = SameNameRequest(direction: .upload, remote: remote, folder: "public_html", conflicts: names, foldersConflict: true)
        default:
            break
        }
    }

    /// Pencereyi (ve bağlı sayfayı) bu genişliğe getirir ve AppKit'in düzen ve çizim geçişlerini çalıştırır.
    private static func layOut(_ window: NSWindow, width: Int) {
        window.setContentSize(NSSize(width: width, height: 700))
        for target in [window, window.attachedSheet].compactMap({ $0 }) {
            target.layoutIfNeeded()
            target.displayIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
}
