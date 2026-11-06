// SPDX-License-Identifier: GPL-3.0-only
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
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, scenario = scenario as WindowLayoutHarness.Scenario, widths = widths as [Int]] in
            // Düzen istisnasız döngüye girerse test takılmaz: süreç 97 koduyla biter.
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.run(language: language, scenario: scenario, widths: widths) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Bağlantı sayfası küçük ekranlarda ekrana sığar: form uzunsa kendi içinde kaydırılır, düğmeler görünür kalır.
    /// En uzun formlar (S3 varsayılanları açık, Keystone 3, iCloud, SharePoint) 13 inçlik ekranlara yakın yüksekliklerde.
    @Test(arguments: [WindowLayoutHarness.Scenario.firstPageS3UploadDefaults, .firstPageKeystone3, .firstPageICloud,
                      .firstPageSharePoint, .editSignInConnection], [560, 640, 760])
    func connectionSheetFitsSmallScreens(scenario: WindowLayoutHarness.Scenario, screenHeight: Int) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [scenario = scenario as WindowLayoutHarness.Scenario, screenHeight = screenHeight as Int] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.run(language: "tr", scenario: scenario, widths: [860, 1120], sheetScreenHeight: CGFloat(screenHeight))
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Çıkarken yükleme bekleme penceresi (madde 44): sabit genişlikte, uzun hata metniyle de küçük ekranlara sığar.
    @Test(arguments: ["tr", "en", "ro"], [560, 640, 760])
    func quitUploadsPanelFitsSmallScreens(language: String, screenHeight: Int) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, screenHeight = screenHeight as Int] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runQuitPanel(language: language, screenHeight: CGFloat(screenHeight)) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Sabit genişlikli yeni görünümler (Ayarlar › Birimler 600 nk, menü çubuğu penceresi 320 nk; her durumda birimler ve
    /// son açılanlar, uzun adlar) gerçek bir AppKit penceresinde istisnasız düzenlenir ve genişliklerini aşmaz.
    @Test(arguments: ["tr", "en", "ro"])
    func fixedWidthVolumeViewsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runFixedWidthViews(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Aktarım satırları, sağdaki düğmeleriyle (Duraklat/Sürdür, Durdur, ✕), her durumda ve uzun adlarla her genişlikte
    /// hücrelerine sığar; ayrıntılar açıkken (en dar liste) de, 860 noktalık en dar pencerede dahil. Düzen istisnasız biter.
    @Test(arguments: ["tr", "en", "ro"], [false, true])
    func transferRowButtonsStayInsideAtEveryWidth(language: String, inspector: Bool) async {
        let widths = Self.widths
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, inspector = inspector as Bool, widths = widths as [Int]] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runTransferRows(language: language, inspector: inspector, widths: widths) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Ayrıntılar açıkken ana pencere hiçbir yoldan AppKit'in "more Update Constraints in Window passes" döngüsüne
    /// girmez (yol haritası maddesi 58): ayrıntılar 860 noktalık pencerede açılınca, uygulama ayrıntılar açıkken
    /// kaydedilmiş 860 noktalık bir çerçeveyle başlayınca (`setFrame` en küçük boyutu uygulamaz) ve kenar çubuğu ile
    /// ayrıntılar en geniş hâllerine sürüklenip pencere daraltılınca. Her genişlikte ayrıntılar görünür, sütunlar üst
    /// sınırlarını aşmaz ve satırlar hücrelerine sığar. Düzeltmeden önce SwiftUI ayrıntı sütunu için
    /// 2 × kenar çubuğu + içerik + ayrıntılar (230 + 230 + 182,5 + 320 = 962,5 nk) istiyordu ve bu üç durum da çöküyordu.
    @Test(arguments: ["tr", "en", "ro"], WindowLayoutHarness.InspectorScenario.allCases)
    func inspectorNeverLoopsTheWindowLayout(language: String, scenario: WindowLayoutHarness.InspectorScenario) async {
        let widths = Self.widths
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, scenario = scenario as WindowLayoutHarness.InspectorScenario, widths = widths as [Int]] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runInspector(language: language, scenario: scenario, widths: widths) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Sütun üst sınırları, ayrıntılar açıkken AppKit'in istediği genişliği (2 × kenar çubuğu + içeriğin bildirdiği 40 nk
    /// + ayrıntılar) pencerenin en küçük genişliğinin altında tutar ve en dar hâlde içeriğe kalan alan aktarım
    /// tarafındaki her görünümün (karşılama ekranı, boş hâller, durum çubuğu, satırlar) en küçük genişliğinden büyüktür.
    @Test(arguments: ["tr", "en", "ro"])
    func columnLimitsLeaveRoomForTheContent(language: String) async {
        let (required, minWidth) = await MainActor.run { (MainWindowLayout.widestColumnsRequirement, MainWindowLayout.minWidth) }
        #expect(required <= minWidth)
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runContentMinimums(language: language) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Kenar çubuğunda bir süzgece tıklamak (fare olaylarıyla) seçimi ve vurguyu değiştirir; ayrıntı alanında o süzgecin
    /// içeriği ya da kendi boş hâli görünür, hiç aktarım yokken de (önceden her süzgeçte karşılama ekranı kalıyordu ve
    /// tıklamak hiçbir şeyi değiştirmiyor gibiydi). Boş hâller ve eşleşmeyen arama her genişlikte istisnasız düzenlenir.
    @Test(arguments: ["tr", "en", "ro"])
    func sidebarFiltersChangeTheContentWhenClicked(language: String) async {
        let widths = Self.widths
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, widths = widths as [Int]] in
            ChildWatchdog.arm(90)
            let code = await MainActor.run { WindowLayoutHarness.runFilterClicks(language: language, widths: widths) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Ayarlar › Motorlar (madde 1): kum havuzu anahtarları, kapalı kum havuzu uyarısı ve başlatılamayan motorun hatası
    /// Ayarlar penceresinin genişliğinde (600 nk) ve çevresindeki genişliklerde istisnasız düzenlenir.
    @Test(arguments: ["tr", "en", "ro"])
    func engineSettingsWithSandboxLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runEngineSettings(language: language, widths: [520, 600, 760]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Ayarlar › Torrentler (grup 7): gönderim ve sıra ayarları, eş kapısı ve sınırları, engelleme listesi ve yarım indirme
    /// klasörü, her seçenek açık ve uzun yollarla, Ayarlar penceresinin genişliğinde (600 nk) ve çevresinde istisnasız
    /// düzenlenir ve genişliği aşmaz. Her dil tek alt süreçte (reflexion episode 45).
    @Test(arguments: ["tr", "en", "ro"])
    func torrentSettingsLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run { WindowLayoutHarness.runTorrentSettings(language: language, widths: [520, 600, 760]) }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Ayrıntılar'ın torrent sekmeleri (madde 4): Bilgi, Dosyalar (seçim ve öncelik), Eşler ve İzleyiciler, uzun dosya
    /// adları, IPv6 eşleri ve uzun izleyici hatalarıyla her pencere genişliğinde istisnasız düzenlenir; içerik en dar
    /// denetçi genişliğine (270 nk) ve o anki denetçi genişliğine sığar. Her dil tek bir alt süreçte bütün sekmeleri dener:
    /// sekme başına bir süreç, paketin öbür düzen testleriyle birlikte yüzlerce eşzamanlı süreç açıp hepsini 60 sn
    /// sınırına takıyordu (reflexion episode 45).
    @Test(arguments: ["tr", "en", "ro"])
    func torrentInspectorTabsFitTheNarrowestDetails(language: String) async {
        let widths = Self.widths
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String, widths = widths as [Int]] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure(InspectorTab.allCases.map { tab in
                    ("\(tab)", { WindowLayoutHarness.runInspectorTab(language: language, tab: tab, widths: widths) })
                })
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Torrent ekleme penceresi (madde 23): çok dosyalı uzun adlı bir .torrent (sırada üç torrent), adı klasörde kullanılan
    /// aynı torrent (çakışma bölümü, "yerine koy" seçili; reflexion episode 46) ve ad seçimli bir magnet bağlantısı, her dilde
    /// küçük ekran yüksekliklerinde ve birkaç ana pencere genişliğinde istisnasız düzenlenir, ekrana sığar ve sabit
    /// genişliğini aşmaz.
    @Test(arguments: ["tr", "en", "ro"])
    func addTorrentSheetFitsSmallScreens(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure([560, 640, 760].flatMap { height in
                    WindowLayoutHarness.AddTorrentCase.allCases.map { kind in
                        ("\(height) \(kind)", {
                            WindowLayoutHarness.runAddTorrentSheet(language: language, kind: kind, screenHeight: CGFloat(height),
                                                                   widths: [860, 1120, 1400])
                        })
                    }
                })
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Torrent oluşturma penceresi (madde 5): uzun kaynak yolu, birkaç izleyici, izleyicisiz özel torrent uyarısı ve
    /// gönderim notu; ayrıca oluşturma sürerken ilerleme çubuğu. Her dilde küçük ekran yüksekliklerinde ve birkaç ana
    /// pencere genişliğinde istisnasız düzenlenir, ekrana sığar ve sabit genişliğini aşmaz.
    @Test(arguments: ["tr", "en", "ro"])
    func createTorrentSheetFitsSmallScreens(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.firstFailure([560, 640, 760].flatMap { height in [false, true].map { creating in
                    ("\(height) creating=\(creating)", {
                        WindowLayoutHarness.runCreateTorrentSheet(language: language, creating: creating, screenHeight: CGFloat(height),
                                                                  widths: [860, 1120, 1400])
                    })
                } })
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Uzak tarayıcının sayfaları (önceki sürümler…) küçük ekranlarda da sığar: uzun listeler kendi içinde kaydırılır.
    @Test(arguments: WindowLayoutHarness.Scenario.browserSheets, [560, 640, 760])
    func browserSheetsFitSmallScreens(scenario: WindowLayoutHarness.Scenario, screenHeight: Int) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [scenario = scenario as WindowLayoutHarness.Scenario, screenHeight = screenHeight as Int] in
            ChildWatchdog.arm(60)
            let code = await MainActor.run {
                WindowLayoutHarness.run(language: "ro", scenario: scenario, widths: [860, 1120], sheetScreenHeight: CGFloat(screenHeight))
            }
            LayoutChild.finish(code)
        }
        LayoutChild.report(result)
    }

    /// Madde 145: başarısız bir düzen alt sürecinin nedeni (kod ve hangi durum, hangi genişlik) sorunun metnine geçer; bitiş
    /// satırı olmayan bir çıkış da başarısızdır, 0 koduyla biten alt süreç sorun bırakmaz.
    @Test func layoutChildFailureCarriesTheChildsLines() throws {
        let failed = "Unable to obtain a task name port right for pid 1\nen 1120 sheet: 640x900 for 1120\n\(LayoutChild.doneMarker)6\n"
        let text = try #require(LayoutChild.failure(in: failed))
        #expect(text.contains("code 6") && text.contains("en 1120 sheet: 640x900 for 1120") && !text.contains("task name port"))
        #expect(LayoutChild.failure(in: "a passing note\n\(LayoutChild.doneMarker)0\n") == nil)
        #expect(LayoutChild.failure(in: "en 860: 31\n")?.contains("completion line") == true)
    }
}

/// Pencere çizen alt süreçler (düzen, erişilebilirlik, Hızlı Bakış ve pencere gösteren çıkış testleri) aynı anda en çok
/// `windowDrawingLimit` tane çalışır. Sınırsızken her durum kendi sürecini hemen açıyordu: torrent pencereleri eklenince
/// paketin yüzlerce eşzamanlı süreci makineyi doldurdu ve her alt süreç 60 sn bekçisine takıldı (97), ana daldaki aynı
/// testler ~65 sn'de geçerken (reflexion episode 45). İşlemci sayısı kadar süreç de tam koşuda yetmedi: süreçler işlemciyi
/// ve pencere sunucusunu paylaşır, yeni çizim testleri eklendikçe `browserNavigationStatesLayOut`'un süreçleri 60 sn'yi
/// aştı (madde 162, reflexion episode 106). Bekçi (`ChildWatchdog`) takılmayı yakalar; süresi bir durumun süresidir.
actor LayoutProcessSlots {
    /// Aynı anda pencere çizen alt süreç sayısı.
    static let windowDrawingLimit = 2
    static let shared = LayoutProcessSlots(limit: windowDrawingLimit)
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { available = limit }

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() }
    }
}

/// Pencere çizen alt süreçlerin takılma bekçisi: `arm(_:)` kurulduktan sonra `seconds` boyunca ilerleme olmazsa süreç 97 ile
/// çıkar. `WindowLayoutHarness.firstFailure` her durumdan sonra `progress()` ile bekçiyi yeniden kurar, böylece çok durumlu
/// bir alt süreçte süre bütün sürecin değil, bir durumun süresidir. Bütün süreç için tek süre tam koşunun yükünde aşılıyordu:
/// `browserNavigationStatesLayOut`'un en alt süreci 11 durumu 60 sn'de bitiremedi ve 97 ile çıktı, tek başına geçerken
/// (madde 495). Takılan bir durum yine yakalanır.
enum ChildWatchdog {
    private static let queue = DispatchQueue(label: "Descarcator.ChildWatchdog")
    /// Yalnızca `queue` üzerinde okunur ve yazılır.
    nonisolated(unsafe) private static var pending: DispatchWorkItem?
    nonisolated(unsafe) private static var seconds: Double?

    /// Bekçiyi kurar: `seconds` içinde `progress()` çağrılmazsa süreç 97 ile çıkar.
    static func arm(_ seconds: Double) {
        queue.sync {
            Self.seconds = seconds
            schedule(seconds)
        }
    }

    /// Bir durum bitti: kurulmuş bekçi baştan sayar (kurulmamışsa bir şey yapmaz).
    static func progress() {
        queue.sync {
            if let seconds { schedule(seconds) }
        }
    }

    private static func schedule(_ seconds: Double) {
        pending?.cancel()
        let item = DispatchWorkItem { _exit(97) }
        pending = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }
}

/// Pencere çizen alt süreçlerin sonucu (madde 145). `#expect(processExitsWith:)` başarısız olunca sonucu `nil` döndürür ve
/// alt sürecin standart hatası (hangi durum, hangi genişlik) kaybolur; yalnızca "beklenen .success, gelen .exitCode(N)"
/// görünüyordu. Bu yüzden alt süreç işini bitirince `finish(_:)` ile harness'ın belgelediği kodu `doneMarker` satırına yazar ve
/// 0 ile çıkar; çökme ve bekçi (97) çıkış durumunu yine bozar. Ana süreç (`report`) bitiş satırını ister ve kod 0 değilse
/// alt sürecin son satırlarını sorunun metnine yazar (`AccessibilityAudit.report` ve `QuickLookPanelHarness.check` gibi).
enum LayoutChild {
    static let doneMarker = "LAYOUT-DONE "

    /// Alt süreçte: sonucu standart hataya yazar ve 0 ile çıkar.
    static func finish(_ code: Int32) -> Never {
        FileHandle.standardError.write(Data("\(doneMarker)\(code)\n".utf8))
        exit(0)
    }

    /// Ana süreçte: alt süreç bitirdiyse (bitirmediyse çıkış durumu beklentisi zaten başarısızdır ve sonuç `nil`'dir) sonucunu
    /// okur ve başarısız durumu alt sürecin satırlarıyla tek sorun olarak kaydeder.
    static func report(_ result: ExitTest.Result?, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let result else { return }
        if let failure = failure(in: String(decoding: result.standardErrorContent, as: UTF8.self)) {
            Issue.record(Comment(rawValue: failure), sourceLocation: sourceLocation)
        }
    }

    /// Alt sürecin standart hatasından sorunun metni; alt süreç 0 koduyla bittiyse `nil`.
    static func failure(in standardError: String) -> String? {
        let lines = standardError.split(separator: "\n").filter { !$0.contains("Unable to obtain a task name port") }
        guard let done = lines.last(where: { $0.hasPrefix(doneMarker) }),
              let code = Int32(done.dropFirst(doneMarker.count)) else {
            return "the layout child exited without its completion line"
        }
        guard code != 0 else { return nil }
        let detail = lines.filter { !$0.hasPrefix(doneMarker) }.suffix(8).joined(separator: "\n")
        return "the layout child failed with code \(code)" + (detail.isEmpty ? "" : ":\n" + detail)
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

    /// Ayrıntıların (denetçi) dar pencereye geldiği yollar.
    enum InspectorScenario: String, CaseIterable, Sendable, Codable {
        /// Pencere 860 noktayken ayrıntılar açılır (⌘I).
        case openedInNarrowWindow
        /// Uygulama, ayrıntılar açıkken kaydedilmiş 860 noktalık bir çerçeveyle açılır: çerçeve, pencere gösterilmeden
        /// ve ilk düzenden önce verilir (durum geri yüklemesi gibi; `setFrame` en küçük boyutu uygulamaz).
        case restoredNarrowWindow
        /// Kenar çubuğu ve ayrıntılar geniş pencerede sürüklenerek en geniş hâllerine getirilir, sonra pencere daralır.
        case widestColumns
    }

    /// - Parameter sheetScreenHeight: Verilirse sayfa bu ekran yüksekliğine sığmalıdır.
    /// - Returns: Çıkış kodu (0 başarı; 3 sayfa açılmadı; 4 sayfa ekran yüksekliğini aştı; 5 tarayıcı tablosu bulunamadı).
    static func run(language: String, scenario: Scenario, widths: [Int], sheetScreenHeight: CGFloat? = nil) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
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
        model.mainBrowser.browser = RemoteBrowserState(remote: drive, path: "", entries: (0..<12).map {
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
            model.mainBrowser.selection = ["Belge 3.pdf"]
            model.mainBrowser.renamingEntry = "Belge 3.pdf"
        }
        if scenario == .browserSwitchClient || scenario == .reauthorization {
            model.oauthRegistrations = OAuthRegistrations(clients: [.google: OAuthClient(id: "descarcator-duzen", secret: "")])
        }

        _ = NSApplication.shared
        // Uygulamadaki `Window` sahnesi gibi: en küçük boyut, araç çubuğu ve başlık pencereye taşınır.
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, sheetScreenHeight)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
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
            model.mainBrowser.shareLinkRequest = ShareLinkRequest(remote: RemoteConnection(name: "s3", type: "s3"), entry: file,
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
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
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

    /// Ayarlar › Motorlar (madde 1): kum havuzu anahtarları, bir motorda kum havuzu kapalı (turuncu uyarı), bir motor
    /// kum havuzunda başlatılamamış (uzun hata), uzun motor yolları ve kum havuzu notu; birkaç genişlikte istisnasız
    /// düzenlenir ve genişliği aşmaz.
    static func runEngineSettings(language: String, widths: [Int]) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        settings.setSandboxed(false, for: .transmission)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        let long = "/Applications/Descarcator with a very long folder name.app/Contents/MacOS"
        model.engineInfos = [
            .aria2: EngineInfo(kind: .aria2, url: URL(fileURLWithPath: long + "/aria2c"), version: "1.37.0", isBundled: true),
            .transmission: EngineInfo(kind: .transmission, url: URL(fileURLWithPath: long + "/transmission-daemon"), version: "4.1.4",
                                      isBundled: true),
            .rclone: EngineInfo(kind: .rclone, url: URL(fileURLWithPath: "/opt/homebrew/bin/rclone"), version: "v1.75.2", isBundled: false),
        ]
        let failure = settings.t(.errorSandboxFailed, "sandbox-exec: execvp() of '/opt/homebrew/bin/rclone' failed: Operation not permitted")
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"), .rclone: .failed(message: failure)]
        _ = NSApplication.shared
        for width in widths {
            let controller = NSHostingController(rootView: EngineSettings().environment(model).environment(settings).frame(width: CGFloat(width)))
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
            let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > 300
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let content = window.contentView,
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-engines-\(width).png"))
            }
            window.close()
            guard fits else {
                FileHandle.standardError.write(Data("engines \(Int(window.frame.width))x\(Int(controller.view.fittingSize.height)) for \(width)\n".utf8))
                return 6
            }
        }
        return 0
    }

    /// Ayarlar › Torrentler (grup 7): her seçenek açık; birkaç genişlikte istisnasız düzenlenir ve genişliği aşmaz (6).
    static func runTorrentSettings(language: String, widths: [Int]) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        _ = NSApplication.shared
        for (variant, width) in (0..<torrentSettingsVariants).flatMap({ variant in widths.map { (variant, $0) } }) {
            prepareTorrentSettings(model: model, settings: settings, variant: variant)
            let controller = NSHostingController(rootView: TorrentSettings().environment(model).environment(settings).frame(width: CGFloat(width)))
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
            let fits = window.frame.width <= CGFloat(width) + 1 && controller.view.fittingSize.height > 300
            if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let content = window.contentView,
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(language)-torrent-settings-\(variant)-\(width).png"))
            }
            window.close()
            guard fits else {
                FileHandle.standardError.write(Data("torrent settings \(variant): \(Int(window.frame.width))x\(Int(controller.view.fittingSize.height)) for \(width)\n".utf8))
                return 6
            }
        }
        return 0
    }

    static let torrentSettingsVariants = 2

    /// Ayarlar › Torrentler'in her seçeneği açık (gizli satırlar da görünsün). 0: sabit kapı, sınama hatası; 1: rastgele kapı,
    /// kapalı kapı.
    static func prepareTorrentSettings(model: AppModel, settings: AppSettings, variant: Int) {
        settings.peerPortRandomOnStart = variant == 1
        model.activePeerPort = 65_535
        model.portCheck = variant == 1 ? .closed(65_535)
            : .failed("Couldn't test port: Couldn't resolve host name (6) — a long error message from the network layer")
        settings.peerLimitGlobal = 3_000
        settings.peerLimitPerTorrent = 1_000
        settings.utpEnabled = variant == 0
        settings.incompleteDirectoryPath = "/Users/someone/Library/Mobile Documents/a very long folder name for unfinished torrents/Yarım"
        settings.blocklistEnabled = true
        settings.blocklistURL = variant == 1 ? "http://not-https.example.org/list.gz"
            : "https://lists.a-very-long-blocklist-provider-host-name.example.org/p2p?list=bt_level1&fileformat=p2p&archiveformat=gz"
        settings.blocklistLastUpdate = Date(timeIntervalSince1970: 1_792_957_737)
        model.blocklistRules = 1_234_567
        model.blocklistState = variant == 1 ? .idle
            : .failed("Couldn't fetch blocklist: Couldn't resolve host name (6) — a long error message from the network layer")
        settings.seedRatioEnabled = true
        settings.idleSeedingEnabled = true
        settings.idleSeedingMinutes = 40_320
        settings.removeFinishedSeeding = true
        settings.seedQueueEnabled = true
        settings.stalledQueueEnabled = true
        settings.stalledMinutes = 1_439
    }

    /// Çıkış bekleme penceresi uygulamadaki gibi bir panelde: ekran yüksekliğine sığmalı (4) ve düzen istisnasız bitmeli.
    static func runQuitPanel(language: String, screenHeight: CGFloat) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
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
    /// çalışır. `restoredWidth` verilirse pencere, durum geri yüklemesindeki gibi gösterilmeden ve ilk düzenden önce bu
    /// genişlikte bir çerçeve alır (yoksa önce 1120 noktada düzenlenir).
    /// - Returns: `body`'nin çıkış kodu (2: ayarlar açılamadı).
    static func withMainWindow(language: String, restoredWidth: Int? = nil, sheetScreenHeight: CGFloat? = nil,
                               prepare: (AppModel, AppSettings) -> Void,
                               body: (NSWindow, AppModel, AppSettings) -> Int32) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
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
            .environment(\.sheetScreenHeight, sheetScreenHeight)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        if let restoredWidth {
            window.setFrame(NSRect(x: -30_000, y: -30_000, width: CGFloat(restoredWidth), height: 700), display: false)
            window.orderFrontRegardless()
            settle(window)
        } else {
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()
            layOut(window, width: 1120)
        }
        defer { window.close() }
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

    static func settle(_ window: NSWindow) {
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
            for (index, filter) in TransferFilter.alwaysShown.enumerated().dropFirst() + [(0, .all)] {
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
            for (index, filter) in TransferFilter.alwaysShown.enumerated().reversed() {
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
    /// - Returns: 0 başarı; 7, 8, 9 (`transferRowsFit`).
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
                if let code = transferRowsFit(window, transfers: transfers, model: model, settings: settings, width: width) { return code }
            }
            snapshot(window, name: "\(language)-window-rows\(inspector ? "-inspector" : "")")
            return 0
        }
    }

    /// Liste pencerenin içinde, satırlar listenin görünen alanında ve her satır (düğmeleriyle) hücresinin genişliğine sığar.
    /// - Returns: nil başarı; 7 liste bulunamadı; 8 satır hücresine sığmıyor; 9 liste pencerenin ya da satır listenin
    ///   görünen alanının dışında.
    static func transferRowsFit(_ window: NSWindow, transfers: [Transfer], model: AppModel, settings: AppSettings,
                                width: Int) -> Int32? {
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
        // Kaydırma görünümü kenar çubuğunun (ve ayrıntıların) altına uzanır; satırlar iç boşlukların arasında, görünen
        // alanda kalır. Tablo genişliğini pencere değiştikten sonra bir iki geçişte günceller, bu yüzden kısa süre beklenir.
        if let scroll = table.enclosingScrollView, let firstRow = table.rowView(atRow: 0, makeIfNecessary: false) {
            let insets = scroll.contentInsets
            var rowFrame = NSRect.zero, visible = NSRect.zero
            for attempt in 0..<8 {
                let scrollFrame = scroll.convert(scroll.bounds, to: nil)
                visible = NSRect(x: scrollFrame.minX + insets.left, y: scrollFrame.minY,
                                 width: scrollFrame.width - insets.left - insets.right, height: scrollFrame.height)
                rowFrame = firstRow.convert(firstRow.bounds, to: nil)
                if rowFrame.minX >= visible.minX - 0.5, rowFrame.maxX <= visible.maxX + 0.5 { break }
                if attempt == 7 {
                    FileHandle.standardError.write(Data("row \(rowFrame) outside the visible list \(visible) at \(width)\n".utf8))
                    return 9
                }
                settle(window)
            }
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
        return nil
    }

    /// Penceredeki AppKit bölme görünümleri, iç içe sırayla: önce `NavigationSplitView`'unki (kenar çubuğu ve ayrıntı
    /// sütunu), sonra ayrıntı sütunundaki içerik ve ayrıntılar (denetçi).
    static func splitViews(in view: NSView) -> [NSSplitView] {
        ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splitViews(in:))
    }

    /// Ayrıntılar açık ve görünür, kenar çubuğu ile ayrıntılar üst sınırlarını aşmıyor.
    /// - Returns: nil başarı; 15 ayrıntılar görünmüyor; 16 bir sütun üst sınırını aştı; 18 satır ayrıntıların ya da kenar
    ///   çubuğunun altında.
    static func inspectorShown(_ window: NSWindow, width: Int) -> Int32? {
        guard let content = window.contentView else { return 15 }
        let splits = splitViews(in: content)
        guard splits.count >= 2, let sidebar = splits[0].arrangedSubviews.first,
              let inspector = splits[splits.count - 1].arrangedSubviews.last else {
            FileHandle.standardError.write(Data("no inspector split view at \(width)\n".utf8))
            return 15
        }
        let inspectorFrame = inspector.convert(inspector.bounds, to: nil)
        guard !inspector.isHidden, inspectorFrame.width >= MainWindowLayout.inspector.min - 0.5,
              inspectorFrame.maxX <= window.frame.width + 0.5 else {
            FileHandle.standardError.write(Data("inspector \(inspectorFrame) hidden \(inspector.isHidden) at \(width)\n".utf8))
            return 15
        }
        guard sidebar.frame.width <= MainWindowLayout.sidebar.max + 0.5, inspectorFrame.width <= MainWindowLayout.inspector.max + 0.5 else {
            FileHandle.standardError.write(Data("sidebar \(sidebar.frame.width) inspector \(inspectorFrame.width) at \(width)\n".utf8))
            return 16
        }
        // Liste ayrıntıların altına uzanır ama satırlar kaydırma görünümünün iç boşluklarıyla kenar çubuğu ile ayrıntılar
        // arasında kalır (düğmeler ayrıntıların altında kalmaz). Tablo satır çerçevelerini pencere daraldıktan biraz sonra
        // günceller (ekran dışında bir iki geçiş sürer); bu yüzden kısa bir süre beklenir.
        guard let table = transferTable(in: window), table.numberOfRows > 0 else { return nil }
        var rowFrame = NSRect.zero
        for _ in 0..<8 {
            guard let row = table.rowView(atRow: 0, makeIfNecessary: false) else { return nil }
            rowFrame = row.convert(row.bounds, to: nil)
            if rowFrame.minX >= sidebar.frame.width - 0.5, rowFrame.maxX <= inspectorFrame.minX + 0.5 { return nil }
            settle(window)
        }
        FileHandle.standardError.write(Data("row \(rowFrame) under sidebar or inspector \(inspectorFrame) at \(width)\n".utf8))
        return 18
    }

    /// Ayrıntılar açıkken pencere dar genişliklere gelir (bkz. `InspectorScenario`); her genişlikte düzen istisnasız
    /// biter, ayrıntılar görünür ve satırlar hücrelerine sığar.
    /// - Returns: 0 başarı; 7, 8, 9 (`transferRowsFit`); 15, 16, 18 (`inspectorShown`); 19 geri yüklenen pencere 860 nk değil.
    static func runInspector(language: String, scenario: InspectorScenario, widths: [Int]) -> Int32 {
        let transfers = sampleRowTransfers()
        let narrowest = Int(MainWindowLayout.minWidth)
        return withMainWindow(language: language, restoredWidth: scenario == .restoredNarrowWindow ? narrowest : nil) { model, _ in
            model.injectForPreview(transfers)
            model.sidebarSelection = .filter(.all)
            model.selection = [transfers[0].id]
            model.isInspectorVisible = scenario != .openedInNarrowWindow
        } body: { window, model, settings in
            switch scenario {
            case .openedInNarrowWindow:
                layOut(window, width: narrowest)
                // Animasyonsuz: ekranın dışındaki pencerede açılış animasyonu ilerlemez; son düzen aynıdır.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { model.toggleInspector() }
                settle(window)
            case .restoredNarrowWindow:
                // İlk düzen 860 noktada, ayrıntılar açıkken oldu; pencere genişletilmeden denetlenir.
                guard Int(window.frame.width) == narrowest else {
                    FileHandle.standardError.write(Data("restored window is \(window.frame.width) wide\n".utf8))
                    return 19
                }
                if let code = inspectorShown(window, width: narrowest) { return code }
                if let code = transferRowsFit(window, transfers: transfers, model: model, settings: settings, width: narrowest) {
                    return code
                }
            case .widestColumns:
                layOut(window, width: 1800)
                guard let content = window.contentView, case let splits = splitViews(in: content), splits.count >= 2 else { return 15 }
                // Ayırıcılar sınırların ötesine çekilir: kenar çubuğu en sağa, ayrıntılarınki en sola.
                splits[0].setPosition(10_000, ofDividerAt: 0)
                settle(window)
                splits[splits.count - 1].setPosition(0, ofDividerAt: 0)
                settle(window)
            }
            for width in widths {
                layOut(window, width: width)
                layOut(window, width: width)
                if let code = inspectorShown(window, width: width) { return code }
                if let code = transferRowsFit(window, transfers: transfers, model: model, settings: settings, width: width) { return code }
            }
            layOut(window, width: narrowest)
            snapshot(window, name: "\(language)-window-inspector-\(scenario.rawValue)")
            return 0
        }
    }

    /// Uzun adlı, çok dosyalı bir torrent; her öncelik ve seçim, IPv4/IPv6 eşleri, izleyicinin her durumu.
    static func sampleTorrentDetail() -> TorrentDetail {
        let long = "Un nume foarte lung pentru un dosar din torrent/subdosar cu un nume și mai lung/fișier de test numărul"
        let files = (0..<24).map { index in
            TransferFile(path: index.isMultiple(of: 3) ? "\(long) \(index).mkv" : "Disc \(index)/track-\(index).flac",
                         length: 1_400_000_000 + Int64(index), completed: Int64(index) * 50_000_000, isWanted: index % 4 != 1,
                         priority: [TorrentPriority.high, .normal, .low][index % 3])
        }
        let peers = [
            TorrentPeer(address: "2001:db8:85a3:0000:0000:8a2e:0370:7334", port: 51_413, clientName: "qBittorrent 5.1.2 with a long name",
                        progress: 0.4567, downloadSpeed: 12_345_678, uploadSpeed: 987_654, flags: "TDEI", isEncrypted: true,
                        isIncoming: true, isUTP: true),
            TorrentPeer(address: "192.168.100.200", port: 6_881, clientName: "Transmission 4.1.4", progress: 1, downloadSpeed: 3_000_000,
                        flags: "D", isEncrypted: false),
        ]
        let date = Date(timeIntervalSince1970: 1_792_957_737)
        let trackers = [
            TorrentTracker(id: 0, tier: 0, announce: "https://tracker.a-very-long-tracker-host-name.example.org:443/announce?passkey=x",
                           host: "tracker.a-very-long-tracker-host-name.example.org:443", state: .waiting, hasAnnounced: true,
                           lastAnnounceSucceeded: false,
                           lastAnnounceResult: "Could not connect to tracker: a long error message from the network layer that keeps going",
                           lastAnnounceTime: date, nextAnnounceTime: date.addingTimeInterval(1_800)),
            TorrentTracker(id: 1, tier: 1, announce: "udp://open.example.net:1337/announce", host: "open.example.net:1337", state: .waiting,
                           hasAnnounced: true, lastAnnounceSucceeded: true, lastAnnounceTime: date, nextAnnounceTime: date,
                           seeders: 1_234, leechers: 56_789, lastAnnouncePeerCount: 50, isBackup: true),
            TorrentTracker(id: 2, tier: 2, announce: "http://127.0.0.1:9/announce", host: "127.0.0.1:9", state: .active),
            TorrentTracker(id: 3, tier: 2, announce: "http://127.0.0.1:10/announce", host: "127.0.0.1:10", state: .inactive),
        ]
        let options = TorrentOptions(downloadLimited: true, downloadLimitKB: 125_000, uploadLimited: false, uploadLimitKB: 50,
                                     ratioMode: .custom, ratioLimit: 2.75, idleMode: .custom, idleMinutes: 45, bandwidthPriority: .high,
                                     honorsSessionLimits: false, peerLimit: 1_000)
        return TorrentDetail(files: files, peers: peers, trackers: trackers, options: options)
    }

    /// Torrent ayrıntılarının bir sekmesi açık; her genişlikte denetçi görünür ve içerik denetçiye sığar.
    /// - Returns: 0 başarı; 15, 16, 18 (`inspectorShown`); 20 içerik denetçiden geniş.
    static func runInspectorTab(language: String, tab: InspectorTab, widths: [Int]) -> Int32 {
        let long = "Un nume foarte lung pentru o arhivă descărcată de pe un server îndepărtat (copie de rezervă, octombrie 2026)"
        let transfer = Transfer(id: TransferID(engine: .transmission, native: "detail"), name: long, status: .downloading,
                                totalBytes: 33_600_000_000, completedBytes: 12_000_000_000, uploadedBytes: 3_000_000_000,
                                downloadSpeed: 18_400_000, uploadSpeed: 820_000, etaSeconds: 7_198, connections: 48, seeders: 12,
                                leechers: 30, ratio: 0.25, directory: URL(fileURLWithPath: "/Users/someone/Downloads/Torrents"),
                                source: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=" + long,
                                addedAt: Date(timeIntervalSince1970: 1_792_800_000), isWarning: true)
        let detail = sampleTorrentDetail()
        return withMainWindow(language: language) { model, _ in
            model.injectForPreview([transfer])
            model.sidebarSelection = .filter(.all)
            model.selection = [transfer.id]
            model.torrentDetailForPreview(transfer.id, detail)
            model.inspectorTab = tab
            model.isInspectorVisible = true
        } body: { window, model, settings in
            @MainActor func contentFits(_ width: CGFloat, at windowWidth: Int) -> Bool {
                let host = NSHostingController(rootView: TransferDetailContent(transfer: transfer).environment(model).environment(settings))
                let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                guard size.width <= width + 0.5 else {
                    FileHandle.standardError.write(Data("\(tab) content needs \(size.width) > \(width) at \(windowWidth)\n".utf8))
                    return false
                }
                return true
            }
            guard contentFits(MainWindowLayout.inspector.min, at: 0) else { return 20 }
            for width in widths {
                layOut(window, width: width)
                layOut(window, width: width)
                if let code = inspectorShown(window, width: width) { return code }
                guard let content = window.contentView, let inspector = splitViews(in: content).last?.arrangedSubviews.last,
                      contentFits(inspector.frame.width, at: width) else { return 20 }
            }
            layOut(window, width: Int(MainWindowLayout.minWidth))
            snapshot(window, name: "\(language)-window-inspector-tab-\(tab.rawValue)")
            // Ekran dışı pencerede denetçinin açılış animasyonu bitmez ve içeriği çizilmez; içerik ayrıca en dar genişlikte
            // çizilir (yalnızca DESCARCATOR_SNAPSHOT_DIR verilince).
            if ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"] != nil {
                let host = NSHostingController(rootView: TransferDetailContent(transfer: transfer).environment(model).environment(settings)
                    .frame(width: MainWindowLayout.inspector.min).background(Color(nsColor: .windowBackgroundColor)))
                let panel = OffscreenWindow(contentViewController: host)
                panel.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
                panel.orderFrontRegardless()
                settle(panel)
                snapshot(panel, name: "\(language)-inspector-content-\(tab.rawValue)")
                panel.close()
            }
            return 0
        }
    }

    /// Ekleme penceresi açık ana pencere. - Returns: 0 başarı; 2 ayarlar; 3 sayfa açılmadı; 4 sayfa ekrandan yüksek;
    /// 6 sayfa ya da içeriği sabit genişliğinden geniş.
    enum AddTorrentCase: CaseIterable {
        case file
        case conflict
        case magnet
    }

    static func runAddTorrentSheet(language: String, kind: AddTorrentCase, screenHeight: CGFloat, widths: [Int]) -> Int32 {
        let magnet = kind == .magnet
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        let long = "Un nume foarte lung pentru o colecție descărcată (ediție completă, octombrie 2026, toate discurile)"
        let destination = URL(fileURLWithPath: "/Users/someone/Library/Mobile Documents/a very long folder name for torrents/Descărcări")
        let files = (0..<60).map { TorrentMetainfo.File(path: "\(long)/Disc \($0 / 10)/\($0 % 3 == 0 ? long : "piesa") \($0).flac",
                                                        length: 41_000_000 + Int64($0)) }
        var item = magnet
            ? PendingTorrent(source: .magnet("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=x",
                                             MagnetInfo("magnet:?dn=" + long.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)),
                             destination: destination, startNow: false)
            : PendingTorrent(source: .file(URL(fileURLWithPath: "/tmp/x.torrent"), Data(), TorrentMetainfo(name: long, files: files, isPrivate: true)),
                             destination: destination, startNow: true)
        if !magnet { item.wanted[2] = false; item.priorities[1] = .high }
        if kind == .conflict {
            item.conflict = TorrentNameConflict(name: long, isFile: false, existingFiles: 12, totalFiles: files.count)
            item.keptBothName = long + " 2"
            item.nameChoice = .replace
        }
        let others = (0..<2).map { _ in item }
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, screenHeight)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        layOut(window, width: 1120)
        model.addTorrentRequest = AddTorrentRequest(items: [item] + others)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let sheet = window.attachedSheet else { return 3 }
        for width in widths { layOut(window, width: width) }
        guard sheet.frame.height <= screenHeight else {
            FileHandle.standardError.write(Data("sheet \(Int(sheet.frame.height)) > screen \(Int(screenHeight))\n".utf8))
            return 4
        }
        let host = NSHostingController(rootView: AddTorrentSheet().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, screenHeight))
        let size = host.sizeThatFits(in: CGSize(width: AddTorrentSheet.width, height: .greatestFiniteMagnitude))
        guard sheet.frame.width <= AddTorrentSheet.width + 1, size.width <= AddTorrentSheet.width + 0.5 else {
            FileHandle.standardError.write(Data("sheet \(sheet.frame.width), content \(size.width) > \(AddTorrentSheet.width)\n".utf8))
            return 6
        }
        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = sheet.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                .appendingPathComponent("\(language)-add-torrent-\(kind)-\(Int(screenHeight)).png"))
        }
        return 0
    }

    /// Durumları sırayla dener; ilk başarısız olanın adını yazar ve kodunu döndürür (0: hepsi başarılı).
    static func firstFailure(_ cases: [(String, () -> Int32)]) -> Int32 {
        for (name, run) in cases {
            let code = run()
            ChildWatchdog.progress()
            if code != 0 {
                FileHandle.standardError.write(Data("\(name): \(code)\n".utf8))
                return code
            }
        }
        return 0
    }

    /// Torrent oluşturma penceresi açık ana pencere. - Returns: 0 başarı; 2 ayarlar; 3 sayfa açılmadı; 4 sayfa ekrandan
    /// yüksek; 6 sayfa ya da içeriği sabit genişliğinden geniş.
    static func runCreateTorrentSheet(language: String, creating: Bool, screenHeight: CGFloat, widths: [Int]) -> Int32 {
        guard let store = try? TestDefaults("DescarcatorLayout") else { return 2 }
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = AppLanguage(rawValue: language) ?? .tr
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")))
        model.engineStates = [.aria2: .running(version: "1.37.0"), .transmission: .running(version: "4.1.4"),
                              .rclone: .running(version: "v1.75.2")]
        var request = CreateTorrentRequest(source: URL(fileURLWithPath:
            "/Users/someone/Library/Mobile Documents/a very long folder name for torrents/Un nume foarte lung pentru o colecție (ediție completă, octombrie 2026)"))
        request.trackersText = (1...6).map { "udp://tracker\($0).example.org:6969/announce?passkey=0123456789abcdef0123456789abcdef" }
            .joined(separator: "\n")
        request.comment = String(repeating: "Comentariu lung ", count: 12)
        request.seed = true
        if creating {
            request.isCreating = true
            request.progressDone = 123_456
            request.progressTotal = 987_654
        } else {
            request.trackersText = ""
            request.isPrivate = true
        }
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: ContentView().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, screenHeight)
            .frame(minWidth: MainWindowLayout.minWidth, minHeight: MainWindowLayout.minHeight))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = OffscreenWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        defer { window.close() }
        layOut(window, width: 1120)
        model.createTorrentRequest = request
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let sheet = window.attachedSheet else { return 3 }
        for width in widths { layOut(window, width: width) }
        guard sheet.frame.height <= screenHeight else {
            FileHandle.standardError.write(Data("sheet \(Int(sheet.frame.height)) > screen \(Int(screenHeight))\n".utf8))
            return 4
        }
        let host = NSHostingController(rootView: CreateTorrentSheet().environment(model).environment(settings)
            .environment(\.sheetScreenHeight, screenHeight))
        let size = host.sizeThatFits(in: CGSize(width: CreateTorrentSheet.width, height: .greatestFiniteMagnitude))
        guard sheet.frame.width <= CreateTorrentSheet.width + 1, size.width <= CreateTorrentSheet.width + 0.5 else {
            FileHandle.standardError.write(Data("sheet \(sheet.frame.width), content \(size.width) > \(CreateTorrentSheet.width)\n".utf8))
            return 6
        }
        if let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = sheet.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory)
                .appendingPathComponent("\(language)-create-torrent-\(creating ? "creating" : "idle")-\(Int(screenHeight)).png"))
        }
        return 0
    }

    /// Aktarım tarafındaki görünümlerin en küçük genişliği, sütunlar en genişken içeriğe kalan alana sığar
    /// (`MainWindowLayout.narrowestContentWidth`). - Returns: 0 başarı; 2 ayarlar açılamadı; 17 görünüm sığmıyor.
    static func runContentMinimums(language: String) -> Int32 {
        let transfers = sampleRowTransfers()
        return withMainWindow(language: language) { model, _ in
            model.injectForPreview(transfers)
        } body: { _, model, settings in
            let room = MainWindowLayout.narrowestContentWidth
            var views: [(String, AnyView)] = [
                ("welcome", AnyView(WelcomeView())), ("status bar", AnyView(StatusBar())), ("list", AnyView(TransferListView())),
                ("search", AnyView(TransferEmptyStateView(state: .search(query: "a search that matches nothing", filter: .all),
                                                          model: model, settings: settings))),
            ]
            for filter in TransferFilter.allCases where filter != .all {
                views.append(("empty \(filter)", AnyView(TransferEmptyStateView(state: .filter(filter), model: model, settings: settings))))
            }
            for transfer in transfers {
                views.append(("row \(transfer.status)", AnyView(TransferRow(transfer: transfer, model: model, settings: settings))))
            }
            for (name, view) in views {
                let host = NSHostingController(rootView: view.environment(model).environment(settings))
                let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 10_000)).width
                guard minimum <= room else {
                    FileHandle.standardError.write(Data("\(name) needs \(minimum) > \(room)\n".utf8))
                    return 17
                }
            }
            return 0
        }
    }

    /// DESCARCATOR_SNAPSHOT_DIR verilirse pencerenin son düzeni PNG olarak yazılır.
    static func snapshot(_ window: NSWindow, name: String) {
        guard let directory = ProcessInfo.processInfo.environment["DESCARCATOR_SNAPSHOT_DIR"], let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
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
            model.mainBrowser.versionsRequest = VersionsRequest(remote: remote, entry: file, preview: versions)
        case .moveTo:
            let folders = (0..<20).map { RemoteEntry(path: "Klasör \($0)", name: "Klasör \($0) with a fairly long folder name", size: nil,
                                                     modified: nil, isDirectory: true) }
            model.mainBrowser.moveRequest = MoveRequest(remote: remote, entries: [file, file], startPath: "public_html/assets/images/2026", preview: folders)
        case .sameName:
            let names = (0..<10).map { "a rather long theme template file name number \($0).php" }
            // Madde 136: adı yalnızca büyük küçük harfle ayrılanlar sunucudaki adla ve açıklamayla gösterilir.
            model.mainBrowser.sameNameRequest = SameNameRequest(direction: .upload, remote: remote, folder: "public_html", conflicts: names, foldersConflict: true,
                                                    serverNames: [names[0]: names[0].uppercased(), names[1]: names[1].capitalized])
        default:
            break
        }
    }

    /// Pencereyi (ve bağlı sayfayı) bu genişliğe getirir ve AppKit'in düzen ve çizim geçişlerini çalıştırır.
    static func layOut(_ window: NSWindow, width: Int) {
        window.setContentSize(NSSize(width: width, height: 700))
        for target in [window, window.attachedSheet].compactMap({ $0 }) {
            target.layoutIfNeeded()
            target.displayIfNeeded()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
}
