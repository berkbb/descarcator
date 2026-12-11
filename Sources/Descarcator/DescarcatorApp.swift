// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
@preconcurrency import QuickLookUI
import SwiftUI
import UserNotifications

/// Giriş noktası. `NSApp`'ın sınıfı ona ilk erişimde belirlenir: SwiftUI'den önce `DescarcatorApplication` kurulur (madde 60).
@main
enum DescarcatorMain {
    @MainActor static func main() {
        _ = makeApplication()
        DescarcatorApp.main()
    }

    /// - Returns: Paylaşılan uygulama nesnesi; ilk erişimse `DescarcatorApplication`.
    @MainActor static func makeApplication() -> NSApplication { DescarcatorApplication.shared }
}

/// Madde 60: AppKit, bir pencereye bağlı sayfa (sheet) açıkken `terminate:`'i temsilciye sormadan sessizce reddeder. Çık menü
/// öğesi, menü çubuğu penceresinin Çık düğmesi, Dock › Çık, AppleScript "quit" ve oturum kapatma hepsi `terminate:`'ten geçer;
/// istek AppKit karar vermeden önce `terminateRoute`'a sorulur (sayfa açıksa ⌘Q'nun yolu, `AppDelegate.terminateRequested`).
final class DescarcatorApplication: NSApplication {
    /// - Returns: true: istek orada işlendi, AppKit'e ayrıca gitmez. nil ya da false: AppKit'in olağan yolu.
    var terminateRoute: ((Any?) -> Bool)?

    override func terminate(_ sender: Any?) {
        if terminateRoute?(sender) == true { return }
        super.terminate(sender)
    }
}

struct DescarcatorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings = AppSettings.shared
    @State private var model = AppModel.shared

    var body: some Scene {
        Window(settings.t(.appName), id: WindowID.main) {
            ContentView()
                .environment(model)
                .environment(settings)
                .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight)
                .task {
                    await model.launch()
                    // Güncelleme izni (ilk açılışta bir kez; kardeş uygulamalardaki gibi).
                    model.presentUpdateConsentIfPending()
                }
        }
        .defaultSize(width: 1120, height: 700)
        .commands { AppCommands(model: model, settings: settings) }

        // Tarayıcı pencereleri (madde 37): değer oturumun kimliğidir; Finder'daki gibi sekmelerde birleşebilir. Açılışta geri
        // yüklenmez (yalnızca ana pencerenin tarayıcısı geri gelir).
        WindowGroup(settings.t(.browserWindowTitle), id: WindowID.browser, for: UUID.self) { $id in
            BrowserWindow(id: $id)
                .environment(model)
                .environment(settings)
                .frame(minWidth: BrowserWindowLayout.minWidth, minHeight: BrowserWindowLayout.minHeight)
        }
        .defaultSize(BrowserWindowLayout.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window(settings.t(.menuAbout), id: WindowID.about) {
            AboutView()
                .environment(model)
                .environment(settings)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // İstatistikler ve İleti Günlüğü (madde 25): Pencere menüsünden açılır.
        Window(settings.t(.menuStatistics), id: WindowID.statistics) {
            StatisticsView()
                .environment(model)
                .environment(settings)
        }
        .defaultSize(StatisticsView.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window(settings.t(.menuMessageLog), id: WindowID.messageLog) {
            MessageLogView()
                .environment(model)
                .environment(settings)
        }
        .defaultSize(MessageLogView.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // Uygulama Günlüğü: Descarcator'ın kendi olayları (motorların çıktısı İleti Günlüğü'ndedir).
        Window(settings.t(.menuAppLog), id: WindowID.appLog) {
            AppLogView(store: AppLogStore.shared)
                .environment(settings)
                .frame(minWidth: AppLogView.minWidth, minHeight: AppLogView.minHeight)
        }
        .defaultSize(AppLogView.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // Tanılama raporu (madde 118): kaydetmeden önce tamamı gösterilir; hiçbir yere gönderilmez.
        Window(settings.t(.diagnosticsTitle), id: WindowID.diagnosticReport) {
            DiagnosticReportView()
                .environment(model)
                .environment(settings)
        }
        .defaultSize(DiagnosticReportView.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // Yardım sayfası (madde 133): uygulamanın içinde, üç dilde; hiçbir şey yüklemez.
        Window(settings.t(.menuHelp), id: WindowID.help) {
            HelpView()
                .environment(settings)
                .frame(minWidth: HelpView.minWidth, minHeight: HelpView.minHeight)
        }
        .defaultSize(HelpView.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // Aktarım geçmişi (madde 72): biten, hata veren, durdurulan ve kaldırılan aktarımlar.
        Window(settings.t(.menuTransferHistory), id: WindowID.transferHistory) {
            TransferHistoryView(model: model)
                .environment(settings)
                .frame(minWidth: TransferHistoryView.minWidth, minHeight: TransferHistoryView.minHeight)
        }
        .defaultSize(TransferHistoryView.defaultSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView()
                .environment(model)
                .environment(settings)
        }

        // Çıkış kesinleşince menü çubuğu simgesi de hemen kalkar (ayar değişmez).
        let showsMenuBarExtra = Self.showsMenuBarExtra(settings: settings, model: model)
        MenuBarExtra(isInserted: Binding(get: { showsMenuBarExtra }, set: { settings.showMenuBarIcon = $0 })) {
            MenuBarContent()
                .environment(model)
                .environment(settings)
        } label: {
            MenuBarLabel(isActive: model.activeCount > 0, title: settings.t(.appName),
                         speeds: settings.showMenuBarSpeed ? model.speedTexts : (download: nil, upload: nil))
        }
        .menuBarExtraStyle(.window)
    }

    static func showsMenuBarExtra(settings: AppSettings, model: AppModel) -> Bool {
        settings.showMenuBarIcon && !model.hidesInterfaceForQuit
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let dock = DockProgress()
    private var terminating = false
    /// Çıkmak için ⌘Q'yu basılı tutma (Ayarlar › Genel). İlk kullanımda kurulur: testlerin kurduğu temsilci paylaşılan
    /// ayarlara dokunmaz.
    private lazy var quitHold = QuitHoldController(settings: currentSettings())
    /// Son pencere ve Dock kuralının (madde 88) okuduğu ve başka uygulamaların açtırdıklarını (`application(_:open:)`, madde
    /// 140) alan model ve ayarlar. Testler kendi geçici modelini verir: paylaşılan model kullanıcının destek klasörünü kullanır.
    var currentModel: () -> AppModel = { AppModel.shared }
    var currentSettings: () -> AppSettings = { AppSettings.shared }
    /// Çıkış az önce onaylandı (⌘Q basılı tutuldu ya da onay penceresi bizden geldi): `applicationShouldTerminate` yeniden
    /// sormaz. Yalnızca `NSApp.terminate` çağrısı süresince doğrudur.
    private var quitConfirmed = false
    /// Hizmetler menüsünün girdileri: Finder hizmeti "Descarcator ile İndir" (madde 6) ve seçilen metnin bağlantıları
    /// "Bağlantıları Descarcator ile İndir" (madde 8); hizmet uygulamayı başlatabildiği için açılış bitmeden kurulur.
    private let finderService = FinderServiceProvider()
    /// Madde 61: çıkış sürerken gelen yeniden açma isteği ve adresler (`ReopenWhileQuitting`).
    private var reopenWhileQuitting = ReopenWhileQuitting()
    /// Çıkışın sonunda paketin yeni bir örneğini açar (`AppRelaunch`). Testler kendi kaydedicisini verir: hiçbir şey açılmaz.
    /// - Returns: nil: açıldı; değilse nedeni.
    var relaunch: @MainActor ([URL]) async -> String? = { await AppRelaunch.launchNewInstance(opening: $0) }
    /// Çıkış onayının penceresi. Testler kendi yanıtını verir.
    var runQuitConfirmation: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    /// `.terminateLater`'dan sonra AppKit'e verilen yanıt. Testler kaydeder: test süreci kapanmaz.
    var replyToTerminate: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        routeTerminate(of: NSApp)
        NSApp.servicesProvider = finderService
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return }
        // Bildirim düğmeleri (madde 68): uygulama bir düğmeyle açılsa da tıklama kaybolmasın diye açılış bitmeden kurulur.
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationPresenter.shared
        center.setNotificationCategories(NotificationActions.categories { AppSettings.shared.t($0) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Uygulama çökerse ya da sonlandırılırsa motorlar yetim kalmasın (bkz. ChildProcessGuard).
        ChildProcessGuard.installCrashHandlers()
        // Yeni derlemenin ilk açılışında Launch Services kaydı tazelenir: Finder yeni belge simgelerini ve tür iddialarını
        // yükseltmeden sonra elle lsregister gerekmeden görür.
        FinderIconRefresh.registerIfBuildChanged()
        AppSettings.shared.applyAppearance()
        let model = AppModel.shared
        model.onActivityChange = { [dock, weak model] in
            guard let model else { return }
            let speeds = model.settings.showDockSpeed ? model.speedTexts : (download: nil, upload: nil)
            dock.update(fraction: model.combinedFraction, active: model.activeCount > 0,
                        enabled: model.settings.showDockProgress, downloadSpeed: speeds.download, uploadSpeed: speeds.upload)
        }
        // Pencere açılmadan (Finder'dan bir .torrent ya da magnet bağlantısıyla) başlatılsa da motorlar hazırlanır.
        Task { await model.launch() }
        // Dock rozeti ve ilerleme çubuğu bildirim ayarlarındaki simge göstergesine bağlıdır. Sonra izin, ana pencerenin
        // bandı ve Ayarlar için ana aktörün dışında okunur (madde 450; açılışta izin sorulup sorulmayacağı değişmedi).
        Task {
            await model.requestBadgePermissionIfNeeded()
            await model.refreshNotificationPermission()
        }
        // ⌘Q: basılı tutma göstergesi ve sayfa açıkken çıkış.
        quitHold.activeTransfers = { [weak model] in model?.activeCount ?? 0 }
        quitHold.requestQuit = { [weak self] confirmed in self?.requestQuit(confirmedByHold: confirmed) }
        quitHold.canHandle = { [weak self] in NSApp.modalWindow == nil && self?.terminating != true }
        quitHold.install()
        // Boşluk'un Hızlı Bakış kısayolu yalnızca ana pencerenin listelerinde (madde 66).
        QuickLookKeys.install()
        // Hizmetler menüsünün girdileri oturumu kapatıp açmadan görünsün (madde 96; yalnızca gerçek pakette).
        DynamicServices.refreshAtLaunch()
    }

    // MARK: Hızlı Bakış paneli (madde 155)

    /// `QLPreviewPanel` anahtar pencere değişince denetleyicisini yanıtlayıcı zincirinde arar; uygulama temsilcisi zincirin
    /// sonundadır. Panel kabul eden ilk yanıtlayıcıya geçer, o bırakınca temsilciye döner ve paylaşılan denetleyiciye verilir.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            guard let panel else { return }
            QuickLookPanelController.shared.takeControl(of: panel)
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            guard let panel else { return }
            QuickLookPanelController.shared.controlEnded(panel)
        }
    }

    /// Klavyeden gelen çıkış isteği (⌘Q) ve sayfa açıkken gelen her çıkış isteği (madde 60). Basılı tutma onay sayılır;
    /// değilse (ayar kapalı, sayfa açık) onay gerekiyorsa önce sorulur. Sonra pencerelere bağlı sayfalar kapatılır: AppKit
    /// sayfa açıkken `terminate:`'i sessizce reddeder (2026-10-27'de AppKit ve SwiftUI sayfalarıyla denendi; sayfa kapatılınca
    /// SwiftUI kendi durumunu da günceller). - Parameter sender: `terminate:`'in göndereni (menü öğesi, Apple olayı).
    func requestQuit(confirmedByHold: Bool, sender: Any? = nil) {
        let model = currentModel()
        if confirmedByHold {
            model.appLog.info(.app, "Quit confirmed by holding ⌘Q (\(model.activeCount) active transfer(s))")
        } else if !confirmQuitIfNeeded() {
            quitHold.quitDidNotHappen()
            return
        }
        for window in NSApp.windows { Self.endSheets(of: window) }
        quitConfirmed = true
        NSApp.terminate(sender)
        quitConfirmed = false
        // Çıkış başlamadıysa (ör. reddedildi) sonraki ⌘Q yeniden basılı tutmayla çalışır.
        if !terminating { quitHold.quitDidNotHappen() }
    }

    /// Madde 60: `DescarcatorApplication.terminate(_:)` AppKit karar vermeden önce `terminateRequested`'a sorar.
    func routeTerminate(of app: NSApplication) {
        (app as? DescarcatorApplication)?.terminateRoute = { [weak self] sender in self?.terminateRequested(sender) ?? false }
    }

    /// AppKit'e varmadan önce her çıkış isteği (Çık menü öğesi, menü çubuğu penceresinin Çık düğmesi, Dock › Çık,
    /// AppleScript, oturum kapatma). Bir pencereye bağlı sayfa açıkken AppKit isteği sessizce reddederdi: istek ⌘Q'nun yolundan
    /// gider (gerekiyorsa onay, sonra sayfalar kapatılır ve yeniden `terminate:`). Sayfa yokken, onay az önce verilmişken,
    /// çıkış sürerken ya da kalıcı bir panel açıkken AppKit'in olağan yolu (onay `applicationShouldTerminate`'te).
    /// - Returns: true: istek burada işlendi.
    func terminateRequested(_ sender: Any?) -> Bool {
        guard !quitConfirmed, !terminating, NSApp.modalWindow == nil, NSApp.windows.contains(where: { $0.attachedSheet != nil }) else {
            return false
        }
        currentModel().appLog.info(.app, "Quit requested while a sheet is open; the sheet closes after the confirmation")
        requestQuit(confirmedByHold: false, sender: sender)
        return true
    }

    /// Pencerenin sayfasını (ve sayfanın sayfasını) kapatır.
    static func endSheets(of window: NSWindow) {
        guard let sheet = window.attachedSheet else { return }
        endSheets(of: sheet)
        window.endSheet(sheet)
    }

    /// Etkin aktarım varken (ayar açıksa) çıkış onayı. - Returns: true: çıkılır.
    private func confirmQuitIfNeeded() -> Bool {
        let model = currentModel()
        let settings = currentSettings()
        guard settings.confirmQuit, model.activeCount > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = settings.t(.quitConfirmTitle)
        alert.informativeText = settings.t(.quitConfirmMessage, model.activeCount)
        alert.addButton(withTitle: settings.t(.quitConfirmButton))
        alert.addButton(withTitle: settings.t(.buttonCancel))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = settings.t(.quitConfirmSuppress)
        model.logSystemAlert(.quitConfirmTitle, detail: alert.messageText + "\n" + alert.informativeText)
        let response = runQuitConfirmation(alert)
        if alert.suppressionButton?.state == .on { settings.confirmQuit = false }
        guard response == .alertFirstButtonReturn else {
            model.appLog.info(.app, "Quit cancelled in the confirmation")
            return false
        }
        return true
    }

    /// Uygulamaya dönülünce (ör. Terminal'de `rclone config` sonrası) bağlantı listesi yenilenir.
    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await AppModel.shared.rcloneConfigChanged() }
        // Giriş öğesi Sistem Ayarları'nda onaylanmış ya da kapatılmış olabilir.
        AppModel.shared.refreshLoginItemStatus()
        // Madde 475: macOS'un engellediği klasörlere burada yazma denemesi yapılmaz (soru açabilirdi); Yeniden Dene kalır.
        // Bildirim izni de (madde 450): bant yeni duruma göre görünür ya da kalkar.
        Task { await AppModel.shared.refreshNotificationPermission() }
    }

    /// Finder'dan açılan .torrent / .metalink dosyaları, magnet: bağlantıları, tarayıcı eklentisinin descarcator: adresleri
    /// (madde 8) ve Descarcator'ı adıyla seçen bir uygulamanın açtırdığı http, https ve ftp adresleri (madde 140); son ikisi
    /// yalnızca Bağlantı Ekle sayfasını doldurur (`AppModel.openFromOtherApp`).
    /// Çıkış sürerken (madde 61) gelenler işlenmez: saklanır ve çıkışın sonunda açılan yeni örneğe gönderilir.
    func application(_ application: NSApplication, open urls: [URL]) {
        let model = currentModel()
        guard !model.isQuitting else {
            reopenWhileQuitting.keep(urls)
            model.appLog.info(.app, "Quit: \(urls.count) item(s) opened while quitting are kept for a new instance")
            return
        }
        model.openFromOtherApp(urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateLater }
        let model = currentModel()
        let settings = currentSettings()
        // Menüden, menü çubuğu penceresinden, Dock'tan, oturum kapatılırken ya da koddan gelen çıkış eskisi gibi sorar;
        // ⌘Q'yu basılı tutmak (ya da `requestQuit`'in kendi onayı) onay sayılır.
        if !quitConfirmed, !confirmQuitIfNeeded() { return .terminateCancel }
        // Motorlar düzgünce kapatılır (aria2 oturumu, Transmission durum dosyaları); sonra uygulama kapanır. Finder
        // birimlerinin önbelleğinde yüklenmeyi bekleyen dosyalar varsa önce onlar beklenir (ilerleme, "Şimdi Çık" ya da
        // "Vazgeç"): birimler kaldırılınca rclone bekleyen yüklemeleri bir sonraki bağlamaya bırakır.
        // Çıkış kesinleşince arayüz hemen gizlenir, motorlar arka planda durdurulur (`QuitFlow`).
        terminating = true
        Task {
            await QuitFlow.finish(QuitSteps(
                hasPendingUploads: { model.hasMountedVolumes ? await model.pendingMountUploads(flush: true) > 0 : false },
                runUploadsPanel: {
                    model.appLog.info(.volume, "Quit waits for pending volume uploads")
                    let quits = await QuitUploadsPanel.run(model: model, settings: settings)
                    if !quits {
                        model.appLog.info(.volume, "Quit cancelled while volume uploads were pending")
                        self.terminating = false
                        self.quitHold.quitDidNotHappen()
                    }
                    return quits
                },
                hasMovesInFlight: { !model.movingTransfers.isEmpty },
                runMovesPanel: {
                    model.appLog.info(.app, "Quit waits for \(model.movingTransfers.count) move(s) of data in flight")
                    let quits = await QuitMovesPanel.run(model: model, settings: settings)
                    if !quits {
                        model.appLog.info(.app, "Quit cancelled while data was being moved")
                        self.terminating = false
                        self.quitHold.quitDidNotHappen()
                    }
                    return quits
                },
                hideInterface: { QuitFlow.hideInterface(model: model) },
                prepare: {
                    await model.prepareForTermination()
                    await self.relaunchIfReopenedWhileQuitting()
                },
                reply: { self.replyToTerminate($0) }))
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Menü çubuğu simgesi açıkken uygulama (ve torrent gönderimi) pencere kapansa da sürer. Simge kapalıyken de bir iş
        // sürüyorsa (madde 88: aktarımlar, gönderim, diski bekleyenler, Finder birimleri, düzenleme oturumları) uygulama
        // Dock'ta açık kalır; onay penceresi "bir daha sorma" ile kapatılmış olsa da hiçbir aktarım sessizce durmaz.
        let model = currentModel()
        let showsMenuBarIcon = currentSettings().showMenuBarIcon
        let work = model.lastWindowWork
        let terminates = LastWindowRule.terminatesAfterLastWindowClosed(showsMenuBarIcon: showsMenuBarIcon, isQuitting: model.isQuitting,
                                                                         work: work)
        if !terminates, !showsMenuBarIcon, !model.isQuitting {
            model.appLog.info(.app, "Last window closed; the app keeps running (transfers \(work.transfers), waiting for disk "
                + "\(work.waitingForDisk), seeding \(work.seeding), volumes \(work.volumes), editing \(work.editingSessions))")
        }
        return terminates
    }

    /// Çıkışın sonu (motorlar durdu, AppKit'e "çık" denmeden hemen önce): çıkış sürerken uygulama yeniden açıldıysa ya da
    /// ona adres açtırıldıysa paketin yeni bir örneği açılır ve saklanan adresler ona gönderilir (madde 61).
    /// - Returns: Yeni örnek istendi mi.
    @discardableResult
    func relaunchIfReopenedWhileQuitting() async -> Bool {
        guard let urls = reopenWhileQuitting.take() else { return false }
        let model = currentModel()
        model.appLog.info(.app, "Quit: the app was opened again while quitting; opening a new instance (\(urls.count) item(s))")
        if let failure = await relaunch(urls) {
            model.appLog.warning(.app, "Quit: the new instance could not be opened (\(failure))")
        }
        return true
    }

    /// Dock simgesine tıklanınca (madde 88): görünen pencere yoksa ana pencere açılır (son pencere kapatılıp uygulama iş
    /// sürdüğü için açık kaldıysa da); çıkış sürerken hiçbir pencere geri gelmez: istek saklanır, çıkış bitince uygulama
    /// yeniden açılır (madde 61).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let model = currentModel()
        switch LastWindowRule.reopen(hasVisibleWindows: flag, isQuitting: model.isQuitting) {
        case .presentMainWindow:
            model.presentMainWindow()
            return false
        case .systemDefault:
            return true
        case .ignore:
            if reopenWhileQuitting.request() {
                model.appLog.info(.app, "Quit: the app was opened again while quitting; it opens again when the engines stop")
            }
            return false
        }
    }
}

/// Uygulama öndeyken de bildirim gösterilir; bildirime tıklanınca ana pencere açılır, düğmeye tıklanınca (madde 68)
/// aktarım yeniden aranıp düğmenin işi yapılır (`AppModel.handleNotificationTap`).
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        guard let tap = NotificationTap(actionIdentifier: response.actionIdentifier, category: content.categoryIdentifier,
                                        userInfo: content.userInfo) else { return }
        // Yanıt hemen biter (Copiator'daki gibi); iş, açılışı beklese de uygulamada sürer.
        Task { @MainActor in await Self.deliver(tap) }
    }

    /// Düğme, uygulamayı açtıysa açılış (kayıtlar, motorlar) bitince işlenir; bildirimin kendisi eskisi gibi hemen.
    @MainActor private static func deliver(_ tap: NotificationTap) async {
        let model = AppModel.shared
        if tap.waitsForLaunch, !model.launchFinished {
            guard await model.waitForLaunch(timeout: ShortcutActions.launchTimeout), !model.isTerminating else { return }
        }
        await model.handleNotificationTap(tap)
    }
}

struct AppCommands: Commands {
    let model: AppModel
    let settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    /// Öndeki tarayıcı penceresinin oturumu (madde 37); nil: komutlar ana pencerenin tarayıcısında çalışır.
    @FocusedValue(\.browserSession) private var focusedBrowser: BrowserSession?

    var body: some Commands {
        // Uygulama Finder'dan bir dosyayla başlatıldığında SwiftUI ana pencereyi açmayabilir; açma eylemi modele verilir.
        let _ = model.registerWindowOpener { [openWindow] in openWindow(id: WindowID.main) }
        let _ = model.registerBrowserWindowOpener { [openWindow] id in openWindow(id: WindowID.browser, value: id) }
        // Git menüsü, Hızlı Bakış ve Bağlantıyı Kes öndeki tarayıcıda çalışır.
        let browsing = focusedBrowser ?? (model.isBrowsingRemote ? model.mainBrowser : nil)
        CommandGroup(replacing: .appInfo) {
            Button(settings.t(.menuAbout)) { openWindow(id: WindowID.about) }
            // Kardeş uygulamalardaki sıra: önce motorların (her birinin kendi öğesi), sonra uygulamanın güncellemeleri.
            ForEach(EngineKind.allCases, id: \.self) { kind in
                Button(settings.t(.menuCheckEngineUpdates, kind.displayName)) {
                    Task { await model.checkForEngineUpdate(kind) }
                }
                .disabled(model.engineUpdateChecks.contains(kind) || model.isInstallingEngineUpdate)
            }
            Button(settings.t(.menuCheckAppUpdates)) {
                Task { await model.checkForAppUpdate(interactive: true) }
            }
        }

        CommandGroup(replacing: .newItem) {
            Button(settings.t(.menuAddLinks)) { model.beginAddLinks() }
                .keyboardShortcut(.addLinks, settings)
            Button(settings.t(.menuOpenTorrent)) { TorrentPanels.chooseTorrents(model: model, settings: settings) }
                .keyboardShortcut(.openTorrent, settings)
            Button(settings.t(.menuCreateTorrent)) { model.beginCreateTorrent() }
                .keyboardShortcut(.createTorrent, settings)
            Divider()
            // ⇧⌘N (madde 37): öndeki tarayıcının bağlantısı ve klasörü yeni bir pencerede (Finder'daki gibi sekme olabilir).
            Button(settings.t(.menuNewBrowserWindow)) {
                model.openBrowserWindow(browsing?.browser?.remote.name, path: browsing?.browser?.path)
            }
            .keyboardShortcut(.newBrowserWindow, settings)
            .accessibilityIdentifier("descarcator.menu.newBrowserWindow")
            Button(settings.t(.menuNewConnection)) { model.beginNewConnection() }
                .keyboardShortcut(.newConnection, settings)
            // Cyberduck'taki gibi ⌘E: kenar çubuğunda seçili bağlantıyı düzenler.
            Button(settings.t(.menuEditConnection)) {
                if let name = model.selectedRemoteName { Task { await model.beginEditConnection(name) } }
            }
            .keyboardShortcut(.editConnection, settings)
            .disabled(model.selectedRemoteName == nil || model.engineStates[.rclone]?.isRunning != true)
            Button(settings.t(.menuDuplicateConnection)) {
                if let name = model.selectedRemoteName { Task { await model.beginDuplicateConnection(name) } }
            }
            .disabled(model.selectedRemoteName == nil || model.engineStates[.rclone]?.isRunning != true)
            .keyboardShortcut(.duplicateConnection, settings)
            // Cyberduck'taki gibi ⌘Y: tarayıcıda açık bağlantının oturumunu kapatır.
            Button(settings.t(.browserDisconnect)) { model.requestDisconnect(in: focusedBrowser) }
                .keyboardShortcut(.disconnect, settings)
                .disabled(model.disconnectTarget(in: focusedBrowser) == nil)
            // Kenar çubuğunda seçili bağlantıyı Finder'da bağlar ya da kaldırır (madde 44).
            let selectedRemote = model.selectedRemoteName
            Button(settings.t(.volumeMount)) { if let selectedRemote { model.mount(selectedRemote) } }
                .keyboardShortcut(.mount, settings)
                .disabled(selectedRemote.map { !model.canMount($0) } ?? true)
            Button(settings.t(.volumeUnmount)) { if let selectedRemote { model.requestUnmount(selectedRemote) } }
                .keyboardShortcut(.unmount, settings)
                .disabled(selectedRemote.map { !model.isMounted($0) } ?? true)
        }

        CommandMenu(settings.t(.menuTransfer)) {
            let selected = model.selectedTransfers
            Button(settings.t(.menuResume)) { model.resume(model.selection) }
                .keyboardShortcut(.resume, settings)
                .disabled(!selected.contains(where: AppModel.canResume))
            Button(settings.t(.menuPause)) { model.pause(model.selection) }
                .keyboardShortcut(.pause, settings)
                .disabled(!selected.contains(where: AppModel.canPause))
            Button(settings.t(.menuResumeNow)) { model.resumeNow(model.selection) }
                .keyboardShortcut(.resumeNow, settings)
                .disabled(!selected.contains(where: AppModel.canResumeNow))
            QueueMenu(ids: model.selection, model: model, settings: settings)
            LabelsMenu(ids: model.selection, model: model, settings: settings)
            Divider()
            Button(settings.t(.menuResumeAll)) { model.resumeAll() }
                .keyboardShortcut(.resumeAll, settings)
            Button(settings.t(.menuPauseAll)) { model.pauseAll() }
                .keyboardShortcut(.pauseAll, settings)
            // Kuyruğu beklet (madde 105) ve sonra duraklat (madde 106).
            Toggle(settings.t(.menuHoldQueue), isOn: Binding(get: { settings.queueHeld }, set: { model.setQueueHeld($0) }))
                .keyboardShortcut(.holdQueue, settings)
            Button(settings.t(.menuPauseLater)) { model.pauseLaterRequest = PauseLaterRequest(selection: model.selection) }
                .keyboardShortcut(.pauseLater, settings)
            // Madde 517: duraklatılmış aktarımları sonra sürdür.
            Button(settings.t(.menuResumeLater)) { model.pauseLaterRequest = PauseLaterRequest(selection: model.selection, resumes: true) }
            if model.scheduledResume != nil {
                Button(settings.t(.menuCancelScheduledResume)) { model.cancelScheduledResume() }
            }
            if model.scheduledPause != nil {
                Button(settings.t(.menuCancelScheduledPause)) { model.cancelScheduledPause() }
            }
            // Aktarım başına hız sınırı (madde 112).
            Button(settings.t(.menuItemSpeedLimit)) { model.itemLimitRequest = ItemLimitRequest(ids: model.selection) }
                .keyboardShortcut(.itemSpeedLimit, settings)
                .disabled(model.itemLimitTargets(model.selection).isEmpty)
            // Alternatif hız sınırları (madde 14).
            Toggle(settings.t(.menuAltSpeed), isOn: Binding(get: { settings.altSpeedEnabled }, set: { model.setAlternativeSpeed($0) }))
                .keyboardShortcut(.alternativeSpeed, settings)
            // Tek seferlik: uyutunca ya da vazgeçilince kapanır (madde 101).
            Toggle(settings.t(.menuSleepWhenDone), isOn: Binding(get: { model.sleepWhenDone }, set: { model.sleepWhenDone = $0 }))
                .keyboardShortcut(.sleepWhenDone, settings)
            // Madde 516: aynı tek seferlik seçimin öbür iki işlemi (üçünden biri seçili olabilir).
            ForEach([WhenDoneAction.shutDown, .quit], id: \.self) { action in
                Toggle(settings.t(action.menuKey), isOn: Binding(get: { model.whenDoneAction == action },
                                                                 set: { model.whenDoneAction = $0 ? action : nil }))
            }
            Divider()
            Button(settings.t(.menuReveal)) { if let id = selected.first?.id { model.reveal(id) } }
                .keyboardShortcut(.reveal, settings)
                .disabled(selected.count != 1)
            Button(settings.t(.menuCopySource)) { if let id = selected.first?.id { model.copySource(id) } }
                .keyboardShortcut(.copySource, settings)
                .disabled(selected.count != 1 || selected.first?.source == nil)
            Button(settings.t(.menuMoveData)) {
                if let transfer = selected.first,
                   let target = TorrentPanels.chooseFolder(settings: settings, current: transfer.directory ?? settings.downloadDirectory) {
                    model.requestMoveData(transfer.id, to: target)
                }
            }
            .disabled(selected.count != 1 || selected.first.map { !model.canMoveData($0) } ?? true)
            .keyboardShortcut(.moveData, settings)
            // Torrentin .torrent dosyası (madde 27).
            Button(settings.t(.menuSaveTorrentFile)) { if let transfer = selected.first { TorrentFilePanels.save(transfer, model: model, settings: settings) } }
                .keyboardShortcut(.saveTorrentFile, settings)
                .disabled(selected.count != 1 || selected.first.map { !model.canExportTorrentFile($0) } ?? true)
            Button(settings.t(.menuShareTorrentFile)) { if let transfer = selected.first { TorrentFilePanels.share(transfer, model: model) } }
                .keyboardShortcut(.shareTorrentFile, settings)
                .disabled(selected.count != 1 || selected.first.map { !model.canExportTorrentFile($0) } ?? true)
            // Biten sunucu indirmesi sunucuyla yeniden karşılaştırılır (madde 109; menüde madde 500).
            Button(settings.t(.menuVerifyAgain)) { if let id = selected.first?.id { model.verifyAgain(id) } }
                .keyboardShortcut(.verifyAgain, settings)
                .disabled(selected.count != 1 || selected.first.map { !model.canVerifyAgain($0) } ?? true)
            Divider()
            // ⌫ tarayıcıda seçili öğeleri siler (sorarak); listenin görünmeyen seçimine dokunmaz.
            Button(settings.t(.menuRemove)) { model.removeSelectionCommand(in: browsing) }
                .keyboardShortcut(.remove, settings)
                .disabled(!model.canRemoveSelection(in: browsing))
            Button(settings.t(.menuRemoveAndTrash)) { model.requestRemove(model.selection, trashData: true) }
                .keyboardShortcut(.removeAndTrash, settings)
                .disabled(browsing != nil || !selected.contains { $0.direction == .download })
            Button(settings.t(.menuRemoveCompleted)) { model.removeCompleted() }
                .keyboardShortcut(.removeCompleted, settings)
                .disabled(!model.transfers.contains { $0.status == .completed })
            ClearListButton(model: model, settings: settings)
                .keyboardShortcut(.clearList, settings)
        }

        // Finder'daki menü gibi (madde 34): uzak tarayıcıda Geri, İleri ve Üst Klasör.
        CommandMenu(settings.t(.menuGo)) {
            Button(settings.t(.browserBack)) { if let browsing { model.goBack(in: browsing) } }
                .keyboardShortcut(.back, settings)
                .disabled(browsing?.canGoBack != true)
            Button(settings.t(.browserForward)) { if let browsing { model.goForward(in: browsing) } }
                .keyboardShortcut(.forward, settings)
                .disabled(browsing?.canGoForward != true)
            Button(settings.t(.browserUp)) {
                if let browsing, let path = browsing.browser?.path { model.navigate(to: RemotePath.parent(path), in: browsing) }
            }
                .keyboardShortcut(.enclosingFolder, settings)
                .disabled(browsing?.browser?.path.isEmpty != false)
            // ⌘↓ (madde 122): seçili klasöre girer ya da öğeyi açar; listede biten indirmeleri açar.
            Button(settings.t(.browserOpen)) { model.openSelectionCommand(in: browsing) }
                .keyboardShortcut(.openSelection, settings)
                .disabled(!model.canOpenSelection(in: browsing))
        }

        CommandGroup(before: .windowList) {
            Button(settings.t(.menuStatistics)) { openWindow(id: WindowID.statistics) }
                .keyboardShortcut(.statistics, settings)
            Button(settings.t(.menuMessageLog)) { openWindow(id: WindowID.messageLog) }
                .keyboardShortcut(.messageLog, settings)
            Button(settings.t(.menuAppLog)) { openWindow(id: WindowID.appLog) }
                .keyboardShortcut(.appLog, settings)
            // ⇧⌘H (madde 72): ⌘H ve ⌥⌘H macOS'in Gizle komutlarıdır, ⌘Y Bağlantıyı Kes'tir.
            Button(settings.t(.menuTransferHistory)) { openWindow(id: WindowID.transferHistory) }
                .keyboardShortcut(.transferHistory, settings)
            Divider()
        }

        CommandGroup(before: .toolbar) {
            // Boşluk (madde 66): aktarım listesinde biten indirmeler, tarayıcıda seçili dosya.
            QuickLookCommand(model: model, settings: settings, focused: focusedBrowser)
            Divider()
            Button(settings.t(.menuInspector)) {
                if let focusedBrowser { focusedBrowser.isInspectorVisible.toggle() } else { model.toggleInspector() }
            }
                .keyboardShortcut(.inspector, settings)
            // Listenin sıralaması ve satır biçimi (madde 26).
            Menu(settings.t(.menuSortBy)) { SortMenuContent(model: model, settings: settings) }
            // Finder'daki gibi ⌘⇧. (madde 29): tarayıcıda gizli öğeler.
            Toggle(settings.t(.browserShowHidden), isOn: Binding(get: { settings.browserShowsHiddenFiles },
                                                                 set: { if $0 != settings.browserShowsHiddenFiles { model.toggleHiddenFiles() } }))
                .keyboardShortcut(.showHiddenFiles, settings)
            Divider()
        }

        CommandGroup(replacing: .help) {
            // Madde 133: uygulamanın içindeki yardım sayfası (ağ yok).
            Button(settings.t(.menuHelp)) { openWindow(id: WindowID.help) }
                .keyboardShortcut(.help, settings)
            Divider()
            Button(settings.t(.menuWebsite)) { NSWorkspace.shared.open(AppLinks.repository) }
            Divider()
            ForEach(EngineKind.allCases) { kind in
                Button(settings.t(.menuEngineWebsite, kind.displayName)) { NSWorkspace.shared.open(AppLinks.website(kind)) }
            }
            Divider()
            Button(settings.t(.menuDiagnosticReport)) {
                model.prepareDiagnosticReport()
                openWindow(id: WindowID.diagnosticReport)
            }
            .keyboardShortcut(.diagnosticReport, settings)
        }
    }
}

/// .torrent dosyası seçme paneli.
enum TorrentPanels {
    static func chooseTorrents(model: AppModel, settings: AppSettings) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.init(filenameExtension: "torrent"), .init(filenameExtension: "metalink"),
                                     .init(filenameExtension: "meta4")].compactMap { $0 }
        panel.prompt = settings.t(.panelOpenTorrent)
        guard panel.runModal() == .OK else { return }
        model.open(panel.urls)
    }

    /// İndirme, taşıma ve kural klasörü seçimi. Madde 129: seçilen klasöre yazılamayacaksa (salt okunur disk, kilitli klasör,
    /// POSIX izni yok) bu, ilk yazmadan önce, seçilirken söylenir; kullanıcı başka bir klasör seçer ya da yine de kullanır.
    /// Yalnızca klasörün `stat`'ı ve biriminin `statfs`'i okunur: hiçbir şey yazılmaz, macOS'un sorusu açılmaz.
    static func chooseFolder(settings: AppSettings, current: URL) -> URL? {
        var start = current
        while true {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.directoryURL = start
            panel.prompt = settings.t(.buttonChoose)
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            guard let problem = FolderPrivacy.writeProblem(url.path) else { return url }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = settings.t(.chosenFolderNotWritableTitle)
            alert.informativeText = settings.chosenFolderProblem(problem)
            alert.addButton(withTitle: settings.t(.chosenFolderChooseAnother))
            alert.addButton(withTitle: settings.t(.chosenFolderUseAnyway))
            guard alert.runModal() == .alertFirstButtonReturn else { return url }
            start = url
        }
    }
}
