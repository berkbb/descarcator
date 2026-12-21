// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation
import Observation
import ServiceManagement
@preconcurrency import UserNotifications

/// Bir motorun durumu.
enum EngineState: Equatable {
    case stopped
    case starting
    case running(version: String)
    case failed(message: String)

    var isRunning: Bool { if case .running = self { true } else { false } }
}

/// Kenar çubuğunda seçilen öğe: ana sayfa, bir süzgeç, bir etiket (madde 21) ya da bir uzak bağlantı.
enum SidebarItem: Hashable {
    /// Ana sayfa (Arhivar'daki gibi): aktarım olsa da karşılama ekranı gösterilir.
    case home
    case filter(TransferFilter)
    case label(String)
    case remote(String)

    /// Aktarım listesini gösteren öğe (süzgeç ya da etiket).
    var showsTransfers: Bool {
        switch self {
        case .filter, .label: true
        case .home, .remote: false
        }
    }
}

/// Gönderilen bir macOS bildirimi (testler `AppModel.notificationSink` ile görür; ses yalnızca bildirimle çalar).
struct AppNotification: Equatable {
    let title: String
    let body: String
    let userInfo: [String: String]
    let playsSound: Bool
    /// Düğmeleri (madde 68): `NotificationActions.finishedCategory` ya da `failedCategory`; öbür bildirimlerde nil.
    var category: String? = nil
}

/// Bir bildirimin Bildirim Merkezi'ne verilişinin sonucu (madde 152).
enum NotificationDelivery: Equatable, Sendable {
    case delivered
    /// İzin verilmedi (ayrıntı günlüğe yazılır).
    case refused(String?)
    /// `add` hata döndürdü.
    case failed
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let systemImage: String
    var revealURL: URL?
    /// Çöp Sepeti'ne az önce taşınan öğeler (madde 454): balon Geri Al düğmesi gösterir, düğme onları geri koyar.
    var putBack: [TrashedItem] = []
}

struct AlertItem: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var isDestructive = false
    /// Vazgeç düğmesinin başka bir adı ve işi (ör. "Şifreleme": bir daha sorulmaz).
    var cancelTitle: String?
    var cancelAction: (() -> Void)?
    /// İkinci bir seçenek (ör. "Duraklat ve Bağlantıyı Kes").
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?
    /// İkinci seçenek veriyi Çöp Sepeti'ne taşır (ör. "Kaldır ve Verileri Çöp Sepeti'ne Taşı"); varsayılan düğme olmaz.
    var secondaryIsDestructive = false
    /// Uyarının adını verdiği Ayarlar bölmesi (madde 130): Ayarları Aç düğmesi o bölmeyi açar (uyarının vazgeç işiyle).
    var settingsPane: SettingsPane?

    /// Sıradaki bir uyarının tam aynısı (madde 479): aynı uyarı ya da aynı başlık ve iletiyle düğmesiz bir bildiri. İşleri
    /// karşılaştırılamayan sorular yalnızca kendilerinin aynısıdır: aynı metinli iki soru (ör. aynı adlı iki klasörün iCloud
    /// sorusu) ayrı aktarımlarındır, ikisi de sorulur.
    func isDuplicate(of other: AlertItem) -> Bool {
        if id == other.id { return true }
        guard !hasActions, !other.hasActions else { return false }
        return title == other.title && message == other.message
    }

    private var hasActions: Bool { action != nil || cancelAction != nil || secondaryAction != nil }
}

extension AlertItem {
    /// Bir hatanın uyarısı; hata bir Ayarlar bölmesini adlandırıyorsa (madde 130) Ayarları Aç düğmesiyle.
    init(error: Error, settings: AppSettings) {
        self.init(title: settings.t(.errorTitle), message: settings.engineError(error))
        settingsPane = SettingsPane.named(by: error)
    }
}

/// Ayarlar penceresinin bölmeleri (madde 130), sekmelerin sırasıyla.
enum SettingsPane: String, CaseIterable, Hashable {
    case general, transfers, torrents, connections, network, volumes, shortcuts, engines

    /// Metni bir bölmeyi adlandıran hata: rclone yapılandırmasının parolası anahtar zincirinde yok (Bağlantılar), kum havuzu
    /// başlatılamadı (Motorlar).
    static func named(by error: Error) -> SettingsPane? {
        switch error {
        case RcloneConfigError.passwordMissing: .connections
        case EngineError.sandboxUnavailable, EngineError.sandboxFailed: .engines
        default: nil
        }
    }
}

/// Ayarlar penceresinde seçili bölme (madde 130): Ayarları Aç düğmeleri önce bunu değiştirir, sonra pencereyi açar.
@MainActor @Observable final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var pane: SettingsPane = .general
}

/// Bir aktarım satırının sağındaki, her zaman görünen düğmeler (`AppModel.rowActions(for:)`).
struct TransferRowActions: Equatable {
    enum Toggle: Equatable {
        case pause
        case resume
        case retry
    }

    /// Duraklat/Sürdür (hatalıysa Yeniden Dene); nil: düğme yok.
    var toggle: Toggle?
    /// Göndermeyi Durdur ya da Durdur…; bitmiş aktarımda nil.
    var stop: AppModel.StopKind?
    /// ✕ her zaman gösterilir; bitmemiş aktarımda önce sorar.
    var removeAsks: Bool
}

/// Aktarım listesinin boş hâli (`AppModel.transferListEmptyState`).
enum TransferListEmptyState: Equatable {
    /// Hiç aktarım yok ve "Tümü" seçili ya da ana sayfa seçili: karşılama ekranı.
    case welcome
    /// Seçili süzgeçte aktarım yok ("Duraklatılan aktarım yok").
    case filter(TransferFilter)
    /// Süzgeçte aktarım var ama arama hiçbiriyle eşleşmedi.
    case search(query: String, filter: TransferFilter)
    /// Etiketi taşıyan aktarım yok (madde 21; etiket bir grupta tanımlı ya da aktarımları kaldırıldı).
    case label(String)
    /// Etiketin aktarımları var ama arama hiçbiriyle eşleşmedi.
    case labelSearch(query: String, label: String)
}

/// Bağlantı Ekle sayfasının metni (madde 8): sayfa düzenler; sayfa açıkken Hizmetler menüsünden ya da tarayıcı eklentisinden
/// gelen bağlantılar bu metnin sonuna eklenir, kullanıcının yazdığının yerine geçmez.
@Observable final class AddLinksDraft {
    var text: String
    /// Bağlantılar başka bir uygulamadan geldi: sayfa Ekle'ye basılmadan hiçbir şeyin indirilmediğini söyler.
    var receivedFromOtherApp = false
    /// Başka uygulamalardan gelip alınmayan bağlantılar (şema, kullanıcı adı ya da parola, gizli karakter, sınır).
    var leftOut = 0
    /// Yinelenen bağlantıların işaretleri (madde 456; satır numarasına göre) ve hesaplandıkları metin: metin değişince eski
    /// işaretler gösterilmez, yenisi ana aktörün dışında hesaplanır (`AppModel.refreshDuplicateMarks`).
    var duplicates: [Int: DuplicateLinks.Mark] = [:]
    var duplicatesText: String?

    init(text: String) { self.text = text }

    /// Bu metnin işaretleri (metin işaretlerden sonra değiştiyse boş).
    var currentDuplicates: [Int: DuplicateLinks.Mark] { duplicatesText == text ? duplicates : [:] }
}

/// Bağlantı Ekle sayfası (önceden doldurulabilir: yapıştırma, sürükle-bırak, Hizmetler menüsü, tarayıcı eklentisi).
struct AddLinksRequest: Identifiable {
    let id = UUID()
    /// Sayfanın düzenlediği metin; sayfa açıkken gelen bağlantılar buna eklenir (kimlik değişmez, sayfa yeniden açılmaz).
    let draft: AddLinksDraft
    var text: String {
        get { draft.text }
        nonmutating set { draft.text = newValue }
    }
    var directory: URL
    /// Eklenen aktarımların etiketi (madde 21; kenar çubuğunda bir etiket seçiliyken o).
    var label: String?
    /// Özet alanının ilk metni (madde 69; düzen testleri için).
    var checksum: String
    /// Klasör varsayılan indirme klasörüdür: indirme klasörü kuralları (madde 71) onun yerine geçebilir. Klasör seçilince ya da
    /// etiketin klasörü verilince kapanır.
    var followsRules: Bool
    /// Kaynak sayfa (madde 518); çoğaltılan indirmeninki.
    var referer: String

    init(text: String, directory: URL, label: String? = nil, checksum: String = "", followsRules: Bool = false, referer: String = "") {
        draft = AddLinksDraft(text: text)
        self.directory = directory
        self.label = label
        self.checksum = checksum
        self.followsRules = followsRules
        self.referer = referer
    }
}

/// Bağlantı sayfası; `draft` formu önceden doldurur.
struct NewConnectionRequest: Identifiable {
    enum Mode: Equatable {
        case new
        /// Var olan bağlantı; `section` yapılandırmadaki değerleridir (gizli değerler gösterilmez).
        case edit(name: String, section: [String: String])
        /// Var olan bağlantının yeni adla kopyası (tarayıcıda oturum açılmayan bağlantılar; parolalar kopyalanır).
        case duplicate(section: [String: String])

        var section: [String: String]? {
            switch self {
            case .new: nil
            case .edit(_, let section), .duplicate(let section): section
            }
        }
    }

    let id = UUID()
    var draft = ConnectionDraft()
    var mode: Mode = .new
}

/// Paylaşım bağlantısı sayfası.
struct ShareLinkRequest: Identifiable {
    let id = UUID()
    let remote: RemoteConnection
    let entry: RemoteEntry
    /// Ekran dışı çizim ve düzen testleri: sayfa bağlantı oluşturulmuş olarak açılır.
    var preview: RemoteShareLink?
}

/// Bağlantı değiştirilemedi.
enum ConnectionChangeError: Error, Equatable {
    /// Bağlantının süren aktarımları var (ad değiştirilirse işleri eski adla sürerdi).
    case transfersActive
    /// Bağlantı Finder'da bağlı (birimin süreci eski adı kullanır).
    case mounted
}

/// Uzak dosya tarayıcısının durumu (Cyberduck'taki gibi).
struct RemoteBrowserState: Equatable {
    var remote: RemoteConnection
    var path: String
    var entries: [RemoteEntry] = []
    var isLoading = false
    var error: String?
    /// Geri ve İleri geçmişi (madde 34; ⌘[ ve ⌘]): bu bağlantıda önceden açılan klasörler, en yenisi sonda.
    var back: [String] = []
    var forward: [String] = []
}

/// Tarayıcıda alt klasörlerde aramanın durumu (madde 29).
enum RemoteSearchState: Equatable {
    case idle
    /// Bu klasörde bu sorgu aranıyor.
    case searching(path: String, query: String)
    /// Sonuçlar (`truncated`: `RemoteEntryFilter.searchResultLimit` aşıldı, ilk sonuçlar gösteriliyor).
    case done(path: String, query: String, results: [RemoteEntry], truncated: Bool)
    case failed(path: String, query: String, message: String)

    var isRunning: Bool { if case .searching = self { true } else { false } }
}

/// Uygulamanın tek modeli: motorlar, aktarımlar, kayıtlar, uzak bağlantılar ve sayfalar.
@Observable
final class AppModel {
    static let shared = AppModel()

    let settings: AppSettings
    /// Uygulama günlüğü (Pencere › Uygulama Günlüğü, Konsol, `~/Library/Logs/Descarcator/Descarcator.log`). Testlerde
    /// paylaşılan günlük yalnızca bellektedir; dosyayı deneyen testler kendi günlüğünü verir.
    @ObservationIgnored let appLog: AppLog
    /// Açılışın başladığı an (açılış süresi günlüğe yazılır).
    @ObservationIgnored var launchStarted: ContinuousClock.Instant?
    /// Bildirim izninin sonucu bu açılışta günlüğe yazıldı mı (her bildirimde yeniden yazılmasın).
    @ObservationIgnored var loggedNotificationPermission = false
    @ObservationIgnored var loggedNotificationRefusal = false
    /// Son çıkış hazırlığının adım süreleri (testler okur; günlüğe de yazılır).
    @ObservationIgnored var lastQuitTimings: QuitTimings?
    /// Çıkış kesinleşti: pencereler ve menü çubuğu simgesi gizlendi, motorlar arka planda duruyor (`QuitFlow`).
    var hidesInterfaceForQuit = false

    // MARK: Motorlar
    var engineStates: [EngineKind: EngineState] = [.aria2: .stopped, .transmission: .stopped, .rclone: .stopped]
    var engineInfos: [EngineKind: EngineInfo] = [:]
    /// Başlatması henüz bitmemiş (durumu "başlatılıyor") motorun çıkış bildirimi ve son çıktısı: `startEngine` motoru
    /// çalışıyor saymadan önce buna bakar.
    @ObservationIgnored var exitedWhileStarting: [EngineKind: String] = [:]
    /// Transmission'ın şu an kullandığı eş kapısı (rastgele kapıda açılışta seçilen; madde 17).
    var activePeerPort: Int?
    /// Eş kapısı sınamasının son sonucu (yalnızca kullanıcı isteyince; Transmission'ın dış hizmetine sorulur).
    var portCheck: PortCheckState = .idle
    /// Eş engelleme listesi (madde 20): güncellemenin durumu ve yüklü kural sayısı (Transmission'dan).
    var blocklistState: BlocklistState = .idle
    var blocklistRules: Int?
    /// Haftalık güncellemenin son denemesi (başarısızsa saatte bir yeniden denenir).
    @ObservationIgnored var blocklistLastAttempt: Date?
    /// Alternatif hız zamanlamasının son hesaplanan durumu (madde 14); nil: henüz hesaplanmadı (açılışta ya da zamanlama
    /// değişince kip zamanlamaya uyar). Kip yalnızca bu durum değişince (başlangıç ya da bitiş geçilince) değiştirilir.
    @ObservationIgnored var scheduledAltSpeed: Bool?
    /// Zamanlamanın son hesaplandığı an (uykuda ya da saat ileri alınınca geçilen sınırları bulmak için).
    @ObservationIgnored var lastScheduleCheck: Date?
    /// Saat (testler zamanlamayı belirli anlarda dener).
    @ObservationIgnored var clock: () -> Date = { Date() }
    /// Uyanma, saat ve saat dilimi değişikliği gözlemcileri (zamanlama hemen yeniden hesaplanır).
    @ObservationIgnored var speedScheduleObservers: [NSObjectProtocol] = []

    // MARK: Ağ (madde 48, 49)
    /// macOS'in vekil sunucu ayarları (Ayarlar › Ağ'da gösterilir; anahtar kapalıyken de okunur).
    var systemProxy: SystemProxySettings = .none
    /// Vekil sunucu parolasının durumu (parolanın kendisi hiç gösterilmez).
    var proxyPassword: ProxyPasswordState = .notNeeded
    /// Ağ ayarı değişen ama henüz boşalmadığı için yeniden başlatılmayan motorlar.
    var networkRestartsPending: Set<EngineKind> = []
    /// Sistem ayarlarını okur. Testler ve paket dışı çalıştırmalar kullanıcının gerçek vekil sunucusunu hiç okumaz.
    @ObservationIgnored var readSystemProxy: () -> SystemProxySettings = {
        Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier ? SystemProxySettings.current() : .none
    }
    /// Vekil sunucu parolasının okunduğu anahtar zinciri (testler geçici bir anahtar zinciri verir).
    @ObservationIgnored var proxyKeychain = ProxyKeychain()
    /// Motorlara verilen vekil sunucu (parolalarıyla; yalnızca bellekte). nil: doğrudan bağlantı.
    @ObservationIgnored var engineProxy: EngineProxy?
    /// `engineProxy`'nin hesaplandığı sistem ayarları (değişmedikçe anahtar zincirine yeniden sorulmaz).
    @ObservationIgnored var resolvedProxy: (system: SystemProxySettings, enabled: Bool)?
    @ObservationIgnored var proxyCheckedAt = Date.distantPast
    /// Her motorun başlatıldığı ağ ayarları: istenenden farklıysa motor boşalınca yeniden başlatılır.
    @ObservationIgnored var appliedNetwork: [EngineKind: EngineNetworkConfiguration] = [:]
    static let proxyCheckInterval: TimeInterval = 5

    @ObservationIgnored let aria2: Aria2Service
    @ObservationIgnored let transmission: TransmissionService
    @ObservationIgnored let rclone: RcloneService
    /// rclone yapılandırma parolasının anahtar zinciri (testler geçici bir anahtar zinciri verir).
    @ObservationIgnored let keychain: RcloneKeychain
    @ObservationIgnored let supportDirectory: URL
    @ObservationIgnored private let store: TransferRecordStore

    // MARK: Günlükler (madde 51, 25)
    /// Uygulamanın günlük klasörü (`~/Library/Logs/Descarcator`; testlerde destek klasörünün içinde). Motorlar buraya hiç
    /// yazmaz ve buradan okuyamaz: satırları uygulama arındırıp yazar.
    @ObservationIgnored let logDirectory: URL
    /// Her motorun arındırılmış çıktısı (son satırlar; ayrıntılı günlük açıkken dosyaya da yazılır). Motor yeniden başlasa
    /// da aynı defter sürer.
    @ObservationIgnored let engineLogs: [EngineKind: EngineLogBook] =
        Dictionary(uniqueKeysWithValues: EngineKind.allCases.map { ($0, EngineLogBook(engine: $0)) })
    /// Bir klasörü Finder'da gösterir (testler Finder'ı açmadan kaydeder).
    @ObservationIgnored var revealInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// Bir klasörü Finder'da açar (testler Finder'ı açmadan kaydeder).
    @ObservationIgnored var openFolder: (URL) -> Void = { NSWorkspace.shared.open($0) }

    // MARK: İstatistikler (madde 25)
    /// Uygulamanın açılışlar arasında saydığı aria2 ve rclone toplamları (`statistics.json`).
    var appStatistics = AppStatistics()
    /// Bu açılışta sayılanlar (aria2, rclone).
    var sessionStatistics: [EngineKind: ByteTotals] = [:]
    /// Motorların kendi bildirdikleri (İstatistikler penceresi açıkken okunur).
    var engineStatistics: EngineStatisticsSnapshot?
    @ObservationIgnored var byteCounter = TransferByteCounter()
    @ObservationIgnored var statisticsDirty = false
    @ObservationIgnored var statisticsSavedAt = Date.distantPast
    /// Madde 62: başlatmadan sonraki `session-stats` okuması başarısız oldu; kayıtlı `transmissionAtStop` bu daemon'dan
    /// önceki oturumundur ve sıradaki başarılı okumada (durdurmadan önce, İstatistikler penceresi) karara bağlanır.
    @ObservationIgnored var transmissionStatisticsUnsettled = false
    /// Testler daemon yerine bunu verir (madde 62: başarısız okumalar); nil: çalışan daemon'un `session-stats`'ı.
    @ObservationIgnored var transmissionStatsSource: (() async throws -> TransmissionSessionStats)?
    /// Açılış anı: bundan sonra eklenen aktarımlar ilk görülüşlerinde baştan sayılır.
    @ObservationIgnored var launchedAt = Date()
    /// Madde 529: başka bir aktarımın yerine yeni kimlikle eklenenler (Yeniden Dene, Başka Klasöre İndir, veriyi taşıma,
    /// Metalink'in yeniden başlaması): motor çoğunlukla yarım dosyayla sürer, ilk bildirdiği bayt diskte zaten olandır. Bu
    /// açılışta eklenmiş olsalar da baştan değil, ilk görülüşlerindeki değerden sayılırlar (yoksa o bayt ikinci kez
    /// sayılırdı); baştan başlayanların en çok ilk yenilemeye kadar inen baytı sayılmaz.
    @ObservationIgnored var bytesCarriedOver: Set<TransferID> = []

    // MARK: Aktarım geçmişi (madde 72)
    /// Biten, hata veren, durdurulan ve kaldırılan aktarımlar (`history.json`; Pencere › Aktarım Geçmişi).
    var transferHistory: [TransferHistoryEntry] = []
    /// Geçmişin en çok kayıt sayısı (testler küçültür).
    @ObservationIgnored var historyCapacity = TransferHistory.capacity
    @ObservationIgnored var historyDirty = false
    @ObservationIgnored var historySavedAt = Date.distantPast
    @ObservationIgnored var loggedHistoryTrim = false
    @ObservationIgnored var loggedHistorySaveFailure = false
    /// Veri taşıma süresinin son eklendiği yenileme.
    @ObservationIgnored var lastActiveTick: Date?

    // MARK: Aktarımlar
    private(set) var transfers: [Transfer] = []
    /// Madde 530: kayıtlara her yazış (yerinde değişiklikler de) `recordsRevision`'ı artırır; `rebuildTransfers` listeyi
    /// yalnızca girdilerinden biri değiştiyse yeniden kurar.
    @ObservationIgnored var records: [TransferID: TransferRecord] = [:] {
        didSet { recordsRevision &+= 1 }
    }
    @ObservationIgnored private var recordsRevision: UInt64 = 0
    /// Kayıtlara bağlı öbür önbelleklerin anahtarı (`recordsRevision`).
    var recordsRevisionForMemos: UInt64 { recordsRevision }
    /// Klasör izni bekleyen kayıtların kimlikleri, kayıtların o hâli için (`accessNotes`).
    @ObservationIgnored var waitingForAccessMemo: (revision: UInt64, ids: [TransferID])?
    /// `rebuildTransfers`'ın son kurduğu liste ve onu belirleyen girdiler (madde 530). Geçerlilik kuralı: girdilerin hepsi
    /// (`RebuildInputs`) ve `transfers`'ın kendisi son kurulduğundaki gibiyse liste yeniden kurulmaz; herhangi biri
    /// değiştiyse kurulur. Testler nil yaparak önbelleksiz kurmayı zorlar.
    @ObservationIgnored var rebuildMemo: (inputs: RebuildInputs, result: [Transfer])?
    /// Listenin gerçekten kurulduğu sayı (testler).
    @ObservationIgnored private(set) var rebuildCount = 0
    @ObservationIgnored var recordsDirty = false
    /// Son yazmanın anı, modelin saatiyle (`clock`): testler aralığı gerçek zaman beklemeden dener.
    @ObservationIgnored private var lastSave = Date.distantPast
    /// Zorlanmayan iki yazma arasındaki en kısa süre (saniye).
    nonisolated static let saveSpacing: TimeInterval = 5
    /// Kayıt dosyasının yazıldığı sıra (madde 530): yenilemenin arka plandaki yazması ve zorla kaydetmeler aynı seri
    /// kuyruktan geçer, yani dosyaya hep veriliş sırasıyla yazılır; zorla kaydetme süren yazmayı bekler.
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "com.babadogantech.descarcator.records-save", qos: .utility)
    /// Kullanıcının listeden kaldırdığı aktarımlar: motor bırakırken başlamış bir yenileme eski durumu birleştirip kaydı
    /// geri getirmez (aria2'de sonra "motorda yok" hatası olurdu). Aynı torrent yeniden eklenince çıkarılır.
    @ObservationIgnored var removedTransfers: Set<TransferID> = []
    /// Madde 524: motoru çalışmazken (ya da çağrısı başarısızken) kaldırılan ya da durdurulan aktarımlar; motor her
    /// başlayınca yeniden bırakılır, motor onaylayınca çıkar. `pending-engine-removals.json`'da saklanır.
    @ObservationIgnored var pendingEngineRemovals: Set<TransferID> = []
    /// Testler motorların yerine bunu verir: aktarımı motordan bırakır (hata: motor onaylamadı).
    @ObservationIgnored var engineRemoval: ((TransferID) async throws -> Void)?
    /// Madde 501: verisi Çöp Sepeti'ne taşınarak kaldırılan aktarımların kayıtları (en çok `removedForPutBackLimit`): Geri
    /// Koy verilerini kendi yerlerine koyarsa aktarım listeye duraklatılmış geri eklenir. Geçmiş kaydı duranların küçük bir
    /// kopyası `put-back-records.json`'dadır (`PutBackReaddStore`): yeniden açılıştan sonra da geri eklenir.
    @ObservationIgnored var removedForPutBack: [RemovedForPutBack] = []
    /// Madde 501: süren yükleme ve iki yönlü eşitleme çalışmalarının biriken `core/transferred` öğeleri (yalnızca bellekte;
    /// çalışma bitince sunucuda geri alma kaydı bunlardan yazılır).
    @ObservationIgnored var syncTransferLogs: [TransferID: SyncTransferLog] = [:]
    /// Madde 501: yükleme ve iki yönlü çalışmanın ilk başlatılmasından önce sunucu klasöründeki klasörler (yalnızca bellekte;
    /// değer nil: okunamadı, kanıt yok). Sunucuda geri alma yalnızca bu listede olmayan klasörleri bütün olarak taşır.
    @ObservationIgnored var syncServerFoldersBefore: [TransferID: Set<String>?] = [:]
    /// Geri Koy'dan sonraki yeniden ekleme (testler bekler).
    @ObservationIgnored var putBackReaddTask: Task<Void, Never>?
    /// Madde 501: geçmişin tuzlu adres özeti (ilk kullanımda okunur ya da oluşturulur; okunamazsa nil kalır).
    @ObservationIgnored var linkDigestLoad: (tried: Bool, digest: LinkDigest?) = (false, nil)
    /// Madde 498: duraklatılmış Metalink bağlantısını (aria2 oturumundan) bekleyen kayıtlar → bağlantının GID'i.
    @ObservationIgnored var metalinkLinkWaits: [TransferID: String] = [:]
    var selection: Set<TransferID> = []
    var sidebarSelection: SidebarItem = .filter(.all)
    var isInspectorVisible = false
    /// Ana pencere ekranda görünüyor (madde 459; `ContentView`'daki `WindowVisibilityReader` yazar, testler doğrudan). Parça
    /// çubukları, Ayrıntılar'daki torrentin ayrıntıları ve rclone klasör aktarımının dosyaları yalnızca bu pencerede
    /// gösterilir (tarayıcı pencereleri göstermez): pencere kapalı, küçültülmüş, gizli ya da tümüyle örtülüyken istenmez.
    /// Yeniden görününce yenileme beklemeden çalışır.
    @ObservationIgnored var isMainWindowVisible = false {
        didSet { if isMainWindowVisible, !oldValue { refreshNow() } }
    }
    var searchText = ""
    private(set) var totalDownloadSpeed: Int64 = 0
    private(set) var totalUploadSpeed: Int64 = 0
    /// Seçili tek torrentin dosya listesi (ayrıntı penceresi için ayrıca istenir).
    var detailFiles: [TransferID: [TransferFile]] = [:]
    /// Seçili tek torrentin ayrıntıları (dosyalar ve seçimleri, eşler, izleyiciler); Ayrıntılar açıkken her yenilemede okunur.
    var torrentDetails: [TransferID: TorrentDetail] = [:]
    /// Ayrıntılar'da seçili sekme (torrentlerde Bilgi, Dosyalar, Eşler, İzleyiciler).
    var inspectorTab: InspectorTab = .info

    // MARK: Uzak bağlantılar
    private(set) var remotes: [RemoteConnection] = []
    /// Dosyaları bu Mac'te duran bağlantılar (madde 100: `local`, `alias` ve onları saranlar; `refreshRemotes` okur).
    var remotesOnThisMac: Set<String> = []
    /// Madde 231: Ayarlar'da düşürülen ve henüz onaylanmayan saklama kuralı; onaylanana dek `settings.retentionRule` geçerlidir.
    var pendingRetentionRule: RetentionRule?
    /// Madde 231: bir eşitleme çiftinin düşürülen ve henüz onaylanmayan kuralı (aynı anda yalnızca bu ya da
    /// `pendingRetentionRule`); onaylanana dek çiftin eski kuralı geçerlidir.
    var pendingPairRetention: PendingPairRetention?
    /// Ayarlar'daki kural alanlarının düzenlediği çift; nil: bütün çiftlerin ve sürümlerin kuralı.
    var retentionTargetPair: UUID?
    /// Bekleyen kuralın önizlemesi (nil: sayılıyor).
    var retentionPreview: RetentionPreview?
    @ObservationIgnored var retentionPreviewTask: Task<Void, Never>?
    /// Ana pencerenin tarayıcısı (madde 37): bağlantı, klasör, seçim, arama, geçmiş, bilgi paneli ve tarayıcının sayfaları.
    let mainBrowser: BrowserSession
    /// Açık tarayıcı pencerelerinin oturumları (`WindowGroup("Browser", for: UUID.self)`); ana pencereninki burada değildir.
    var browserWindows: [UUID: BrowserSession] = [:]
    /// Tarayıcı penceresi açar (`AppCommands` kaydeder; model testlerinde nil: oturum yalnızca kaydedilir).
    @ObservationIgnored var openBrowserWindowScene: ((UUID) -> Void)?
    /// Bağlantıların özet desteği (`operations/fsinfo`), bilgi paneli açılınca bir kez okunur.
    var remoteHashSupport: [String: RemoteHashSupport] = [:]

    // MARK: Klasör eşitleme (madde 31)
    /// Yerel ve uzak klasör çiftleri (`<destek>/sync-pairs.json`).
    var syncPairs: [SyncPair] = []
    /// Eşitleme sayfası (yeni çift ya da düzenleme, karşılaştırma sonucu).
    var syncPairRequest: SyncPairRequest?
    /// Yedeklere Göz At sayfası (madde 104).
    var syncBackupsRequest: SyncBackupsRequest?
    /// Yedeklere Göz At sayfasının Hızlı Bakış'ta gösterdiği yedek dosyası (madde 104).
    var syncBackupPreviewURL: URL?
    /// Madde 501: çiftin eşitlenen klasörüne geri yüklenen sunucu yedeği indirmeleri; bitince dosya geri yükleme anının
    /// tarihini alır (madde 494). Yalnızca bellekte: uygulama arada kapanırsa dosya yedeğin tarihini korur.
    @ObservationIgnored var restoredIntoSyncFolder: Set<TransferID> = []
    /// Çiftlerin bu oturumda söylenen, adı `‛` içeren ve eşitlemenin dışında kalan yerel öğeleri (2026-11-07).
    @ObservationIgnored var announcedSyncQuoteNames: [UUID: [RcloneQuoteName.Found]] = [:]
    /// Süren karşılaştırma (sayfa kapanınca durdurulur).
    @ObservationIgnored var syncCompareTask: Task<Void, Never>?
    /// Çalışma başlamadan önce yerel klasörün dosyaları: bitince yeni ya da değişen dosyalar (sunucudan gelenler)
    /// karantinaya alınır (anayasa 7).
    @ObservationIgnored var syncSnapshots: [TransferID: LocalFolderSnapshot] = [:]
    /// Madde 455: karantinadan sonra bulunan ama çalışması henüz bitmiş sayılmayan geri alma kayıtları (bitince çifte yazılır).
    @ObservationIgnored var syncUndoCaptures: [TransferID: SyncRunUndo] = [:]
    /// Kendiliğinden çalışmanın son denemesi: hazırlanamayan çift (ör. rclone klasör izni için meşgul) her yenilemede
    /// değil, `syncRetryInterval` sonra yeniden denenir.
    @ObservationIgnored var syncAttempts: [UUID: Date] = [:]
    /// Madde 501: Son Çalışmayı Geri Al'ı ya da yedekten geri yüklemesi ana iş parçacığının dışında süren çiftler; bu
    /// sırada çiftin çalışması başlamaz (zamanlanmış da) ve çift kaldırılamaz (`isSyncPairBusy`).
    var syncUndoHolds: Set<UUID> = []
    /// Madde 380: bu açılışta sunucudaki yedekleri yeniden sayılmaya başlanan çalışmalar (her biri bir kez).
    @ObservationIgnored var syncBackupRecounts: Set<TransferID> = []
    /// "Bu disk takılınca eşitle" (madde 99): çiftin diskinin son görülen hâli (takılı mı); açılıştan sonraki ilk bakış
    /// yalnızca kaydedilir, takılı olmadığı görülen disk takılınca çift bir kez çalışır.
    @ObservationIgnored var syncDiskPresence: [UUID: Bool] = [:]
    /// Madde 211: bu açılışta diskine bir kez bakılan çiftler.
    @ObservationIgnored var syncDiskLaunchLooked: Set<UUID> = []
    /// Madde 116: ayarlanan gün sayısı kadar başarıyla eşitlenmeyen elle çalışan çiftler (menü çubuğu penceresindeki satır;
    /// her yenilemede `remindOverdueSyncPairs` yazar).
    var overdueSyncPairs: [UUID] = []
    static let syncRetryInterval: TimeInterval = 60
    /// rclone'un S3 sağlayıcıları için önerdiği uç noktalar ve bölgeler (Yeni Bağlantı sayfası açılınca bir kez okunur).
    private(set) var s3Hints: [String: S3ProviderHints] = [:]
    /// Google Cloud Storage'ın yükleme varsayılanları için rclone önerileri (seçenek adına göre).
    private(set) var gcsHints: [String: [RcloneConfigStep.Choice]] = [:]
    /// Etkin rclone yapılandırmasının durumu (şifreli mi).
    private(set) var rcloneConfigState: RcloneConfigState = .missing
    /// Bu oturumda şifrelenen yapılandırmanın düz metin yedeği (Ayarlar'da gösterilir).
    private(set) var rcloneConfigBackup: URL?
    /// Tarayıcıyla oturum açılan bağlantının kurulumu; yeni bağlantı bitene kadar bağlantı listesinde gösterilmez.
    private(set) var remoteSetup: RemoteSetup?
    /// Descarcator'ın kendi OAuth kayıtları (tek kaynak `OAuthRegistrations.builtIn`; testler deneme kaydı verir).
    @ObservationIgnored var oauthRegistrations: OAuthRegistrations = .builtIn
    /// Oturum açma adresini (varsayılan tarayıcı) ve Sistem Ayarları › Bildirimler'i (madde 450) açar. Testler adresi
    /// kendileri izler.
    @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// macOS'un engellediği indirme klasörleri (madde 447): korunan yerlerin ev klasörü, POSIX izinleri ve uygulamanın
    /// yazma denemesi. Testler sahtelerini verir (gerçek Masaüstü'ne, Belgeler'e ve İndirilenler'e dokunulmaz).
    @ObservationIgnored var privacyHome: String = NSHomeDirectory()
    @ObservationIgnored var posixAllowsWriting: (String) -> Bool? = { FolderPrivacy.posixAllowsWriting($0) }
    /// Henüz oluşturulmamış klasörde (aria2 hata 18, madde 474) var olan en yakın üst klasör denenir.
    @ObservationIgnored var folderWriteProbe: @Sendable (URL) -> Bool = {
        FolderPrivacy.canCreateFile(in: URL(fileURLWithPath: FolderPrivacy.nearestExistingFolder($0.path) ?? $0.path, isDirectory: true))
    }
    /// Testler kurulumu başlamadan değiştirir (ör. kökün listelenmesi yerine sahte deneme).
    @ObservationIgnored var configureSetup: ((RemoteSetup) -> Void)?
    /// Vazgeçilen kurulumların, silinene kadar listede gösterilmeyen bağlantıları.
    @ObservationIgnored private var removingRemotes: Set<String> = []
    /// Açık oturumu olan bağlantılar (kenar çubuğunda işaretlenir): tarayıcıda açık olan, aktarımı süren ya da rclone'un
    /// önbelleğinde arka ucunun hâlâ durduğu (son `sessionLifetime` içinde kullanılan) bağlantılar.
    private(set) var openSessions: Set<String> = []
    /// Bağlantıların rclone özellikleri (`operations/fsinfo`; ör. `PublicLink`), tarayıcıda açılınca bir kez okunur.
    private(set) var remoteFeatures: [String: Set<String>] = [:]
    /// Sunucuların adları nasıl karşılaştırdığı (`operations/fsinfo` `CaseInsensitive`, madde 136): yüklemeler sunucudaki
    /// adlarla buna göre karşılaştırılır. Okunamayan ya da henüz okunmamış bağlantı ayrımsız sayılır (`uploadNamesIgnoreCase`).
    /// Yapılandırmada bir bölüm değişince hepsi unutulur (alias gibi bağlantılar başkalarına bağlıdır).
    @ObservationIgnored private(set) var remoteNameCases: [String: RemoteNameCase] = [:]
    /// `local` ve yerel bir klasöre giden `alias` bağlantılarının kökleri (madde 150, `config/dump`): ad kuralı rclone'un
    /// yerel arka ucunun yanıtı yerine bu klasörün biriminden okunur.
    @ObservationIgnored private(set) var remoteLocalRoots: [String: String] = [:]
    /// `config/dump` bölümlerinin son parmak izleri (`refreshRemotes`); nil: henüz okunmadı.
    @ObservationIgnored private var remoteConfigFingerprints: [String: Int]?
    /// Ad kuralları her unutuluşta artar: unutulmadan önce başlamış bir okuma eski yanıtı yazmaz.
    @ObservationIgnored private var remoteNameCaseGeneration = 0
    /// Özellikleri okunamayan bağlantılar (uygulama günlüğüne bir kez yazılır).
    @ObservationIgnored private var featureReadFailures: Set<String> = []
    /// Bağlantının özelliklerini okur (testler başarısız ya da sahte bir yanıt verir).
    @ObservationIgnored var readFeatures: (RcloneClient, RemoteConnection) async throws -> RemoteFeatureSet = { client, remote in
        try await client.featureSet(remote)
    }
    /// Yüklenecek adın sunucudaki öğesini soran (madde 148; yanıtta nil: öğe yok) sahte sunucu; nil: rclone sorar
    /// (`operations/stat`). Testler rclone olmadan yanıt verir ya da hata atar.
    @ObservationIgnored var statUploadName: (@MainActor (RemoteConnection, String) async throws -> RemoteEntry?)?
    // MARK: Uygulama güncellemeleri (Verificator'dan uyarlandı; `AppModel+AppUpdate.swift`)
    var appUpdateState: AppUpdateState = .idle
    var updateDownloadState: UpdateDownloadState = .idle
    @ObservationIgnored var activeUpdateCheckTask: Task<AppUpdateState, Never>?
    /// GitHub'daki son sürümü soran ve sürümü indirip doğrulayan çağrılar (testler ağa çıkmadan yanıt verir).
    @ObservationIgnored var fetchLatestAppRelease: @MainActor () async throws -> AppRelease = {
        try await AppUpdateChecker.latest(repository: AppInfo.repository)
    }
    @ObservationIgnored var downloadVerifiedAppUpdate: @MainActor (AppRelease) async throws -> VerifiedUpdateResult = {
        try await AppUpdateChecker.downloadAndVerify(release: $0)
    }
    /// Güncellemesi denetlenen motorlar (`AppModel+EngineUpdate.swift`; motorun menü öğesi bu sürede kapalıdır).
    var engineUpdateChecks: Set<EngineKind> = []
    /// Her motorun son denetiminin sonucu (açılıştaki sessiz denetim, menü öğesi ya da Ayarlar › Motorlar'daki düğme);
    /// Ayarlar › Motorlar gösterir. Denetlenmemiş ya da güncellemesi yeni kurulmuş motorun kaydı yoktur.
    var engineUpdateOutcomes: [EngineKind: EngineUpdateOutcome] = [:]
    /// "Sonra" denen güncellemeler (`UpdateBannerItem.key`): ana penceredeki bant onları bu oturumda göstermez.
    var dismissedUpdateBanners: Set<String> = []
    /// Güncelleme izni bu açılışta sorulacak (kardeş uygulamalardaki ilk açılış sorusu; `presentUpdateConsentIfPending`).
    @ObservationIgnored var updateConsentPending = false
    /// Bir motorun kaynak deposundaki son sürümü soran çağrı (testler ağa çıkmadan yanıt verir).
    @ObservationIgnored var fetchLatestEngineRelease: @Sendable (EngineKind) async throws -> EngineRelease = {
        try await EngineUpdateChecker.latest($0)
    }
    /// Bir motor güncellemesinin kurulumu (menü öğeleri bu sürede kapalıdır; Ayarlar › Motorlar gösterir).
    var engineInstallState: EngineInstallState = .idle
    /// Süren kurulumun görevi (derleme iptal edilebilir; uygulama kapanırken durdurulur).
    @ObservationIgnored var engineInstallTask: Task<Void, Never>?
    /// aria2'yi ya da Transmission'ı kaynaktan derleyip uygulama paketine kuran çağrı: motor, sürüm, uygulama paketi
    /// (yoksa nil) ve kum havuzu bilgisi (testler ağa çıkmadan, derlemeden ve imzalamadan yanıt verir).
    @ObservationIgnored var buildEngineRelease: @Sendable (EngineKind, String, URL?, (home: URL, launcher: URL)?) async throws
        -> EngineSourceInstaller.Installed = { kind, version, bundle, sandbox in
        try await EngineSourceInstaller.install(kind, version: version, bundle: bundle, steps: .live(sandbox: sandbox))
    }
    /// rclone'u indirip doğrulayan ve kuran çağrı: sürüm, yönetilen motor klasörü, uygulama paketi (yoksa nil) ve tek
    /// seferlik çalıştırmaların kum havuzu bilgisi (testler ağa çıkmadan ve imzalamadan yanıt verir).
    @ObservationIgnored var installRcloneRelease: @Sendable (String, URL, URL?, (home: URL, launcher: URL)?) async throws
        -> RcloneUpdateInstaller.Installed = { version, directory, bundle, sandbox in
        try await RcloneUpdateInstaller.install(version: version, into: directory, bundle: bundle, steps: .live(sandbox: sandbox))
    }
    /// Güncellenecek uygulama paketi; paket olarak çalışmıyorsa (geliştirme, testler) nil: yalnızca yönetilen klasör.
    @ObservationIgnored var engineUpdateBundle: URL? = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : nil
    /// Paketteki motorun sürümünü okuyan çağrı (yönetilen kopyayla karşılaştırmak için; nil: motor çalıştırılıp sorulur).
    @ObservationIgnored var readBundledEngineVersion: (@MainActor (EngineKind) async -> String?)?
    @ObservationIgnored var bundledEngineVersions: [EngineKind: String] = [:]
    /// Sunucunun verdiği adı soran HEAD'i gönderen çağrı (`ServerFileName.names`; testler App Transport Security'nin düz
    /// http hatasını verir: 127.0.0.1 bu kuralın dışındadır).
    @ObservationIgnored var serverNameLoad: ServerFileName.Load = { try await $1.data(for: $0) }
    /// Ayarlar'da yazılmış ama henüz ayara geçmemiş ek izleyici metni (madde 529): alan yazma durunca bir saniye sonra
    /// uygulanır; bu sürede çıkılırsa `flushPendingExtraTrackers` çıkış yolunda ayara yazar. Yarım yazılmış adresler
    /// Transmission'a hiçbir zaman gönderilmez: motor yalnızca alan uygulanınca (ya da bir sonraki açılışta) okur.
    @ObservationIgnored var pendingExtraTrackerText: String?
    func flushPendingExtraTrackers() {
        guard let text = pendingExtraTrackerText else { return }
        pendingExtraTrackerText = nil
        let addresses = ExtraTrackers.parse(text).addresses
        if addresses != settings.extraTrackers { settings.extraTrackers = addresses }
    }
    /// Güncelleme denetiminin sonucunu gösterir (testler pencere açmadan kaydeder).
    @ObservationIgnored var showAppUpdateAlert: @MainActor (AlertItem) -> Void = AppModel.runAppUpdateAlert
    /// İndirilen dosyayı açar ("İndirince aç"; testler uygulama açmadan kaydeder).
    @ObservationIgnored var openDownloaded: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Gatekeeper değerlendirmelerinin son okunan durumu (madde 446; `AppModel+Gatekeeper.swift`).
    var gatekeeperStatus: GatekeeperStatus = .unknown
    @ObservationIgnored var gatekeeperReadAt: Date?
    @ObservationIgnored var gatekeeperRead: Task<GatekeeperStatus, Never>?
    /// `spctl --status` okuyucusu (testler sahtesini verir). Uygulama paketinin dışında hiçbir şey çalıştırmaz: bilinmiyor.
    @ObservationIgnored var readGatekeeperStatus: @MainActor () async -> GatekeeperStatus = {
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return .unknown }
        return await GatekeeperStatus.read()
    }
    /// Kapalı eş kapısının güvenlik duvarıyla ilgili nedeni (madde 452; `AppModel+Firewall.swift`); nil: okunmadı.
    var portFirewallCause: ApplicationFirewall.Cause?
    /// `socketfilterfw`'nin okuma sorguları (testler sahtesini verir). Uygulama paketinin dışında hiçbir şey çalıştırmaz.
    @ObservationIgnored var readFirewall: @MainActor (URL) async -> ApplicationFirewall.Snapshot = { daemon in
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return .unknown }
        return await ApplicationFirewall.read(app: daemon)
    }
    /// Klasörlerin şifrelenmemiş çıkarılabilir diskte olup olmadığı (madde 453; `AppModel+DiskEncryption.swift`).
    var unencryptedDiskNotes: [String: AppModel.DiskEncryptionNote] = [:]
    /// Klasörün diskini okuyan (testler sahtesini verir; gerçeği yalnızca kaynak değerlerini okur).
    @ObservationIgnored var readVolumeEncryption: @MainActor (String) async -> VolumeEncryption? = { await VolumeEncryption.read(folder: $0) }
    /// Ekleme sayfalarındaki klasörlerin diski ve boş alanı (madde 83; `AppModel+FolderSpace.swift`).
    var folderSpaces: [String: FolderSpace] = [:]
    /// Klasörün diskini ana aktörün dışında okuyan (testler sahtesini verir).
    @ObservationIgnored var readFolderSpace: @Sendable (String) async -> FolderSpace? = { path in
        await Task.detached(priority: .utility) { FolderSpace.read(folder: path) }.value
    }
    /// Bitmiş indirmenin özet penceresi (madde 124).
    var fileChecksumRequest: FileChecksumRequest?
    /// Bağlantıların alanı (madde 102, `operations/about`): ad → son okuma; `space` nil: arka uç bildirmiyor.
    var remoteSpaces: [String: RemoteSpaceReading] = [:]
    /// Arşiv uygulamasını bulan Launch Services aramaları (madde 70; testler sahtesini verir).
    @ObservationIgnored var archiveLookup: any ArchiveAppLookup = WorkspaceArchiveLookup() { didSet { archiveAppCache = [:] } }
    /// Arşivleri verilen uygulamayla açar (testler uygulama açmadan kaydeder; gerçek açma yalnızca uygulama paketinde).
    @ObservationIgnored var openWithApplication: @MainActor ([URL], URL, Bool) async throws -> Void = WorkspaceArchiveHandoff.open
    /// Arhivar'ın "Buraya Çıkar" hizmeti (testler kaydeder; gerçek çağrı yalnızca uygulama paketinde). - Returns: hizmet aldı.
    @ObservationIgnored var performArchiveService: @MainActor ([URL], ArchiveApp) -> Bool = WorkspaceArchiveHandoff.extractHere
    /// Madde 76: kurulu Arhivar penceresiz Buraya Çıkar'ı destekliyor mu (Info.plist; testler verir, gerçek okuma yalnızca
    /// uygulama paketinde).
    @ObservationIgnored var arhivarExtractsInBackground: @MainActor (ArchiveApp) async -> Bool = WorkspaceArchiveHandoff.supportsBackgroundExtract
    /// Madde 76: penceresiz Buraya Çıkar isteğini Arhivar'a gönderir (dosyalar, uygulama, istek kimliği; testler kaydeder,
    /// gerçek gönderme yalnızca uygulama paketinde). Hata: Arhivar isteği almadı.
    @ObservationIgnored var sendArhivarExtractRequest: @MainActor ([URL], ArchiveApp, String) async throws -> Void
        = WorkspaceArchiveHandoff.extractInBackground
    /// "Arhivar var olan öğelerin yerine yazar" ayarı (Arhivar'ın kendi tercihi, bulunan uygulamanın paket kimliğinin
    /// alanından; testler verir).
    @ObservationIgnored var arhivarReplacesExisting: (String) -> Bool = { WorkspaceArchiveLookup.arhivarReplacesExisting(bundleIdentifier: $0) }
    /// Uzantıya göre çözülen arşiv uygulaması, kısa bir süre için (menüler her satırda kurulur).
    @ObservationIgnored var archiveAppCache: [String: (resolvedAt: Date, app: ArchiveApp?)] = [:]
    /// İndirme bitince süren arşiv çıkarmaları (testler bekler).
    @ObservationIgnored var autoExtractTasks: [TransferID: Task<Void, Never>] = [:]
    /// Hızlı Bakış'ın indirdiği en büyük dosya (testler küçültür).
    @ObservationIgnored var quickLookLimit: Int64 = 100 << 20
    /// Hızlı Bakış'ın indirmesi yerine (madde 89: pencere testleri rclone olmadan önbelleğe geçici bir dosya yazar); nil:
    /// rclone indirir.
    @ObservationIgnored var quickLookFetch: (@MainActor (RemoteEntry, URL) async throws -> Void)?
    /// Finder dışındaki uygulamaya sürüklenen dosyanın indirmesi yerine (madde 457; testler); nil: rclone indirir.
    @ObservationIgnored var promiseFetch: (@MainActor (RemoteEntry, URL) async throws -> Void)?
    /// Kum havuzu için yeniden başlatılan motor durduktan sonra, yeniden başlamadan önce çağrılır (madde 507: testler aria2'nin
    /// oturumunu siler, kaydedilemeyen oturumu taklit eder); nil: hiçbir şey.
    @ObservationIgnored var engineStoppedForSandboxRestart: (@MainActor (EngineKind) -> Void)?
    /// Finder dışındaki uygulamanın sözü en çok bu kadar bekler (testler kısaltır) ve işin durumu bu aralıkla okunur.
    @ObservationIgnored var filePromiseTimeout: Duration = FilePromiseDelivery.timeout
    @ObservationIgnored var filePromisePoll: Duration = .milliseconds(250)
    /// Tarayıcıdaki sunucu işi (madde 534) bu kadar sürünce ilerleme kartında görünür (kısa işlerde kart yanıp sönmez) ve
    /// bu kadar sürünce bitişi macOS bildirimiyle de haber verilir (kısa işte pencerenin balonu yeter); testler değiştirir.
    @ObservationIgnored var browserActivityDelay: Duration = .milliseconds(400)
    @ObservationIgnored var browserActivityNotifyAfter: Duration = .seconds(3)
    /// Başka bir uygulamanın beklediği sözlerin geçici aktarımları (madde 457): ilerlemelerini `fetchForPromise` okur,
    /// yenileme bitişlerini işlemez (karantina, bildirim, geçmiş yok) ve kaydedilmezler.
    @ObservationIgnored var filePromiseTransfers: Set<TransferID> = []
    /// Aktarım listesinde Hızlı Bakış'ta gösterilen öğe (madde 66; panel kapanınca nil) ve panelde ok tuşlarıyla
    /// adımlanan öğeler. Gösterilen öğe her zaman `transferPreviewItems`'tadır; öğeler bir sonraki açılışa kadar kalır.
    var transferPreviewURL: URL?
    var transferPreviewItems: [URL] = []
    /// Panoya metin yazar (testler kullanıcının panosuna dokunmadan değiştirir).
    @ObservationIgnored var copyText: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Panodaki metin (Bağlantı Ekle sayfasını önceden doldurmak için; testler kullanıcının panosunu okumadan değiştirir).
    @ObservationIgnored var pasteboardText: () -> String = { NSPasteboard.general.string(forType: .string) ?? "" }
    /// Yerel ağda Bonjour ile bulunan sunucular (kenar çubuğunda "Bu ağda").
    private(set) var nearbyServers: [NearbyServer] = []
    /// Tarama `nearbyQuietInterval` boyunca sunucu bulamadı: kenar çubuğu "bulunamadı" der (tarama sürer).
    private(set) var nearbySearchIsQuiet = false
    @ObservationIgnored private var bonjour: BonjourBrowser?
    @ObservationIgnored private var nearbyQuietTask: Task<Void, Never>?
    /// "Aranıyor…" ne kadar gösterilir; ardından sunucu yoksa "Sunucu bulunamadı" (testler kısaltır).
    static var nearbyQuietInterval: Duration = .seconds(6)
    /// Bonjour adresini çözer (testler yerel ağa çıkmadan değiştirir).
    @ObservationIgnored var resolveNearby: (NearbyServer) async throws -> ResolvedServer = { try await BonjourResolver.resolve($0) }
    /// Tarayıcıdaki klasörü listeler (testler sırası karışan listelemeleri taklit eder).
    @ObservationIgnored var listFolder: (RcloneClient, RemoteConnection, String) async throws -> [RemoteEntry] = { client, remote, path in
        try await client.list(remote, path: path)
    }
    @ObservationIgnored private var sessionUse: [String: Date] = [:]
    /// Bağlantısı kesilen ama aktarımları sürsün denen bağlantılar: aktarımlar bitince rclone'un önbelleğinden bırakılır.
    @ObservationIgnored private(set) var pendingDisconnects: Set<String> = []
    /// Tarayıcıda oturum açılan yeni bağlantıların başlangıç klasörü (kurulum bitince kaydedilir).
    @ObservationIgnored private var pendingStartFolders: [String: String] = [:]
    /// Vazgeçilen kurulumların süren temizliği (bağlantı adına göre). Aynı adla yeni kurulum ya da yeniden oturum açma
    /// bunu bekler: yoksa yarım yazılmış bölümü başlangıç hâli sanıp sonra geri yazabilirdi.
    @ObservationIgnored private var setupCleanups: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var configWatcher: FileChangeWatcher?
    @ObservationIgnored private var offersConfigEncryption = false
    @ObservationIgnored private var pendingEncryptionNotice: URL?

    // MARK: Düzenleme oturumları (madde 28)
    /// Sunucudaki dosyaların düzenleme oturumları (kenar çubuğunda "Düzenlenen dosyalar").
    var editingSessions: [EditingSession] = []
    @ObservationIgnored var editingWatchers: [UUID: FileChangeWatcher] = [:]
    /// Yükleme sürerken yeniden kaydedilen oturumlar: yükleme bitince yeniden denetlenir.
    @ObservationIgnored var editingRecheck: Set<UUID> = []
    /// Kopyayı düzenleyicide açar; ikinci değer seçilen uygulama (nil: varsayılan düzenleyici). Testler uygulama açmaz.
    @ObservationIgnored var openInEditor: (URL, URL?) -> Void = { EditorApps.open($0, with: $1) }
    /// Öğeyi Çöp Sepeti'ne taşır ve düştüğü yolu verir (madde 454, Geri Koy; nil: bilinmiyor). Testler kullanıcının Çöp
    /// Sepeti'ne dokunmadan değiştirir: bunu ya da `moveToTrash`'i (o zaman yol bilinmez, Geri Koy sunulmaz).
    @ObservationIgnored var trashItem: (URL) throws -> URL? = { url in
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        return landed as URL?
    }
    /// Öğeyi Çöp Sepeti'ne taşır: `trashItem` üzerinden (aynı ve tek seçenek; atanınca `trashItem`'ın yerine geçer).
    var moveToTrash: (URL) throws -> Void {
        get {
            let trash = trashItem
            return { _ = try trash($0) }
        }
        set { trashItem = { try newValue($0); return nil } }
    }
    /// `~/.Trash`'in ev klasörü (madde 448; testler kullanıcının Çöp Sepeti'ne bakmasın diye geçici bir klasör verir).
    @ObservationIgnored var trashHome = FileManager.default.homeDirectoryForCurrentUser
    /// Bu yenilemede "veri yok" hatası veren, verisi Çöp Sepeti'nde olabilecek torrentler (madde 448): hata bildirimi
    /// `checkTrashedTorrentData` bakana kadar bekler.
    @ObservationIgnored var trashChecks: Set<TransferID> = []

    // MARK: Finder'daki birimler (madde 44, 45)
    /// Finder'da bağlı (ya da bağlanan, kaldırılan, bağlanamayan) bağlantılar.
    var volumes: [FinderVolume] = []
    /// Her birimin `rclone nfsmount` süreci (bağlantı adına göre).
    @ObservationIgnored var mountServices: [String: RcloneMount] = [:]
    /// Yükleme hatası bildirilmiş dosyalar (birime göre); kuyruktan çıkınca unutulur.
    @ObservationIgnored var notifiedUploadFailures: [String: Set<String>] = [:]
    /// rcd'ye verilen parola komutu; birimler de aynısını kullanır (komut satırında parola yok).
    @ObservationIgnored var rclonePasswordCommand: String?
    /// Testler birimleri Finder'dan gizler (`-o nobrowse`): Finder test birimlerine dokunmaz.
    @ObservationIgnored var mountsVisibleInFinder = true
    /// Testler önbellekten yüklemenin yazma gecikmesini değiştirir; nil `MountOptions.defaultWriteBackSeconds` (10 sn).
    @ObservationIgnored var mountWriteBackSeconds: Int?
    /// Birim bildirimleri (başlık, metin) gönderilmeden önce buraya da verilir: testler hangi bildirimin çıktığını görür.
    @ObservationIgnored var volumeNotificationObserver: ((_ title: String, _ body: String) -> Void)?
    /// Çıkarken yüklenmeyi bekleyen dosyalar ve son yükleme hatası (bekleme penceresinde gösterilir).
    var quitPendingUploads = 0
    var quitUploadProblem: String?
    /// Oturum açınca başlatma (`SMAppService.mainApp`; testler sahtesini verir) ve gerçek durumu.
    @ObservationIgnored var loginItem: any LoginItemControl = MainAppLoginItem()
    /// Varsayılan uygulama çağrıları (madde 63); testler sahtesini verir.
    @ObservationIgnored var defaultApp: any DefaultAppControl = WorkspaceDefaultApp()
    var loginItemStatus: SMAppService.Status = .notRegistered
    /// Kaydet, Aç ve klasör seçme panelleri (madde 84, 118; testler sahtesini verir).
    @ObservationIgnored var filePanels = FilePanels.system
    /// Ayar dosyasının içe aktarma önizlemesi (madde 84) ve gösterilen tanılama raporu (madde 118).
    var settingsImport: SettingsImportPreview?
    var diagnosticReport: DiagnosticReport?

    // MARK: Motor kum havuzu (madde 1)
    /// Kişisel verileri korunan ev klasörü (testler sahte bir ev klasörü verebilir).
    @ObservationIgnored var sandboxHome = FileManager.default.homeDirectoryForCurrentUser
    /// Kişisel veri taramasının klasör okuyucusu (madde 442; testler okunan klasörleri kaydeder ya da taramayı yavaşlatır).
    @ObservationIgnored var personalDataLister: @Sendable (String) -> [String]? = { DirectoryEntries.names(atPath: $0) }
    /// `sandbox-exec` (testler bulunmayan bir yol vererek kum havuzunun başlatılamadığı durumu dener).
    @ObservationIgnored var sandboxLauncher = EngineSandbox.launcher
    /// Çalışan motorların kum havuzları (yalnızca kum havuzunda çalışanlar).
    @ObservationIgnored var activeSandboxes: [EngineKind: EngineSandbox] = [:]
    /// Madde 530: kum havuzunun gerçek yollara yazma yanıtları (`missingGrants`), yanıtı veren kum havuzuyla. Kurallar
    /// kum havuzu başına sabittir; yollar her yenilemede yeniden çözülür, yalnızca kuralların yanıtı saklanır. Başka bir
    /// kum havuzu (motor yeniden başladı) yanıtları siler.
    @ObservationIgnored var sandboxWriteVerdicts: [EngineKind: (sandbox: EngineSandbox, allowed: [String: Bool])] = [:]
    /// Madde 520 (e): kaydının klasörü olmayan indirmelerde motorun bildirdiği klasöre o kum havuzunun yanıtı
    /// (`sandboxMayWrite(reportedFolder:)`; bildirilen yazım başına bir kez).
    @ObservationIgnored var reportedFolderVerdicts: [EngineKind: (sandbox: EngineSandbox, allowed: [String: Bool])] = [:]
    /// Madde 520 (e): bildirdiği yol klasörünün dışında olduğu için yolsuz eşlenen aktarımlar (App Log'a bir kez yazılır).
    @ObservationIgnored var refusedReportedPaths: Set<TransferID> = []
    /// Bu oturumda istenen, kum havuzunun henüz kapsamadığı indirme klasörleri.
    @ObservationIgnored var pendingFolderGrants: [EngineKind: Set<String>] = [:]
    /// Son denenen eksik izinler (kapsanamayan bir yol motoru durmadan yeniden başlatmasın).
    @ObservationIgnored var sandboxGrantAttempts: [EngineKind: String] = [:]
    /// Madde 520: kullanıcının izin verdiği, korunan yerlerdeki klasörler (nil: dosyadan henüz okunmadı) ve bu oturumda
    /// sorulanlar (yanıt bekleyen ya da reddedilen; yeniden sorulmaz).
    @ObservationIgnored var loadedApprovedFolders: [String]?
    @ObservationIgnored var askedProtectedFolders: Set<String> = []
    /// Klasörün korunan bir yerde olup olmadığı (`EngineSandbox.isProtectedPlace`; yola göre, bir kez hesaplanır).
    @ObservationIgnored var protectedPlaces: [String: Bool] = [:]
    /// Madde 520 (d): rclone yapılandırmasının adını verdiği okunacak öğeler için kullanıcının yanıtları (nil: dosyadan henüz
    /// okunmadı), bu oturumda sorulanlar ve öğenin kişisel veri tutan bir yerde olup olmadığı (gerçek yola göre, bir kez).
    @ObservationIgnored var loadedReadAnswers: ReadAnswers?
    @ObservationIgnored var askedReadItems: Set<String> = []
    @ObservationIgnored var personalDataPlaces: [String: Bool] = [:]
    /// Destek klasörünün ve uygulamanın motorlara kendi verdiği klasörlerin gerçek yolları (`ownGrantRoots`; nil: çözülmedi).
    @ObservationIgnored var resolvedOwnGrantRoots: (granted: [String], support: String)?
    /// Kum havuzu için yeniden başlatılan motorlar.
    @ObservationIgnored var sandboxRestarts: Set<EngineKind> = []
    /// rclone yapılandırmasının adını verdiği yerel yollar (`RcloneConfigPaths`).
    @ObservationIgnored var rcloneConfigPaths: RcloneConfigPaths?
    /// Parola komutunun okuduğu anahtar zinciri dosyaları.
    @ObservationIgnored var rcloneKeychainFiles: [URL] = []
    /// Kum havuzunda başlatılamayan motorlar ve nedenleri (tek bir uyarıda gösterilir).
    @ObservationIgnored var sandboxFailures: [EngineKind: String] = [:]

    // MARK: Sayfalar ve bildirimler
    var addLinksRequest: AddLinksRequest?
    /// Açılış bitmeden Hizmetler menüsünden ya da tarayıcı eklentisinden gelen bağlantılar (madde 8): açılışın sonunda tek bir
    /// Bağlantı Ekle sayfasında gösterilir (art arda gelenler birleşir).
    @ObservationIgnored var pendingIncomingLinks: IncomingLinks.Batch?
    /// "Descarcator ile Yükle" sayfası (madde 97): Finder hizmetinin ya da hedefi belirsiz bir kestirmenin öğeleri.
    var uploadTargetRequest: UploadTargetRequest?
    /// Açılış bitmeden Finder hizmetinden gelen yüklenecek öğeler (madde 97): açılışın sonunda sayfada gösterilir.
    @ObservationIgnored var pendingUploadItems: [URL] = []
    /// Ayarlar › Genel'deki tarayıcı eklentisi klasörünün son durumu (madde 8).
    var browserExtensionState: BrowserExtensionState?
    /// Paketteki eklenti (`Contents/Resources/BrowserExtension/Chromium`); testler geçici bir kopya verir.
    @ObservationIgnored var bundledBrowserExtension: URL? =
        Bundle.main.resourceURL?.appendingPathComponent(BrowserExtension.resourcePath, isDirectory: true)
    /// Firefox eklentisinin klasörünün son durumu ve paketteki yeri (`Contents/Resources/BrowserExtension/Firefox`).
    var firefoxExtensionState: BrowserExtensionState?
    @ObservationIgnored var bundledFirefoxExtension: URL? =
        Bundle.main.resourceURL?.appendingPathComponent(BrowserExtension.firefoxResourcePath, isDirectory: true)
    /// Torrent ekleme penceresi (madde 23): sıradaki .torrent dosyaları ve magnet bağlantıları.
    var addTorrentRequest: AddTorrentRequest?
    /// Yeni etiket penceresi (madde 21).
    var labelPrompt: LabelPrompt?
    /// İzleme klasörü (madde 19): FSEvents akışı, dosyaların durumu ve hâlâ yazılan dosyalar için yeniden tarama.
    @ObservationIgnored var watchFolderStream: TorrentWatchFolder?
    @ObservationIgnored var watchTracker = WatchFolderTracker()
    @ObservationIgnored var watchRescan: Task<Void, Never>?
    /// İzleme klasörü ana iş parçacığında okunmaz (madde 443): akışın kurulması, süren tarama, bittiğinde bir tarama
    /// daha gerekip gerekmediği ve durdurulunca eskiyen işleri ayırt eden sayaç.
    @ObservationIgnored var watchStart: Task<Void, Never>?
    @ObservationIgnored var watchScan: Task<Void, Never>?
    @ObservationIgnored var watchScanAgain = false
    @ObservationIgnored var watchGeneration = 0
    /// Klasörün taranması (testler ana iş parçacığında çalışmadığını denetler).
    @ObservationIgnored var watchFolderScan: @Sendable (URL) -> [WatchedTorrentFile] = { TorrentWatchScan.candidates(in: $0) }
    /// Seçilen izleme klasörü yok ya da izlenemiyor (Ayarlar söyler).
    var watchFolderUnavailable = false
    /// İzleme klasöründen eklenmeyi bekleyen işler (testler bekler).
    @ObservationIgnored var watchAdds: [Task<Void, Never>] = []
    /// Gönderilen bildirimler (testler; ses hiçbir zaman uygulamadan çalınmaz, bildirimin sesidir).
    @ObservationIgnored var notificationSink: ((AppNotification) -> Void)?
    /// Bildirimin Bildirim Merkezi'ne verilişi (madde 152). nil: gerçek pakette `deliverToNotificationCenter`, başka
    /// süreçlerde hiçbiri; testler kendi gönderimlerini verir (gerçek bildirim gönderilmez).
    @ObservationIgnored var notificationDelivery: (@MainActor (AppNotification) async -> NotificationDelivery)?
    /// Henüz yanıtı gelmemiş gönderimler (çıkış bekler).
    @ObservationIgnored var notificationDeliveries: [UUID: Task<Void, Never>] = [:]
    /// Bildirim izninin son okunan durumu (madde 450); nil: okunmadı (testler, `swift run`).
    var notificationAuthorization: NotificationAuthorization?
    /// Bu oturumda bir bildirim için izin istendi ve verilmedi.
    var notificationAskRefused = false
    /// Bildirim izni bandına "Sonra" denildi (yalnızca bu oturum).
    var notificationBannerDismissed = false
    /// Bildirim izninin okuyucusu: ana aktörün dışında çağrılır; testler sahtesini verir.
    @ObservationIgnored var notificationAuthorizationReader: @Sendable () async -> NotificationAuthorization? = {
        await NotificationAuthorization.readFromSystem()
    }
    @ObservationIgnored var notificationReadGeneration = 0
    /// Uygulama paketi (Uygulamalar klasöründe mi; "Finder'da Göster" onu seçer). Testler sahte bir yol verir.
    @ObservationIgnored var appBundleURL = Bundle.main.bundleURL
    /// Biten indirmelerin süren karantina işaretlemesi: bildirimdeki Aç (madde 68) önce bunu bekler.
    @ObservationIgnored var quarantineTasks: [TransferID: Task<Void, Never>] = [:]
    /// Bitince yapılan doğrulamalar (madde 24; testler bekler).
    @ObservationIgnored var verificationTasks: [TransferID: Task<Void, Never>] = [:]
    /// Madde 114: Çöp Sepeti'ne taşınacak klasör yüklemelerinin başlarken alınan ağaç izleri (bellekte; uygulama yeniden
    /// açılınca iz yoktur ve klasör yerinde kalır).
    @ObservationIgnored var uploadTreeSnapshots: [TransferID: Task<UploadTreeSnapshot, Never>] = [:]
    /// aria2'nin listelemediği bitmemiş kayıtların dosya denetimleri (madde 59; `checkUnlistedAria2Download`).
    @ObservationIgnored var leftoverChecks: [TransferID: Task<Void, Never>] = [:]
    /// Adları şu an hedef klasörde denetlenen torrentler (aynı torrent iki kez denetlenmesin).
    @ObservationIgnored var nameChecksInFlight: Set<TransferID> = []
    /// Ad denetiminden sonra başlatılan torrentlerin başlama denetimleri (madde 146; `confirmTorrentStart`).
    @ObservationIgnored var startConfirmations: [TransferID: Task<Void, Never>] = [:]
    /// Testler: başlama denetiminin her bakışından sonra çağrılır; ikinci değer torrentin çalışır (denetleniyor, sırada ya da
    /// çalışıyor) görülüp görülmediğidir (madde 146).
    @ObservationIgnored var startLookObserver: ((TransferID, Bool) -> Void)?
    /// Verisi taşınan torrentler ("Verileri Taşı…", madde 15): taşıma bitene kadar yeniden taşınamaz.
    var movingTransfers: Set<TransferID> = []
    /// Madde 523: hedef klasörünün yerinde başka bir disk takılı olduğu söylenen torrentler (bir kez söylenir).
    @ObservationIgnored var toldOtherFinalDisk: Set<TransferID> = []
    /// Madde 111: verisi taşınıp duraklatılmış yeniden eklenen bağlantı indirmeleri: aria2 kendi baytını bildirene kadar
    /// (sürülünce) kayıttaki diskteki bayt gösterilir.
    @ObservationIgnored var pausedBytesOnDisk: Set<TransferID> = []
    /// Torrent oluşturma penceresi (madde 5).
    var createTorrentRequest: CreateTorrentRequest?
    /// Süren oluşturma (pencerenin İptal düğmesi durdurur).
    @ObservationIgnored var createTorrentTask: Task<Void, Never>?
    var newConnectionRequest: NewConnectionRequest?
    /// Gösterilen uyarı (madde 479): uyarılar sırayla gösterilir. Bir uyarı gösterilirken verilen yenisi sıranın sonuna
    /// eklenir, öncekinin yerine geçmez (iCloud sorusu gibi düğmeli bir soru kaybolup aktarımını duraklatılmış bırakmaz);
    /// sıradakinin tam aynısı eklenmez (`AlertItem.isDuplicate`). `nil` gösterileni kapatır, sıradaki gösterilir. Gösterilen
    /// her uyarı uygulama günlüğüne bir kez yazılır (`logAlert`).
    var alert: AlertItem? {
        get { alertQueue.first }
        set {
            guard let newValue else {
                guard !alertQueue.isEmpty else { return }
                alertQueue.removeFirst()
                if let next = alertQueue.first { logAlert(next) }
                return
            }
            guard !alertQueue.contains(where: { $0.isDuplicate(of: newValue) }) else { return }
            alertQueue.append(newValue)
            if alertQueue.count == 1 { logAlert(newValue) }
        }
    }
    /// Gösterilen uyarı (ilki) ve sırasını bekleyenler.
    private(set) var alertQueue: [AlertItem] = []
    var toast: Toast?
    /// Testler: gösterilen her bildirim balonu (balon 3 sn sonra kalkar; uzun bir beklemeden sonra okunamaz, madde 157).
    @ObservationIgnored var toastObserver: ((Toast) -> Void)?
    /// Testler: ana pencerede son gösterilen balonların iletileri, en yenisi sonda (en çok `shownToastLimit`). Balon 3 sn
    /// sonra kalkar ya da yenisiyle değişir; yük altında bir beklemeden sonra okunan `toast` onu kaçırır (madde 495).
    /// Görünüm bunu okumaz; uygulamanın davranışı değişmez.
    @ObservationIgnored var shownToasts: [String] = []
    static let shownToastLimit = 20
    /// Kestirmenin yalnızca içeriğiyle verdiği dosyaların, kullanıcının yanıtını bekleyen geçici klasörleri (madde 490) ve
    /// silinmeyi bekleyen bir kopya olup olmadığı (`sweepShortcutFiles`).
    @ObservationIgnored var pendingShortcutFolders: Set<String> = []
    @ObservationIgnored var shortcutFilesPresent = false
    var isDropTargeted = false
    var restartNoticeVisible = false

    /// Açılış (motorlar, kayıtlar) tek bir yapılandırılmamış görevde yürür: çağıranın iptali onu kesmez.
    @ObservationIgnored private var launchTask: Task<Void, Never>?
    /// Açılışın motor kısmı bitti (motorlar başladı ya da başlayamadı, bekleyen açılışlar işlendi); kestirmeler (madde 6) bunu
    /// bekler.
    @ObservationIgnored private(set) var launchFinished = false
    /// Açılışta üç motor başlatıldı (kum havuzu hataları ondan sonra tek tek gösterilir).
    @ObservationIgnored private var launchedEngines = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Yenileme döngüsünün iki yenileme arasındaki beklemesi (`refreshNow` erken bitirir).
    @ObservationIgnored private var refreshWait: Task<Void, Never>?
    /// Süren yenilemeden sonra beklemeden bir yenileme daha (madde 459: pencere o sürerken göründü).
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var pendingOpens: [URL] = []
    @ObservationIgnored private var openWindow: (() -> Void)?
    // MARK: Uyku engeli ve güç (Copiator'dan uyarlandı)
    /// Engel (`caffeinate -i`, isteğe bağlı `-d` karşılığı); testler sahtesini verir.
    @ObservationIgnored var sleepGuard: any SleepGuarding = SleepGuard(reason: AppModel.sleepReason)
    /// Engelin ne zaman alınıp bırakılacağı ve duyurulacağı (bekleme süreleri `SleepHoldMachine`'de).
    @ObservationIgnored var sleepHold = SleepHoldMachine()
    /// Tutulan engelin sistemde doğrulanan durumu; nil: engel yok (durum çubuğu ve menü çubuğu rozeti).
    var sleepStatus: SleepGuard.Status?
    /// Engel tutulurken istenen ekran engeli (ayar değişince engel yenilenir).
    @ObservationIgnored var sleepKeepsDisplay = false
    /// Engel tutulurken güç önerileri ve son okunan güç durumu.
    var powerAdvice: [PowerAdvice] = []
    var powerSnapshot: PowerSnapshot?
    /// Güç durumu (testler sahte durum verir).
    @ObservationIgnored var powerProvider: () -> PowerSnapshot = PowerSnapshot.current
    /// Engel tutulurken güç durumunun okunma aralığı (yalnızca engel tutulurken okunur).
    @ObservationIgnored var powerCheckInterval: Duration = .seconds(60)
    @ObservationIgnored var lastPowerCheck: ContinuousClock.Instant?
    // MARK: Pil kritik seviyede (madde 445, Copiator 1.1.0'dan)
    /// Pil kritik seviyede ve Mac pille çalışıyor: sıradan yeni aktarım ve zamanlanmış eşitleme başlamaz (`AppModel+Battery`).
    var batteryHold = false
    /// Pil yüzünden duraklatılan aktarımlar; güç gelince yalnızca bunlar sürer (kullanıcının arada sürdürdükleri çıkar).
    /// Kayıtlarla birlikte saklanır (madde 476, `TransferRecord.pausedForBattery`).
    @ObservationIgnored var pausedForBattery: Set<TransferID> = [] {
        didSet { if pausedForBattery != oldValue { recordsDirty = true } }
    }
    /// Uyku engeli tutulmazken güç durumunun son okunduğu an (engel tutulurken `refreshPower` okur).
    @ObservationIgnored var lastBatteryCheck: ContinuousClock.Instant?
    /// Sıradaki duraklatma ya da sürdürme (birbirinin ardından çalışır; testler bekler).
    @ObservationIgnored var batteryTask: Task<Void, Never>?
    /// Testler motor çağrıları yerine bunu verir: `true` duraklatma, `false` sürdürme.
    @ObservationIgnored var batteryEngineAction: ((Bool, Set<TransferID>) async -> Void)?
    // MARK: Kuyruğu beklet, sonra duraklat, aktarım başına hız sınırı (madde 105, 106, 112)
    /// Kuyruk bekletilirken sıradan çıkıp başlamasın diye duraklatılan aria2 ve Transmission aktarımları; kuyruk sürünce
    /// yalnızca bunlar sürer. Kayıtlarla saklanır (`TransferRecord.pausedForQueueHold`).
    @ObservationIgnored var pausedForQueueHold: Set<TransferID> = [] {
        didSet { if pausedForQueueHold != oldValue { recordsDirty = true } }
    }
    /// Kuyruk bekletilirken elle sürdürülenler (Sürdür, Hemen Sürdür, Tümünü Sürdür): yeniden duraklatılmaz.
    @ObservationIgnored var queueHoldExempt: Set<TransferID> = []
    /// Bekletmenin ve zamanlanmış duraklatmanın sıradaki motor işi (birbirinin ardından çalışır; testler bekler).
    @ObservationIgnored var queueTask: Task<Void, Never>?
    /// Testler motor çağrıları yerine bunu verir: `true` duraklatma, `false` sürdürme.
    @ObservationIgnored var queueEngineAction: ((Bool, Set<TransferID>) async -> Void)?
    /// Zamanlanmış duraklatma (madde 106); nil: yok. Madde 499: ayarlarla saklanır, çıkıştan sonra da sürer
    /// (`restoreScheduledPause`).
    var scheduledPause: ScheduledPause? {
        didSet { if scheduledPause != oldValue { settings.storedScheduledPause = scheduledPause } }
    }
    /// Zamanlanmış sürdürme (madde 517); nil: yok. Zamanlanmış duraklatma gibi ayarlarla saklanır.
    var scheduledResume: ScheduledPause? {
        didSet { if scheduledResume != oldValue { settings.storedScheduledResume = scheduledResume } }
    }
    /// "Sonra Duraklat…" ve "Sonra Sürdür…" penceresi.
    var pauseLaterRequest: PauseLaterRequest?
    /// "Hız Sınırı…" penceresi (madde 112).
    var itemLimitRequest: ItemLimitRequest?
    /// Testler aria2 yerine bunu verir: indirmenin GID'i ve `aria2.changeOption` seçenekleri.
    @ObservationIgnored var aria2ItemOptions: ((String, [String: String]) async throws -> Void)?
    /// Bekleme ve güç denetimi saatleri (testler saati ilerletir).
    @ObservationIgnored var sleepClock: () -> ContinuousClock.Instant = { ContinuousClock.now }
    @ObservationIgnored var onActivityChange: (() -> Void)?
    // MARK: Hedef disk (madde 67)
    /// Birimlerin bağlama tablosu, UUID'leri ve boş alanı (testler sahte birimler verir).
    @ObservationIgnored var diskProbe: any DiskProbing = SystemDiskProbe()
    /// Bu yenilemenin bağlama tablosu ve okunan boş alanlar.
    @ObservationIgnored var diskMounts: [MountEntry] = []
    @ObservationIgnored var diskCapacities: [String: DiskCapacity?] = [:]
    /// Madde 530: bu bağlama tablosunun noktaları (`kernelPath` → o noktadaki ilk bağlama) ve klasörlerin bağlamaları
    /// (klasör → `DiskVolumes.mount(containing:)`). İkisi de yalnızca `diskMounts`'tan çıkar; `diskMounts`'u yazan tek yer
    /// olan `refreshDiskMounts` onları her seferinde yeniden kurar.
    @ObservationIgnored var diskMountPoints: [String: MountEntry] = [:]
    @ObservationIgnored var diskFolderMounts: [String: MountEntry?] = [:]
    /// "Çıkarılmak üzere" bildirilen diskler (`willUnmount`) ve bildirim anı.
    @ObservationIgnored var ejectingVolumes: [String: Date] = [:]
    /// Birimin son sürdüğü an (aç kapa döngüsünde bildirim yinelenmez).
    @ObservationIgnored var diskResumedAt: [String: Date] = [:]
    /// Aktarımların yer beklemesinden son sürdüğü an (madde 137): kısa süre içinde yine "yer yok" hata verir, beklemez.
    @ObservationIgnored var spaceResumedAt: [TransferID: Date] = [:]
    /// Bu yenilemede beklemeye geçen aktarımlar (bildirim yenilemenin sonunda, birim başına tek).
    @ObservationIgnored var enteredDiskWaits: [TransferID] = []
    @ObservationIgnored var startupDiskNameCache: String?
    // MARK: Bitince diski çıkar ve Mac'i uyut (madde 80, 101; `AppModel+WhenDone`)
    /// "Bitince diski çıkar" tetikleri (seçilen birimin küçük harfli UUID'si → tetik).
    @ObservationIgnored var ejectTriggers: [String: WhenDoneTrigger] = [:]
    /// Çıkarılmakta olan diskler (bütün diskin BSD adı): aynı disk iki kez çıkarılmaz.
    @ObservationIgnored var ejectsInFlight: Set<String> = []
    /// Madde 493: Arhivar'a verilen "Buraya Çıkar"lar (diski tutar) ve Arhivar'ın açık dosyaları (sınamalar sahtesini verir).
    @ObservationIgnored var arhivarExtractions: [ArhivarExtraction] = []
    @ObservationIgnored var arhivarOpenFiles: @Sendable () -> [String] = { AppModel.arhivarOpenFiles() }
    /// Madde 76: Arhivar'a penceresiz verilen ve sonucu beklenen istekler (istek kimliği → istek).
    @ObservationIgnored var pendingArhivarRequests: [String: PendingArhivarRequest] = [:]
    /// Madde 76: Arhivar'ın sonuç bildirimini dinleyen gözlemci (yalnızca gerçek pakette kurulur).
    @ObservationIgnored var arhivarResultObserver: NSObjectProtocol?
    /// Madde 493: bağlama tablosu her değiştiğinde artar; Ayarlar'daki disk listesi açıkken yenilenir.
    var diskListRevision = 0
    /// Son çıkarma (testler bekler).
    @ObservationIgnored var ejectTask: Task<Void, Never>?
    /// Diski çıkarır; hata iletisi, başarıda nil. Uygulamada `NSWorkspace.unmountAndEjectDevice`; testler sahtesini verir
    /// (gerçek bir disk hiç çıkarılmaz).
    @ObservationIgnored var diskEjector: @Sendable (URL) async -> String? = { await AppModel.unmountAndEject($0) }
    /// Tek seferlik "aktarımlar bitince" seçimi (madde 101 ve 516: uyut, kapat ya da çık; kaydedilmez, işlem yapılınca ya
    /// da vazgeçilince kapanır). Aşağıdaki geri sayım ve tetik üç işlemde de aynıdır.
    var whenDoneAction: WhenDoneAction? {
        didSet { if whenDoneAction != oldValue { sleepChoiceChanged() } }
    }
    /// "Aktarımlar bitince Mac'i uyut" seçili mi.
    var sleepWhenDone: Bool {
        get { whenDoneAction == .sleep }
        set {
            if newValue {
                whenDoneAction = .sleep
            } else if whenDoneAction == .sleep {
                whenDoneAction = nil
            }
        }
    }
    /// Uyutmaya kalan saniye (aktarımlar bitince başlayan geri sayım sürerken).
    var sleepCountdown: Int?
    @ObservationIgnored var sleepCountdownSeconds = 60
    @ObservationIgnored var sleepTick: Duration = .seconds(1)
    @ObservationIgnored var sleepTrigger = WhenDoneTrigger()
    @ObservationIgnored var sleepTask: Task<Void, Never>?
    /// Mac'i uyutur (`pmset sleepnow`); testler sahtesini verir: bu Mac hiç uyutulmaz.
    @ObservationIgnored var macSleeper: @Sendable () async -> Bool = { await MacSleep.sleepNow() }
    /// Mac'i kapatır (madde 516); testler sahtesini verir: bu Mac hiç kapatılmaz.
    @ObservationIgnored var macShutDown: @Sendable () async -> Bool = { await MacShutDown.shutDownNow() }
    /// Uygulamadan çıkar (madde 516; olağan çıkış yolu: motorlar düzgünce kapanır); testler sahtesini verir.
    @ObservationIgnored var appQuitter: @MainActor () -> Void = { NSApp?.terminate(nil) }
    /// Uygulama önde mi (geri sayım bildirimi pencere önde değilken gönderilir); testler değiştirir.
    @ObservationIgnored var isAppActive: () -> Bool = { NSApp?.isActive == true }
    @ObservationIgnored var volumeObservers: [NSObjectProtocol] = []
    /// Madde 73: DiskArbitration ayırma onayı (yalnızca gerçek pakette).
    @ObservationIgnored var unmountApproval: UnmountApproval?
    @ObservationIgnored private(set) var isTerminating = false
    /// Süren bir yenileme var (aynı anda tek yenileme; çıkıştaki son aria2 okuması da bunu tutar, madde 59).
    @ObservationIgnored var refreshInFlight = false
    /// Başlayan yenilemelerin sayısı: her yenileme kendi sırasını bilir (madde 529).
    @ObservationIgnored var startedRefreshes = 0
    /// Madde 529: sırası bu sayıyı geçmeyen yenilemelerin okudukları yazılmaz. Zamanlamanın beklemesi süreyi aşınca sonraki
    /// işlem süren yenilemeyi beklemeden yürür; o yenileme geç dönerse işlemden önce okuduğu durumu yazmasın.
    @ObservationIgnored var abandonedRefreshes = 0
    /// Yenileme motorları okuduktan sonra, birleştirmeden önce eklenen kayıtlar: o yenilemenin okuduğu listede yokturlar,
    /// "motorda yok" sayılmazlar (yoksa yeni eklenen torrentin kaydı, hazırlık klasörü ve hedefiyle birlikte silinirdi).
    @ObservationIgnored var insertedDuringRefresh: Set<TransferID> = []
    /// Zamanlanmış sürdürmenin (madde 517) başlatmakta olduğu aktarımlar: motor onları sürdürene kadar bekleyen iştirler
    /// ("bitince" tetiği arada hepsini bitmiş sayıp geri sayımı başlatmasın).
    @ObservationIgnored var resumingScheduled: Set<TransferID> = []
    /// Bağlantı Ekle sayfasındaki Metalink dosyasının kuralı (sayfa her çizimde sorar; dosya her seferinde okunmaz).
    @ObservationIgnored var metalinkRuleCache: (path: String, modified: Date?, size: Int?, rules: [DownloadFolderRule], rule: DownloadFolderRule?)?
    /// Çalışması sıraya konmakta olan eşitleme çiftleri.
    @ObservationIgnored var syncPairsStarting: Set<UUID> = []

    /// Yenileme aralıkları: etkin aktarım varken sık, yoksa seyrek.
    static let activeInterval: Duration = .seconds(1)
    static let idleInterval: Duration = .seconds(3)
    /// Döngünün boştaki beklemesi (`idleInterval`). Testler uzatır (madde 495): beklemenin erken bittiği, duvar saatinin
    /// yük altında anlamsızlaşan 3 s sınırıyla değil, uzun beklemeden çok önce gelen yenilemeyle kanıtlanır.
    @ObservationIgnored var idleRefreshInterval: Duration = AppModel.idleInterval

    /// - Parameter logDirectory: Günlük klasörü; verilmezse destek klasörü verildiyse onun `Logs` klasörü (testler),
    ///   yoksa `~/Library/Logs/Descarcator`.
    init(settings: AppSettings = .shared, supportDirectory: URL? = nil, keychain: RcloneKeychain = RcloneKeychain(),
         logDirectory: URL? = nil, appLog: AppLog = .shared) {
        self.settings = settings
        self.keychain = keychain
        self.appLog = appLog
        mainBrowser = BrowserSession(isMain: true, settings: settings)
        let base = supportDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Descarcator", isDirectory: true)
        self.supportDirectory = base
        self.logDirectory = logDirectory ?? (supportDirectory.map { $0.appendingPathComponent("Logs", isDirectory: true) }
            ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Descarcator", isDirectory: true))
        aria2 = Aria2Service(stateDirectory: base.appendingPathComponent("aria2", isDirectory: true))
        transmission = TransmissionService(configDirectory: base.appendingPathComponent("transmission", isDirectory: true))
        rclone = RcloneService(stateDirectory: base.appendingPathComponent("rclone", isDirectory: true))
        store = TransferRecordStore(url: base.appendingPathComponent("transfers.json"))
    }

    // MARK: - Açılış ve kapanış

    func registerWindowOpener(_ opener: @escaping () -> Void) {
        openWindow = opener
    }

    /// Uygulamayı öne getirir (testler değiştirir: test süreci kullanıcının uygulamasının önüne geçmez).
    @ObservationIgnored var activateApp: () -> Void = { NSApp.activate() }

    func presentMainWindow() {
        // Uygulama nesnesi yoksa (model testleri) gösterilecek pencere de yoktur.
        guard NSApp != nil else { return }
        activateApp()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == WindowID.main && $0.canBecomeMain }) {
            // Dock'a küçültülmüş pencere de geri gelir (Dock simgesine tıklanınca, madde 88).
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?()
        }
    }

    /// Çıkış sürüyor (onaylandı ya da arayüz gizlendi): son pencere ve Dock kuralı yeni bir şey başlatmaz (madde 88).
    var isQuitting: Bool { isTerminating || hidesInterfaceForQuit }

    /// Son pencere kapanınca uygulamayı açık tutan işler (madde 88, `LastWindowRule`).
    var lastWindowWork: LastWindowRule.Work {
        LastWindowRule.work(statuses: transfers.lazy.map(\.status), volumes: volumes, editingSessions: editingSessions.count)
    }

    /// Açılışı başlatır (ya da süren açılışı bekler). Açılış çağıranla birlikte iptal edilmez: ana pencerenin `.task`'ı
    /// pencere yeniden kurulunca iptal edilir, ve Finder'dan bir .torrent ile açılan uygulamada (pencere öne gelir,
    /// ekleme penceresi açılır) bu iptal üç motorun başlatılmasını da keserdi (2026-10-27 elle denemesi: motorlar boş
    /// bir hatayla "çalışmıyor" kaldı).
    func launch() async {
        if launchTask == nil { launchTask = Task { await performLaunch() } }
        await launchTask?.value
    }

    private func performLaunch() async {
        launchStarted = .now
        logLaunchStarted()
        _ = try? PrivateFiles.directory(supportDirectory)
        // Önceki oturumdan (SIGKILL ile kapanmış uygulamadan) kalan motorlar durdurulur.
        let processFile = supportDirectory.appendingPathComponent("running-processes.json")
        // Madde 94: durdurulan her motor App Log'a yazılır (yolsuz).
        logReapedEngines(ChildProcessGuard.reapOrphans(stateFile: processFile))
        ChildProcessGuard.configure(stateFile: processFile)

        loadRecords()
        // Madde 524: motoru çalışmazken kaldırılan ya da durdurulan aktarımlar motorlar başlayınca bırakılır.
        loadPendingEngineRemovals()
        // Madde 111: duraklatılmış aria2 indirmelerinin yarım dosyası arka planda yeniden ölçülür (aria2 sürülene kadar 0 der).
        remeasurePausedAria2Bytes()
        // Aktarım geçmişi (madde 72).
        loadHistory()
        // Madde 501: Geri Koy'un yeniden ekleyebileceği kaldırılmış aktarımlar (geçmiş kaydı duranlar).
        loadRemovedForPutBack()
        // rclone işleri motorla birlikte kaybolur: kapanırken süren aktarımlar sürdürülmeyi bekler.
        var killedAtLaunch: [TransferID] = []
        for (id, record) in records where id.engine == .rclone && record.status.isActive {
            records[id]?.status = .paused
            records[id]?.note = .interrupted
            records[id]?.rclone?.jobID = nil
            killedAtLaunch.append(id)
        }
        // Madde 108: yarıda kalanlar (çıkışta ya da rclone dururken) ayar açıksa rclone başlayınca sıraya geri girer.
        let interruptedAtLaunch = interruptedServerTransfers()
        rebuildTransfers()
        // Ayrıntılı günlük açıksa dosyalar motorlardan önce bağlanır (madde 51).
        applyLogFiles()
        // aria2 ve rclone'un tüm zamanlar toplamları (madde 25).
        loadStatistics()
        // Sistem vekil sunucusu (madde 48) motorlar başlamadan okunur.
        await refreshSystemProxy(force: true)
        // Alternatif hız zamanlaması motorlar başlamadan hesaplanır: motorlar ilk açılışta doğru sınırlarla başlar.
        updateSpeedSchedule()
        observeClockChanges()
        // Klasör eşitleme çiftleri (madde 31): yerel klasörleri rclone'un kum havuzuna ilk başlatmada girer.
        syncPairs = syncPairStore.load()
        // Madde 410: önceki oturum çıkmadan bitti; işleri süren rclone düzgünce durmadı (yarım dosyası ve kilidi kalır).
        noteKilledRcloneRuns(killedAtLaunch)
        refreshShortcutParameters()
        // Bekleyen torrentlerin kullanmadığı hazırlık klasörleri (motor başlamadan).
        removeUnusedStagingFolders()
        // FAT32'ye sığmadığı için durdurulan torrentlerden listede kalmayanların saklı .torrent dosyaları (madde 421).
        removeUnusedKeptTorrents()
        // Kestirmelerin geçici dosyalarından bitmemiş bir yüklemenin kullanmadıkları (madde 490).
        sweepShortcutFiles(atLaunch: true)
        // Madde 505: biten ya da listede olmayan aktarımların kaydedilmiş önceki klasör hâlleri.
        pruneBeforeStates()
        // Yarım indirme klasörü ve (seçenek açıksa) eşitleme yedekleri Time Machine dışında (madde 458); açılışı bekletmez.
        Task { await applyBackupExclusions() }

        // Üç motor aynı anda başlatılır; bu arada önceki oturumdan kalan ölü Finder birimleri (rclone'u ölmüş NFS
        // bağlamaları Finder'ı askıda bırakır) zorla kaldırılır.
        async let aria2Started: Void = startEngine(.aria2)
        async let transmissionStarted: Void = startEngine(.transmission)
        async let rcloneStarted: Void = startEngine(.rclone)
        async let staleRecovered: String? = recoverStaleMounts()
        let (_, _, _, staleReport) = await (aria2Started, transmissionStarted, rcloneStarted, staleRecovered)
        launchedEngines = true
        presentSandboxFailures()
        if engineStates[.rclone]?.isRunning == true {
            await refreshRemotes()
            // rclone yapılandırması kum havuzunun henüz kapsamadığı bir anahtar dosyası ya da yerel klasör adlandırıyorsa
            // rcd, tarayıcı ve birimler açılmadan önce yeniden başlatılır.
            await reconcileSandboxGrants()
            resumeInterruptedAtLaunch(interruptedAtLaunch)
        }
        // Diskler takılınca ve çıkarılınca hemen yenilenir (madde 67); ilk yenileme diski olmayanları bekletir.
        observeVolumes()
        startRefreshing()
        if settings.discoverNearbyServers { startNearbyDiscovery() }
        refreshLoginItemStatus()
        launchFinished = true
        logLaunchFinished()
        let opens = pendingOpens
        pendingOpens = []
        open(opens)
        // Açılış beklenirken Hizmetler menüsünden ya da tarayıcıdan gelen bağlantılar (madde 8): tek bir Bağlantı Ekle sayfası.
        let receivedLinks = presentPendingIncomingLinks()
        // Açılış beklenirken Finder hizmetinden gelen yüklenecek öğeler (madde 97): "Descarcator ile Yükle" sayfası.
        let receivedUploads = presentPendingUploadItems()
        // Tarayıcı eklentisinin kopyası daha eski bir sürümse paketteki sürümle yenilenir (madde 8; kopya yoksa yazılmaz).
        refreshBrowserExtensionIfStale()
        // İzleme klasörü (madde 19) motorlar hazırken başlar: klasörde bekleyen dosyalar da eklenir. Açılışın kullanıcının
        // seçtiği bir klasörü okuyan tek adımı budur; klasör arka planda okunur (madde 443).
        startWatchFolder()
        presentConfigEncryptionNotices()
        reportStaleMounts(staleReport)
        // Son bağlantı ve klasör (madde 41); açılan dosya ya da bağlantı sayfası varsa o öndedir.
        if opens.isEmpty && !receivedLinks && !receivedUploads { restoreWorkspace() }
        // Önceki oturumdan kalan düzenleme kopyaları (yüklenmemiş değişiklikler) Çöp Sepeti'ne taşınır; Hızlı Bakış
        // önbelleği (yalnızca uygulamanın indirdiği kopyalar) silinir.
        recoverEditingLeftovers()
        try? FileManager.default.removeItem(at: quickLookDirectory)
        // Başka uygulamalara sürüklenen dosyaların yarım kalmış kopyaları (madde 457).
        try? FileManager.default.removeItem(at: dragOutDirectory)
        // Paylaşım için yapılan .torrent kopyaları (madde 27; uygulamanın kendi kopyaları).
        try? FileManager.default.removeItem(at: torrentShareDirectory)
        // Güncellemeler (kardeş uygulamalardaki gibi): kullanıcı izin verdiyse üç motor ve uygulama sessizce denetlenir;
        // açılışı bekletmez, sonuçlar Ayarlar'da görünür. İzin hiç sorulmadıysa bu açılışta bir kez sorulur (bir dosya ya
        // da bağlantıyla açılan uygulamada sayfayla çakışmasın diye bir sonraki açılışa kalır).
        if settings.checkUpdatesAtLaunch {
            Task { await checkForUpdatesAtLaunch() }
        } else if !settings.updateConsentAsked {
            updateConsentPending = opens.isEmpty && !receivedLinks && !receivedUploads
        }
        // Çıkarken bağlı olan birimler en sonda bağlanır (yavaş bir sunucu açılışın geri kalanını bekletmesin).
        await remountVolumes()
    }

    /// Kayıtlar okunur; pil beklemesi sürerken çıkılmışsa bekleme yeniden kurulur (madde 476): sıra tutulur, güç durumu
    /// ilk yenilemede (motorlar başladıktan sonra) okunur ve güç varsa yalnızca beklemenin duraklattıkları sürer.
    func loadRecords() {
        switch store.load() {
        case .loaded(let loaded):
            records = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        case .setAside(let url):
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.errorStoreCorrupt, url.lastPathComponent))
        }
        restoreBatteryHold()
        restoreQueueHold()
        restoreScheduledPause()
        restoreScheduledResume()
    }

    /// Motorun başlamadığını anlatan ileti. Madde 132: kullanıcının seçtiği motor dosyası zamanında yanıt vermediyse ya da
    /// sürümünü söylemeden kapandıysa macOS (Gatekeeper) onu engelliyor olabilir; ileti Gizlilik ve Güvenlik'i gösterir.
    /// Paketteki motorlarda ve kum havuzu sorunlarında (kullanıcıya ayrıca sorulur) eklenmez.
    func engineStartFailure(_ kind: EngineKind, _ error: Error) -> String {
        let message = settings.engineError(error)
        guard settings.customEnginePath(kind) != nil, Self.mayBeBlockedByGatekeeper(error) else { return message }
        return message + "\n" + settings.t(.errorEngineMayBeBlocked)
    }

    static func mayBeBlockedByGatekeeper(_ error: Error) -> Bool {
        switch error {
        case EngineError.notResponding, EngineError.launchFailed: !isSandboxProblem(error)
        // Madde 520 (b): sürüm okuması kum havuzunda çalışır. Profil programı çalıştırmaya izin verdiği hâlde program
        // çalıştırılamadıysa (`execvp`) engelleyen profil değildir: macOS'un engellediği dosya da böyle görünür.
        case EngineError.sandboxFailed(let text): text.contains("execvp()")
        default: false
        }
    }

    /// Motoru (yeniden) başlatır.
    func startEngine(_ kind: EngineKind) async {
        // Çıkarken (ya da test temizliğinde) motor başlatılmaz: kum havuzu için süren bir yeniden başlatma, kapanış motoru
        // durdurduktan sonra yeni bir motor açıp yetim bırakırdı.
        guard !isTerminating else { return }
        engineStates[kind] = .starting
        exitedWhileStarting[kind] = nil
        let started = ContinuousClock.now
        // Madde 119: arka plan önceliği yalnızca başlatmada verilir (çalışan motor değişmez).
        let background = settings.engineBackgroundPriority
        // Seçilen dosya, yoksa uygulama içi güncellemenin yedek yere kurduğu doğrulanmış kopya, yoksa paketteki motor.
        let chosen = settings.customEnginePath(kind).flatMap { $0.isEmpty ? nil : $0 }
        let managed = chosen == nil ? await usableManagedEngine(kind) : nil
        let source = chosen != nil ? "custom" : managed != nil ? "in-app update copy of the" : "bundled"
        appLog.info(.engine, "Starting \(kind.rawValue) (sandbox \(isSandboxed(kind) ? "on" : "off"), "
                    + "\(source) engine\(background ? ", background priority" : ""))")
        do {
            let info: EngineInfo
            do {
                info = try await EngineLocator.probe(kind, customPath: chosen ?? managed?.path, sandbox: oneShotSandbox(for: kind))
            } catch where managed != nil {
                // Yönetilen kopya sürümünü söyleyemiyorsa motor onsuz kalmaz: kopya kaldırılır, paketteki motor başlar.
                appLog.warning(.engine, "The in-app update copy of \(kind.rawValue) did not start; it was removed and the bundled engine is used",
                               detail: "\(error)")
                removeManagedEngine(kind)
                info = try await EngineLocator.probe(kind, customPath: nil, sandbox: oneShotSandbox(for: kind))
            }
            engineInfos[kind] = info
            let onExit: @Sendable (String) -> Void = { [weak self] diagnostic in
                Task { @MainActor in self?.engineExited(kind, diagnostic: diagnostic) }
            }
            let version: String
            // Ağ ayarları (vekil sunucu, zaman aşımları; madde 48, 49) başlatmada verilir ve saklanır: değişince motor
            // boşalınca yeniden başlatılır (`restartEnginesForNetworkChanges`).
            let network = networkConfiguration(for: kind)
            // Ayrıntılı günlük (madde 51) de başlatmada verilir; çıktı her durumda arındırılıp motorun defterine yazılır.
            let logging = engineLogging(for: kind, verbose: network.verboseLog)
            switch kind {
            case .aria2:
                var aria2Settings = settings.aria2Settings
                aria2Settings.proxy = network.proxy
                aria2Settings.timeouts = network.aria2Timeouts ?? .standard
                // Madde 75: hatalı kayıtların indirmeleri aria2'nin oturumundan çıkarılır (aria2 onları açılışta yeniden
                // başlatırdı); Yeniden Dene kayıttan yeniden ekler.
                let failed = Set(records.values.filter { $0.id.engine == .aria2 && $0.status == .failed }.map(\.id.native))
                // Madde 524: aria2 çalışmazken kaldırılan ya da durdurulan indirmeler de oturumdan çıkarılır (aria2 onları
                // açılışta yeniden başlatırdı); bırakma aşağıda `replayPendingEngineRemovals` ile onaylanır.
                let pendingGIDs = Set(pendingEngineRemovals.filter { $0.engine == .aria2 }.map(\.native))
                version = try await aria2.start(executable: info.url, downloadDirectory: engineDefaultFolder(for: .aria2),
                                                settings: aria2Settings, sandbox: sandboxSetup(for: .aria2), logging: logging,
                                                failedGIDs: failed.union(pendingGIDs), backgroundPriority: background, onExit: onExit)
                activeSandboxes[.aria2] = await aria2.sandbox
                let leftOut = await aria2.sessionEntriesLeftOut
                if leftOut > 0 { appLog.info(.engine, "aria2: \(leftOut) failed or removed download(s) left out of its session") }
            case .transmission:
                // Her açılışta rastgele kapı (madde 17): uygulama boş bir kapı seçer; motor bu oturumda yeniden başlasa da (kum
                // havuzu, Yeniden Başlat) aynı kapı kalır.
                var transmissionSettings = settings.transmissionSettings
                if settings.peerPortRandomOnStart { transmissionSettings.peerPort = activePeerPort ?? PeerPort.random() }
                version = try await transmission.start(executable: info.url, downloadDirectory: engineDefaultFolder(for: .transmission),
                                                       settings: transmissionSettings, sandbox: sandboxSetup(for: .transmission),
                                                       environment: network.environment, logging: logging,
                                                       backgroundPriority: background, onExit: onExit)
                activeSandboxes[.transmission] = await transmission.sandbox
                activePeerPort = try? await transmission.client?.peerPort()
                blocklistRules = try? await transmission.client?.blocklistSize()
            case .rclone:
                let passwordCommand = try await prepareRcloneConfig(executable: info.url)
                rclonePasswordCommand = passwordCommand
                await prepareRcloneSandbox(passwordCommand: passwordCommand)
                version = try await rclone.start(executable: info.url, configFile: settings.rcloneConfigURL,
                                                 passwordCommand: passwordCommand, sandbox: sandboxSetup(for: .rclone),
                                                 network: network.rclone ?? RcloneNetwork(), logging: logging,
                                                 backgroundPriority: background, onExit: onExit)
                activeSandboxes[.rclone] = await rclone.sandbox
                watchRcloneConfig()
            }
            // Geçerli sınırlar başlatmadan sonra yeniden gönderilir: motor açılırken kip (zamanlama ya da kullanıcı)
            // değiştiyse motor eski değerlerle başlamış olabilir. Yeniden başlatmaların hepsi (kum havuzu, çökme sonrası
            // Yeniden Başlat, açılış) buradan geçer.
            await pushSpeedLimits(to: kind)
            appliedNetwork[kind] = network
            // Başlarken kapanış başladıysa motor hemen durdurulur (kapanış onu henüz göremiyordu).
            if isTerminating {
                appLog.info(.engine, "\(kind.rawValue) started while quitting; stopping it again")
                await stopEngine(kind)
                return
            }
            // Madde 524: motor çalışmazken kaldırılan ya da durdurulan aktarımlar, motor çalışıyor gösterilmeden (yenileme
            // onları listeye geri getirmeden) bırakılır.
            await replayPendingEngineRemovals(kind)
            let running = version.isEmpty ? info.version : version
            engineStates[kind] = .running(version: running)
            sandboxFailures[kind] = nil
            await registerLogSecrets(kind)
            // Motor RPC yanıt verdikten sonra, başlatmanın kalan adımları sürerken kapandıysa çalışıyor gösterilmez:
            // saklanan çıkış, çalışan motorun beklenmedik çıkışıyla aynı yoldan işlenir.
            if let diagnostic = exitedWhileStarting.removeValue(forKey: kind) {
                engineExited(kind, diagnostic: diagnostic)
                return
            }
            appLog.info(.engine, "\(kind.rawValue) \(running) started in \(AppLog.milliseconds(since: started)) ms")
            // Madde 62: önceki durdurmada `stats.json`'a yazılmamış olabilecek sayılar karara bağlanır.
            if kind == .transmission { await settleTransmissionStatisticsAfterStart() }
        } catch {
            engineStates[kind] = .failed(message: engineStartFailure(kind, error))
            // Türü açık, ayrıntısı (motorun son çıktısı, yollar) gizli. Boş bir hata da yazılır: 2026-10-27'de iptal edilen
            // açılış motorları boş bir iletiyle durdurmuştu ("cancelled").
            let (reason, detail) = AppLog.describe(error)
            appLog.error(.engine, "\(kind.rawValue) failed to start after \(AppLog.milliseconds(since: started)) ms: \(reason)",
                         detail: detail)
            // Kum havuzu yüzünden başlamadıysa kullanıcı seçer; kum havuzu hiçbir zaman sessizce kapatılmaz. Açılışta üç
            // motorun hataları tek uyarıda toplanır.
            if isSandboxed(kind), Self.isSandboxProblem(error) {
                appLog.error(.sandbox, "\(kind.rawValue) could not start in its sandbox; the user is asked before running it without one",
                             detail: detail)
                sandboxFailures[kind] = settings.engineError(error)
                if launchedEngines { presentSandboxFailures() }
            }
        }
    }

    func restartEngine(_ kind: EngineKind) {
        appLog.info(.engine, "Restarting \(kind.rawValue) (requested in the app)")
        Task {
            await stopEngine(kind)
            await startEngine(kind)
            if kind == .rclone {
                await refreshRemotes()
                // Ayarlar'da başka bir yapılandırma seçildiyse: şifreleme önerisi ya da yedek bildirimi.
                presentConfigEncryptionNotices()
            }
            await refresh()
        }
    }

    func stopEngine(_ kind: EngineKind) async {
        switch kind {
        case .aria2: await aria2.stop()
        case .transmission:
            // Madde 62: daemon `stats.json`'ı yazamadan bitebilir; bu oturumun sayıları önce uygulamaya yazılır.
            await recordTransmissionStatisticsBeforeStop()
            await transmission.stop()
        case .rclone: await rclone.stop()
        }
        activeSandboxes[kind] = nil
        engineStates[kind] = .stopped
    }

    /// Motor beklenmedik biçimde kapandı.
    func engineExited(_ kind: EngineKind, diagnostic: String) {
        // Başlatma henüz bitmedi: bildirim atılmaz, `startEngine` bitirirken işler (yoksa motor sonsuza dek çalışıyor görünürdü).
        if !isTerminating, engineStates[kind] == .starting { exitedWhileStarting[kind] = diagnostic }
        guard !isTerminating, engineStates[kind]?.isRunning == true else { return }
        // Motorun son çıktısı (zaten arındırılmış) ayrıntıdadır.
        appLog.error(.engine, "\(kind.rawValue) exited unexpectedly", detail: diagnostic)
        let detail = diagnostic.isEmpty ? settings.t(.engineStoppedUnexpectedly) : settings.t(.engineStoppedUnexpectedly) + "\n" + OpenSafety.visibleName(diagnostic)
        engineStates[kind] = .failed(message: detail)
        if kind == .rclone {
            var killed: [TransferID] = []
            for (id, record) in records where id.engine == .rclone && record.status.isActive {
                records[id]?.status = .paused
                records[id]?.note = .interrupted
                records[id]?.rclone?.jobID = nil
                killed.append(id)
            }
            // Madde 410: rclone işinin ortasında öldü (`kill -9`): sunucudaki yarım dosyası ve bisync kilidi kalır.
            noteKilledRcloneRuns(killed)
            recordsDirty = true
            rebuildTransfers()
        }
    }

    /// Çıkmadan önce: kayıtlar yazılır, motorlar düzgünce kapatılır (aria2 oturumu, Transmission durumu).
    func prepareForTermination() async {
        let quitStarted = ContinuousClock.now
        if !isTerminating {
            appLog.info(.app, "Quitting: \(activeCount) active transfer(s), \(mountedVolumeCount) mounted volume(s)")
        }
        isTerminating = true
        flushPendingExtraTrackers()
        // Madde 523: süren taşımalar çıkış penceresinde beklendi (`QuitMovesPanel`) ya da kullanıcı "Şimdi Çık" dedi;
        // yarıda kalan taşımanın hedefi kayıttadır (`TransferRecord.moveTarget`).
        if !movingTransfers.isEmpty {
            appLog.warning(.app, "Quit: \(movingTransfers.count) move(s) of data still in flight stop midway")
        }
        cancelAllStartConfirmations()
        refreshTask?.cancel()
        stopObservingClockChanges()
        stopObservingVolumes()
        // Süren torrent oluşturma durdurulur (transmission-create sonlandırılır, yarım dosya kalmaz).
        createTorrentTask?.cancel()
        // Süren motor derlemesi durdurulur (betik ve alt süreçleri sonlandırılır; paket değişmemiştir).
        engineInstallTask?.cancel()
        configWatcher?.stop()
        stopWatchFolder()
        // Yarım kalan oturum açma durdurulur ve bağlantı yapılandırmadan silinir.
        if let remoteSetup { await remoteSetup.cancel() }
        closeEditingSessions()
        endQuickLook()
        // Madde 59: açılışta başlayan dosya denetimleri durur (kayıt "denetleniyor" kalır, bir sonraki açılış yeniden bakar);
        // son yenilemeden sonra biten aria2 indirmeleri, torrentler ve rclone işleri (madde 153), motorlar durdurulmadan önce
        // bir kez daha okunup bitirilir. Bitmiş rclone işi artık etkin değildir: aşağıda durdurulmaz, "kesildi" yazılmaz.
        cancelLeftoverChecks()
        await finishBeforeQuit()
        let jobsStarted = ContinuousClock.now
        var stoppedJobs = 0
        for (id, record) in records where id.engine == .rclone && record.status.isActive {
            if let job = record.rclone?.jobID {
                try? await rclone.client?.stopJob(job)
                stoppedJobs += 1
            }
            records[id]?.status = .paused
            records[id]?.note = .interrupted
            records[id]?.rclone?.jobID = nil
        }
        if stoppedJobs > 0 { appLog.info(.app, "Quit: \(stoppedJobs) rclone job(s) stopped in \(AppLog.milliseconds(since: jobsStarted)) ms") }
        saveRecords(force: true)
        // Madde 62: Transmission'ın bu oturumdaki sayıları, ikinci SIGTERM `stats.json`'dan önce gelirse kaybolmasın.
        await recordTransmissionStatisticsBeforeStop()
        saveStatistics(force: true)
        saveHistory(force: true)
        // Uyku engeli beklemeden ve duyurmadan bırakılır (motorlar dururken Mac'in uyanık kalması gerekmez).
        stopSleepGuardForQuit()
        settings.lastConnectionShown = isBrowsingRemote
        // Madde 161: açık tarayıcı pencereleri (pencereler çıkışta gizlenir, kapatılmaz: oturumları buradadır).
        settings.lastBrowserWindows = browserWindowPlaces
        // Finder birimleri kaldırılır (bekleyen yüklemeler çıkış penceresinde beklendi ya da kullanıcı "Şimdi Çık" dedi:
        // önbellekte kalırlar ve bir sonraki bağlamada yüklenir). Liste korunur: açılışta yeniden bağlanırlar. Her adımın
        // süresi günlüğe yazılır.
        let volumes = mountedVolumeCount
        async let volumesUnmounted = Self.timed { await self.unmountAllVolumesForQuit() }
        async let aria2Stopped = Self.timed { await self.aria2.stop() }
        async let transmissionStopped = Self.timed { await self.transmission.stop() }
        async let rcloneStopped = Self.timed { await self.rclone.stop() }
        let (volumeTime, aria2Time, transmissionTime, rcloneTime) = await (volumesUnmounted, aria2Stopped, transmissionStopped, rcloneStopped)
        lastQuitTimings = QuitTimings(aria2: aria2Time, transmission: transmissionTime, rclone: rcloneTime,
                                      volumes: volumes > 0 ? volumeTime : nil, total: AppLog.milliseconds(since: quitStarted))
        if volumes > 0 { appLog.info(.volume, "Quit: \(volumes) volume(s) unmounted in \(volumeTime) ms") }
        appLog.info(.engine, "Quit: aria2 stopped in \(aria2Time) ms, Transmission in \(transmissionTime) ms, rclone in \(rcloneTime) ms")
        appLog.info(.app, "Ready to quit after \(AppLog.milliseconds(since: quitStarted)) ms")
        // Günlük dosyaları kapatılır (motorların son satırları yazıldı).
        for book in engineLogs.values { book.currentFile?.close() }
    }

    /// İşin süresi (milisaniye).
    private static func timed(_ work: () async -> Void) async -> Int {
        let start = ContinuousClock.now
        await work()
        return AppLog.milliseconds(since: start)
    }

    // MARK: - Yenileme

    /// Yenileme döngüsü (açılışın sonunda; testler motorsuz modelde de başlatır).
    func startRefreshing() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshAgain = false
                await self.refresh()
                // Ana pencere bu yenileme sürerken göründü (madde 459): gösterilen veriler beklemeden okunur.
                if self.refreshAgain { continue }
                let interval = self.transfers.contains { $0.status.isActive } ? Self.activeInterval : self.idleRefreshInterval
                await self.waitForNextRefresh(interval)
            }
        }
    }

    /// Sonraki yenilemeye dek bekler; `refreshNow` beklemeyi erken bitirir, döngünün iptali de.
    private func waitForNextRefresh(_ interval: Duration) async {
        let wait = Task { _ = try? await Task.sleep(for: interval) }
        refreshWait = wait
        await withTaskCancellationHandler { await wait.value } onCancel: { wait.cancel() }
        refreshWait = nil
    }

    /// Yenilemeyi beklemeden çalıştırır (madde 459: ana pencere yeniden göründü). Süren bir yenileme varsa o bitince
    /// beklemeden bir yenileme daha çalışır. Döngü yoksa (açılış bitmedi, model testleri) bir şey yapmaz; çıkışta döngü
    /// iptal edilmiştir, yeniden başlamaz.
    func refreshNow() {
        guard let refreshTask, !refreshTask.isCancelled else { return }
        refreshAgain = true
        refreshWait?.cancel()
    }

    /// Testler: yenileme döngüsü durur ve süren yenileme biter (madde 59: bir indirme hiçbir yenileme görmeden biter).
    func stopRefreshLoop() async {
        let task = refreshTask
        refreshTask = nil
        task?.cancel()
        await task?.value
    }

    /// Üç motorun durumunu okur, kayıtlarla birleştirir ve bitişleri işler. Aynı anda tek yenileme çalışır: bekleme
    /// noktalarında iç içe geçen iki yenileme aynı sıradaki aktarımı iki kez başlatırdı.
    func refresh() async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        startedRefreshes += 1
        let serial = startedRefreshes
        insertedDuringRefresh = []
        defer { refreshInFlight = false }
        var live: [TransferID: Transfer] = [:]
        var liveEngines = Set<EngineKind>()
        // Zamanlama saatten yeniden hesaplanır (uyku ve saat değişikliklerinde de doğru kalır).
        updateSpeedSchedule()
        // Bağlama tablosu (madde 67): birleştirme hata veren aktarımın diskine bakar.
        refreshDiskMounts()
        // Geçmişin süresi (madde 72): önceki yenilemeden bu yana veri taşıyanlar.
        creditActiveTime()

        if engineStates[.aria2]?.isRunning == true, let client = await aria2.client {
            if var statuses = try? await client.statuses() {
                // Madde 498: dosyaları duraklatılmışken kaydedilen Metalink bağlantısı kendi kayıtlarını bekletir (düz satır olmaz).
                holdPausedMetalinkLinks(statuses)
                // aria2'nin bir bağlantıdan açtığı Metalink'in duraklatılmış indirmeleri (madde 482): adlar klasörde denetlenir.
                if await checkMetalinkFollowers(statuses, client: client), let again = try? await client.statuses() { statuses = again }
                // Madde 82: FAT ya da exFAT klasörüne adı yalnızca aralıksız GET'te gelen (ya da sorusu yanıtsız kalan) indirme,
                // veri yazmadan uygun adla bir kez yeniden eklenir; birleştirme yeni GID'i görür.
                // Madde 530: durumlar bir kez eşlenir; yalnızca yeniden okununca yeniden.
                var mapped = mappedAria2(statuses)
                if await restartUnportableAria2Names(mapped, client: client), let again = try? await client.statuses() {
                    mapped = mappedAria2(again)
                }
                // Madde 532: sunucusunun reddettiği indirme hata vermez, aynı sunucudaki öteki aktarımları bekler.
                if await holdAria2DownloadsRefusedByBusyServers(mapped, client: client), let again = try? await client.statuses() {
                    mapped = mappedAria2(again)
                }
                // Daha hızlı biten böyle bir indirme bitince aynı klasörde uygun ada taşınır ve burada biter.
                if await renameFinishedUnportableAria2Names(mapped, client: client), let again = try? await client.statuses() {
                    mapped = mappedAria2(again)
                }
                liveEngines.insert(.aria2)
                for (_, transfer) in mapped { live[transfer.id] = transfer }
            }
        }
        var transmissionClient: TransmissionClient?
        if engineStates[.transmission]?.isRunning == true, let client = await transmission.client {
            transmissionClient = client
            if let torrents = try? await client.torrents() {
                liveEngines.insert(.transmission)
                for transfer in torrents.compactMap(TransmissionMapper.transfer) { live[transfer.id] = transfer }
            }
        }
        var rcloneClient: RcloneClient?
        if engineStates[.rclone]?.isRunning == true, let client = await rclone.client {
            rcloneClient = client
            liveEngines.insert(.rclone)
            await refreshRcloneJobs(client)
        }
        await refreshDisplayData(live: &live, transmission: transmissionClient, rclone: rcloneClient)

        // Madde 529: bekleyen zamanlama bu yenilemeyi bıraktı ve sonraki işlemini yaptı; okunan durum o işlemden eskidir.
        guard !refreshIsAbandoned(serial) else { return }
        merge(live: live, liveEngines: liveEngines)
        // Verisi Çöp Sepeti'ne taşınan torrentler hata vermez, durur (madde 448).
        await checkTrashedTorrentData()
        // FAT32 diskine sığmayacağı boyutu bilinince anlaşılan bağlantılar hemen durdurulur (madde 202).
        await stopLinksTooLargeForDisk(live: &live)
        // Diski giden ya da dolan aktarımlar bekler, diski gelenler sürer (madde 67).
        await checkDisks(live: live)
        // Kaydı hatalı yazılan aria2 sonuçları aria2'den silinir (madde 75).
        await forgetFailedAria2Results(live: live)
        guard !refreshIsAbandoned(serial) else { return }
        rebuildTransfers(live: live)
        countTransferBytes()
        checkPendingNames(live: live)
        moveFinishedFromIncompleteFolder(live: live)
        await reconcileSandboxGrants()
        await refreshNetworkSettings()
        updateBlocklistIfDue()
        await scheduleDueSyncRuns()
        // Madde 116: kendiliğinden sıraya girenlerden sonra (o çiftlerin çalışması sürüyordur, hatırlatılmaz).
        remindOverdueSyncPairs()
        await startQueuedRcloneTransfers()
        await updateSessions()
        await refreshVolumes()
        await saveRecordsInBackground()
        saveStatistics()
        saveHistory()
        // Yüklemesi biten ya da kaldırılan kestirme dosyaları (madde 490).
        sweepShortcutFiles()
        updateActivity()
        // Bitince diski çıkar ve Mac'i uyut (madde 80, 101).
        evaluateWhenDone()
        updateUnmountWatch()
    }

    /// Yalnızca ana pencerede gösterilen veriler (madde 459): parça çubukları, Ayrıntılar'daki torrentin ayrıntıları ve rclone
    /// klasör aktarımının dosyaları. Pencere görünmezken ya da aktarım listesi yerine bir sunucuyu gösterirken (madde 486)
    /// hiçbiri istenmez; bitişler, bildirimler, sıra ve disk beklemeleri bunlara bakmaz (durumlar her yenilemede okunur).
    func refreshDisplayData(live: inout [TransferID: Transfer], transmission: TransmissionClient?, rclone: RcloneClient?) async {
        guard isMainWindowVisible, !isBrowsingRemote else { return }
        if let client = transmission {
            // Parça çubuğu (madde 26): yalnızca bitmemiş torrentlerin bit alanı, ikinci bir küçük istekle.
            for (id, summary) in await pieceSummaries(Array(live.values), client: client) { live[id]?.pieces = summary }
            if let id = singleSelectedTorrent { await refreshTorrentDetail(id, client: client) }
        }
        // Ayrıntılarda gösterilen klasör aktarımının dosyaları (biten ve süren).
        if let client = rclone, let id = singleSelectedRcloneFolder, records[id]?.rclone?.isDirectory == true,
           let job = records[id]?.rclone?.jobID, let files = try? await client.files(job: job), !files.isEmpty {
            detailFiles = [id: files]
        }
    }

    private var singleSelectedTorrent: TransferID? {
        guard isInspectorVisible, selection.count == 1, let id = selection.first, id.engine == .transmission else { return nil }
        return id
    }

    func merge(live: [TransferID: Transfer], liveEngines: Set<EngineKind>) {
        let now = Date()
        // Gönderimi bu yenilemede sınırına ulaşıp duran torrentler (madde 16; ayar açıksa listeden kalkar).
        var finishedSeeding: [TransferID] = []
        for (id, transfer) in live {
            // Durdurulan aktarımı motor bıraktı ya da bırakıyor: bekleme sırasında okunmuş eski durumu kaydı geri
            // döndürmez (yeniden eklenirse `insertRecord` durumu yeniler).
            if records[id]?.status == .stopped || removedTransfers.contains(id) { continue }
            // Madde 523: Transmission uygulamanın başlattığı taşımayı beklemenin dışında bitirdi: kayıt hedefe alınır; bitiş
            // (karantina, bildirim) sonraki yenilemede motorun yeni durumuyla işlenir.
            if records[id]?.moveTarget != nil, !movingTransfers.contains(id), let folder = transfer.directory,
               adoptFinishedMove(id, at: folder, localPath: transfer.localPath, engineFailed: transfer.status == .failed) {
                continue
            }
            var record = records[id] ?? TransferRecord(
                id: id, name: transfer.name, status: transfer.status, direction: transfer.direction, source: transfer.source,
                addedAt: transfer.addedAt ?? now, sawIncomplete: id.engine == .aria2
            )
            let wasDone = record.status.isDone && record.finishedAt != nil
            let previous = record
            // Diski bekleyen aktarım (madde 67): motor onu duraklatılmış, durdurulmuş ya da disk hatasıyla bildirir; durum
            // değişmez, bitiş ve hata işlenmez (sürdürme `checkDisks`'tedir).
            if record.diskWait != nil {
                record.updateWhileWaiting(from: transfer)
                if record != previous { recordsDirty = true }
                // Madde 530: aynı değer yeniden yazılmaz (her yazış listeyi yeniden kurdurur; sonuç aynıdır).
                if records[id] != record { records[id] = record }
                continue
            }
            record.update(from: transfer)
            // Madde 111: taşınan duraklatılmış indirmede aria2'nin 0'ı diskteki baytın yerine geçmez (sürülüp sırada
            // beklerken de); aria2 indirmeye başlayınca kendi baytını bildirir.
            if pausedBytesOnDisk.contains(id) {
                if transfer.completedBytes > 0 || (transfer.status != .paused && transfer.status != .queued) {
                    pausedBytesOnDisk.remove(id)
                } else {
                    record.completedBytes = previous.completedBytes
                }
            }
            // Bu yenilemede hata verdi: diski yüzünden mi (takılı değil, dolu)? Öyleyse hata değil bekleme (madde 67); yer
            // beklemesinden az önce süren aktarım yine "yer yok" dediyse gerçek hata (madde 137).
            if record.status == .failed, previous.status != .failed {
                if failsForSpaceAgain(id, problem: transfer.diskProblem) {
                    record.note = .noSpaceDespiteFreeSpace
                } else if let wait = diskWaitForFailure(record, problem: transfer.diskProblem, completed: previous.completedBytes) {
                    // Hatalı aria2 indirmesi tamamlanan baytı 0 bildirir: önceki ilerleme korunur.
                    record.completedBytes = max(record.completedBytes, previous.completedBytes)
                    records[id] = record
                    markWaiting(id, wait)
                    continue
                } else if isBlockedByMacOS(record, message: transfer.errorMessage) {
                    // macOS'un gizlilik koruması klasöre yazdırmadı (madde 447): genel yazma hatası değil.
                    record.note = .blockedByMacOS
                } else if mayHaveTrashedData(record) {
                    // Disk takılı, Transmission veri bulamadı (madde 448): veri Çöp Sepeti'ndeyse hata değil durmadır.
                    trashChecks.insert(id)
                }
            }
            // Ad denetimi bekleyen torrent hazırlık klasöründedir: oradaki veri silinip hedefte yeniden doğrulanır, bitmiş sayılmaz.
            // Yarım indirme klasöründeki torrent hedefine taşındıktan sonra biter (karantina ve bildirim oradaki öğeye; madde 22).
            if transfer.status.isDone, !wasDone, record.nameCheck == nil, record.finalDirectory == nil {
                record.finishedAt = record.finishedAt ?? transfer.finishedAt ?? now
                complete(&record, transfer: transfer)
            }
            if record.status == .failed, previous.status != .failed {
                // Özet uymadı (madde 69): dosya yerinde, karantinada kalır, açılmaz; aria2 onu oturumdan yeniden başlatmaz.
                if id.engine == .aria2, transfer.noteKey == .checksumMismatch { checksumMismatched(&record, transfer: transfer) }
                if !trashChecks.contains(id) { notifyFailure(record, diskProblem: transfer.diskProblem) }
            }
            // Yalnızca bu oturumda bitmemiş görülen torrent: önceden bitmiş ve öyle bırakılmış torrentler listede kalır.
            if transfer.seedLimitReached, transfer.status == .completed, previous.status != .completed, previous.status != .stopped,
               record.nameCheck == nil {
                finishedSeeding.append(id)
                // Gönderim bitti (madde 24): bildirim, ayar açıksa sesle.
                notify(title: settings.t(.notifySeedingFinishedTitle), body: OpenSafety.visibleName(record.name), id: id, sound: true)
            }
            if record != previous { recordsDirty = true }
            // Madde 530: aynı değer yeniden yazılmaz (her yazış listeyi yeniden kurdurur; sonuç aynıdır).
            if records[id] != record { records[id] = record }
        }
        // Durdurulan aktarımların kaydı yalnızca uygulamadadır: motorda bulunmamaları beklenir.
        for (id, record) in records where live[id] == nil && liveEngines.contains(id.engine) && record.status != .stopped
            && !insertedDuringRefresh.contains(id) {
            switch id.engine {
            case .transmission:
                // Torrent Transmission'dan kaldırıldı (başka bir istemciyle ya da uygulamadan): kayıt da gider.
                records[id] = nil
                recordsDirty = true
            case .aria2:
                // Diski bekleyen indirme sürünce aynı klasöre yeniden eklenir (madde 67).
                guard !record.status.isDone, record.status != .failed, record.diskWait == nil else { break }
                // aria2 bitmiş indirmeleri oturumuna yazmaz (madde 59): dosya bitmiş görünüyorsa olağan bitiş yolu çalışır,
                // değilse eskisi gibi "motorda yok". Kapanırken karar verilmez; bir sonraki açılış dosyaya bakar.
                // Kaldırılan ya da yeni kimliğe taşınmakta olan kayda (madde 507: Başka Klasöre İndir izin beklerken) bakılmaz.
                guard !isTerminating, leftoverChecks[id] == nil, metalinkLinkWaits[id] == nil, !removedTransfers.contains(id) else { break }
                // Klasörünün diski takılı değil (madde 151): dosyaya bakılamaz, kayıt diski bekler (madde 67); disk gelince
                // `leaveDiskWait` dosyaya bakar. Duraklatılmış kayıt beklemez (kendiliğinden sürmesin): eskisi gibi denetlenir.
                if DiskWaitRules.usesDisk(record.status), let state = diskState(for: record), state.isRemovable, !state.isMounted {
                    markWaiting(id, DiskWait(reason: .diskMissing, volume: state.volume, since: clock()))
                    break
                }
                checkUnlistedAria2Download(id)
            case .rclone:
                break
            }
        }
        rebuildTransfers(live: live)
        flushFinishedBatches()
        if settings.removeFinishedSeeding, !finishedSeeding.isEmpty {
            removeFinishedSeeding(transfers.filter { finishedSeeding.contains($0.id) })
        }
    }

    /// "Gönderim bitince listeden kaldır" (madde 16): torrent Transmission'dan `delete-local-data: false` ile kaldırılır,
    /// verisi yerinde kalır (karantina ve bildirim bitişte yapıldı).
    private func removeFinishedSeeding(_ chosen: [Transfer]) {
        guard let first = chosen.first else { return }
        remove(chosen, trashData: false)
        showToast(chosen.count == 1 ? settings.t(.toastSeedingFinishedRemoved, OpenSafety.visibleName(first.name))
                  : settings.t(.toastSeedingFinishedRemovedMany, chosen.count), systemImage: "checkmark.circle")
    }

    /// Kayıttan kalkan not (madde 447) görünen satırdan da kalkar: bir sonraki yenilemeyi beklemez.
    func clearVisibleNote(_ note: TransferNote, of id: TransferID) {
        guard let index = transfers.firstIndex(where: { $0.id == id }), transfers[index].noteKey == note else { return }
        transfers[index].noteKey = nil
    }

    /// `rebuildTransfers`'ın okuduğu her şey (madde 530): kayıtlar (`recordsRevision`), canlı aktarımlar, motor durumları
    /// (`shownWithoutEngine` ve torrentlerin önceki satırları), rclone ilerlemesi, diskteki baytı gösterilen duraklatılmışlar
    /// ve kuyruk bekletmesinin notları. Listeyi etkileyen yeni bir girdi buraya da eklenmelidir.
    struct RebuildInputs: Equatable {
        var recordsRevision: UInt64
        var live: [TransferID: Transfer]
        var engineStates: [EngineKind: EngineState]
        var rcloneProgress: [TransferID: RcloneProgress]
        var pausedBytesOnDisk: Set<TransferID>
        var queueHeld: Bool
        var pausedForQueueHold: Set<TransferID>
        var startNowRcloneTransfers: Set<TransferID>
        /// Madde 520 (d), (f): klasör izni bekleyen kayıtların gösterilen notları (`accessNotes`).
        var accessNotes: [TransferID: TransferNote]
    }

    /// Listeyi kayıtlardan ve canlı aktarımlardan kurar. Madde 530: yenileme bunu iki kez çağırır (`merge`'de ve disk
    /// denetimlerinden sonra; aradaki adımlar kayıtları ve canlı aktarımları değiştirebilir) ve boşta her yenileme aynı listeyi
    /// yeniden kurardı. Girdiler ve liste son kurulduğundaki gibiyse sonuç aynı olacağından kurulmaz: aynı girdilerle
    /// kendi çıktısından kurulan liste yine o listedir (torrentlerin önceki satırlarına yazılanlar kayıttandır).
    func rebuildTransfers(live: [TransferID: Transfer] = [:]) {
        let inputs = RebuildInputs(recordsRevision: recordsRevision, live: live, engineStates: engineStates,
                                   rcloneProgress: rcloneProgress, pausedBytesOnDisk: pausedBytesOnDisk,
                                   queueHeld: settings.queueHeld, pausedForQueueHold: pausedForQueueHold,
                                   startNowRcloneTransfers: startNowRcloneTransfers, accessNotes: accessNotes())
        if rebuildMemo?.inputs != inputs || rebuildMemo?.result != transfers {
            buildTransfers(live: live, accessNotes: inputs.accessNotes)
            rebuildMemo = (inputs, transfers)
            rebuildCount += 1
        }
        if !selection.isEmpty {
            let shown = Set(transfers.map(\.id))
            if !selection.isSubset(of: shown) { selection.formIntersection(shown) }
        }
    }

    private func buildTransfers(live: [TransferID: Transfer], accessNotes: [TransferID: TransferNote]) {
        var result: [Transfer] = []
        // Transmission çalışırken listesi bu çağrıda yoksa (okuma zaman aşımına uğradı ya da çağıran canlı veri vermedi)
        // torrentlerin önceki satırları kalır: kaldırılan torrentin kaydı zaten silinmiştir. Yoksa bütün torrentler bir
        // yenileme boyunca listeden kalkar, "bitince" tetiği hepsini bitmiş sayar ve uyku engeli bırakılırdı.
        let shownTorrents = engineStates[.transmission]?.isRunning == true
            ? Dictionary(transfers.lazy.filter { $0.id.engine == .transmission }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        for (id, record) in records {
            if record.status == .stopped {
                // Motor bu aktarımı artık yürütmüyor; listede kaldırılana kadar kayıttan gösterilir.
                result.append(record.transfer)
            } else if var transfer = live[id] {
                transfer.addedAt = transfer.addedAt ?? record.addedAt
                transfer.finishedAt = transfer.finishedAt ?? record.finishedAt
                if transfer.source == nil { transfer.source = record.source }
                // aria2 hata 18'i (madde 474) uygulama macOS'a bağladıysa kaydın notu geçer.
                if transfer.status == .failed, transfer.noteKey == nil || record.note == .blockedByMacOS { transfer.noteKey = record.note }
                if transfer.noteKey == nil, record.note == .waitingForFolderAccess { transfer.noteKey = .waitingForFolderAccess }
                // Madde 532: sunucusunu bekleyen indirme duraklatılmışken nedenini söyler.
                if transfer.noteKey == nil, record.note == .waitingForServer, transfer.status == .paused { transfer.noteKey = .waitingForServer }
                // aria2 ve rclone etiket bilmez: etiketler kayıttadır (madde 21).
                if id.engine != .transmission { transfer.labels = record.labels }
                // Bitince yapılan doğrulama (madde 24) yalnızca kayıttadır.
                transfer.verification = record.verification
                // Madde 111: aria2 baytını bildirene kadar taşınan yarım dosyanın diskteki baytı.
                if transfer.completedBytes == 0, pausedBytesOnDisk.contains(id) {
                    transfer.completedBytes = record.completedBytes
                    transfer.totalBytes = transfer.totalBytes ?? record.totalBytes
                }
                if record.nameCheck != nil {
                    // Motor torrenti hazırlık klasöründe görür; gösterilen klasör hedeftir, dosya henüz yoktur.
                    transfer.directory = record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    transfer.localPath = nil
                }
                result.append(transfer)
            } else if id.engine == .rclone, let progress = rcloneProgress[id] {
                var transfer = record.transfer
                transfer.downloadSpeed = record.direction == .download ? progress.speed : 0
                transfer.uploadSpeed = record.direction == .upload ? progress.speed : 0
                transfer.etaSeconds = progress.eta
                result.append(transfer)
            } else if id.engine != .transmission || engineStates[.transmission]?.isRunning != true {
                // Madde 525: çöken ya da başlayamayan motorun satırı veri taşıyor görünmez.
                result.append(shownWithoutEngine(record))
            } else if let shown = shownTorrents[id] {
                result.append(shown)
            }
        }
        // Diski bekleyen ya da beklerken duraklatılan aktarım (madde 67): durum kayıttandır (motor duraklatılmış ya da disk
        // hatalı bildirir).
        for index in result.indices {
            guard let record = records[result[index].id] else { continue }
            if record.status == .waitingForDisk {
                result[index].status = .waitingForDisk
                result[index].diskWait = record.diskWait
            } else if record.note == .pausedWhileWaitingForDisk, record.status == .paused {
                result[index].status = .paused
                result[index].noteKey = .pausedWhileWaitingForDisk
            } else {
                continue
            }
            result[index].errorMessage = nil
            result[index].diskProblem = nil
            result[index].downloadSpeed = 0
            result[index].uploadSpeed = 0
            result[index].etaSeconds = nil
            result[index].completedBytes = record.completedBytes
            result[index].totalBytes = result[index].totalBytes ?? record.totalBytes
            if result[index].status == .waitingForDisk { result[index].noteKey = nil }
        }
        // Madde 520 (d), (f): klasör izni bekleyen satır neden beklediğini söyler (hiç verilmeyecek klasör, okuma izni).
        if !accessNotes.isEmpty {
            for index in result.indices where result[index].noteKey == .waitingForFolderAccess {
                if let note = accessNotes[result[index].id] { result[index].noteKey = note }
            }
        }
        // Kuyruk bekletiliyor (madde 105): bekletmenin duraklattıkları ve sıradaki rclone aktarımları bunu söyler.
        if settings.queueHeld {
            for index in result.indices where result[index].noteKey == nil {
                let id = result[index].id
                let held = pausedForQueueHold.contains(id) && result[index].status == .paused
                let waiting = id.engine == .rclone && result[index].status == .queued && !startNowRcloneTransfers.contains(id)
                if held || waiting { result[index].noteKey = .heldInQueue }
            }
        }
        // Listedeki sıra (madde 18): taşınan aktarımların yeri, öbürlerinin eklenme zamanı. Madde 530: anahtar satır başına bir
        // kez okunur ve yalnızca anahtarlar sıralanır (karşılaştırma başına iki kayıt araması ve büyük satırların yer
        // değiştirmesi sıralamanın neredeyse hepsiydi; sıra aynıdır).
        let order = result.indices.map { index in
            (key: records[result[index].id]?.queueKey ?? (result[index].addedAt ?? .distantPast).timeIntervalSince1970,
             id: result[index].id, index: index)
        }.sorted { ($0.key, $0.id) < ($1.key, $1.id) }
        result = order.map { result[$0.index] }
        if result != transfers { transfers = result }
        totalDownloadSpeed = transfers.map(\.downloadSpeed).saturatingSum()
        totalUploadSpeed = transfers.map(\.uploadSpeed).saturatingSum()
    }

    /// Bitişte: karantina (yalnızca bu oturumda ya da önceden bitmemiş görülen indirmeler), bildirim.
    func complete(_ record: inout TransferRecord, transfer: Transfer) {
        if record.direction == .download, record.sawIncomplete, !record.quarantined,
           let path = transfer.localPath ?? record.localPath.map({ URL(fileURLWithPath: $0) }) {
            let origin = record.source
            let opens = record.openWhenDone
            // Madde 127: biten bağlantı ve torrent Finder'da gösterilir (açılacaksa gösterilmez; sunucudan indirmeler değil).
            let reveals = settings.revealAfterDownload && !opens && record.id.engine != .rclone
            // "İndirince aç" ve bildirimdeki Aç (madde 68): dosya ancak karantinaya alındıktan sonra açılır.
            let id = record.id
            // Madde 456: aria2 aynı adlı bir dosya bulduğu için başka adla kaydettiyse (`ad.1.uzantı`) özgünüyle
            // karşılaştırılır (boyut, sonra SHA-256; ana iş parçacığının dışında); aynıysa yeni kopyanın Çöp Sepeti'ne
            // taşınması sunulur.
            let original = record.id.engine == .aria2 && transfer.files.count <= 1
                ? record.source.flatMap(DuplicateLinks.fileName(of:))
                    .flatMap { DuplicateLinks.autoRenamedOriginal(name: path.lastPathComponent, expected: $0) }
                    .map { path.deletingLastPathComponent().appendingPathComponent($0) }
                : nil
            // Madde 505: önceki hâli kayıtlı sunucu klasör indirmesinde yalnızca indirmenin getirdikleri (klasör yoktuysa
            // bütünü); önceden duran dosyalara dokunulmaz. Yeniden başlarken başlayan karantina önce beklenir.
            let before = Self.isFolderDownload(record) ? syncSnapshots.removeValue(forKey: id) : nil
            let received = before.flatMap { $0.root.standardizedFileURL.path == path.standardizedFileURL.path ? $0 : nil }
            let previous = before == nil ? nil : quarantineTasks[id]
            let store = runBeforeStates
            // Madde 501: eşitlenen klasöre geri yüklenen sunucu yedeği geri yükleme anının tarihini alır (madde 494).
            let marksRestored = restoredIntoSyncFolder.remove(id) != nil
            // Madde 520 (e): aria2 ya da rclone indirmesinin öğesi, üst klasörü gerçek yoluyla kaydın klasörünün içinde değilse
            // (klasöre konan bir bağlantı) bu indirmenin değildir: işaretlenmez, açılmaz, gösterilmez, Çöp Sepeti'ne taşınması
            // sunulmaz.
            let folder = record.id.engine != .transmission
                ? record.directory.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) } : nil
            quarantineTasks[id] = Task.detached(priority: .utility) { [weak self] in
                await previous?.value
                guard folder.map({ ReportedPath.staysInsideResolved(path, folder: $0) }) ?? true else {
                    await MainActor.run { _ = self?.quarantineTasks.removeValue(forKey: id) }
                    return
                }
                if marksRestored { SyncBackupRestore.markRestored(path) }
                if let received {
                    let after = LocalFolderSnapshot.take(received.root)
                    for item in Self.receivedItems(before: received, after: after, sync: false) {
                        DownloadQuarantine.apply(to: item, agent: "Descarcator", origin: origin)
                    }
                } else {
                    DownloadQuarantine.apply(to: path, agent: "Descarcator", origin: origin)
                }
                if before != nil { store.remove(for: id) }
                await MainActor.run { _ = self?.quarantineTasks.removeValue(forKey: id) }
                if opens { await self?.openAfterDownload(path) }
                if reveals { await self?.revealAfterDownload(path) }
                if let original, IdenticalCopy.compare(path, original) == .identical {
                    await self?.offerTrashingIdenticalCopy(path, original: original, directory: path.deletingLastPathComponent())
                }
            }
            record.quarantined = true
        }
        // Çöp Sepeti denetimi için en üstteki öğenin inode'u (madde 480).
        recordTopItemInode(&record)
        // "Arşivleri çıkar" (madde 70): karantina işaretlemesinden sonra, bir kez.
        if let path = transfer.localPath ?? record.localPath.map({ URL(fileURLWithPath: $0) }) { scheduleAutoExtract(&record, path: path) }
        // Eklerken verilen özet (madde 69): aria2 indirmeyi ancak özet uyunca "complete" yapar (uymazsa hata 32).
        if record.id.engine == .aria2, let expected = record.expectedChecksum {
            record.verification = .expectedChecksumMatched(expected.algorithm.rawValue)
        }
        if !record.notified {
            record.notified = true
            logTransferFinished(record)
            // Geçmiş (madde 72): bir kez, bildirimle birlikte (gönderimin durup başlaması yeni kayıt değildir).
            recordHistory(record, result: .completed)
            // Madde 535: birlikte başlatılanların bildirimi, öbekte süren aktarım kalmayınca tek bildirim olarak gider.
            if let batch = transferBatches[record.id] {
                heldBatchFinishes[batch, default: []].append(record)
            } else {
                notifyFinished(record)
            }
        }
        // Bitince doğrulama (madde 24): yalnızca bu oturumda indirilmiş veri, bir kez (onarılan torrent bir kez daha).
        if settings.verifyAfterDownload, shouldVerify(record) { startVerification(&record) }
        // Madde 114: doğrulanan yüklemenin kaynağı Çöp Sepeti'ne (yalnızca özet aynıysa).
        startUploadTrashIfVerified(&record)
    }

    /// - Parameter diskProblem: Motorun bildirdiği disk sorunu (geçmişteki hata türü için; aria2 bunu iletide değil kodda verir).
    func notifyFailure(_ record: TransferRecord, diskProblem: DiskProblem? = nil) {
        logTransferFailed(record)
        recordHistory(record, result: .failed, failure: TransferHistory.failure(of: record, problem: diskProblem))
        // Yeniden Dene (madde 68) yalnızca satırın da Yeniden Dene gösterdiği aktarımlarda; tıklanınca yeniden denetlenir.
        let retryable = record.status == .failed && Self.canResume(record.transfer)
        // macOS klasöre yazdırmadı (madde 447): bildirim bunu söyler, Gizlilik ayarlarını açar ve Yeniden Dene sunar.
        if record.note == .blockedByMacOS, retryable {
            notify(title: settings.t(.notifyFailedTitle), body: OpenSafety.visibleName(record.name) + "\n" + settings.note(.blockedByMacOS),
                   id: record.id, category: NotificationActions.blockedCategory)
            return
        }
        // Kaynağı diski yokken değişen yükleme (madde 67): bildirim nedenini de söyler.
        let reason = record.note == .uploadSourceChanged ? "\n" + settings.note(.uploadSourceChanged) : ""
        notify(title: settings.t(.notifyFailedTitle), body: OpenSafety.visibleName(record.name) + reason, id: record.id,
               category: retryable ? NotificationActions.failedCategory : nil)
    }

    func saveRecords(force: Bool = false) {
        guard recordsDirty || force else { return }
        // İlerleme her saniye değişir; dosya en çok 5 saniyede bir yazılır (durum değişimleri de bu aralıkta kalır).
        guard force || clock().timeIntervalSince(lastSave) >= Self.saveSpacing else { return }
        do {
            let saved = Self.inSaveOrder(recordsToSave())
            // Aynı seri kuyrukta, bekleyerek: yenilemenin süren arka plan yazması önce biter (dosyaya sırayla yazılır).
            try saveQueue.sync { [store] in try store.save(saved) }
            recordsDirty = false
            lastSave = clock()
        } catch {
            showToast(settings.t(.errorSaveFailed), systemImage: "exclamationmark.triangle")
        }
    }

    /// Yenilemenin kaydetmesi (madde 530): `saveRecords()` ile aynı koşullar (değiştiyse, en çok 5 saniyede bir), aynı dosya,
    /// aynı hata bildirimi; sıralama, kodlama ve yazma ana aktörün dışındadır (2.000 kayıtta işin neredeyse hepsi). Yenileme
    /// yazmanın bitmesini bekler: döndüğünde dosya disktedir. Kayıtların o anki hâli beklemeden önce alınır; beklerken
    /// değişenler `recordsDirty`'yi yeniden kurar ve sonraki aralıkta yazılır. Beklerken gelen zorla kaydetme aynı kuyrukta
    /// bu yazmayı bekler, yani eski hâl yenisinin üzerine yazılamaz. Yazılamazsa eskisi gibi: kayıtlar "değişti" kalır,
    /// sonraki yenilemede yeniden denenir ve söylenir.
    func saveRecordsInBackground() async {
        guard recordsDirty, clock().timeIntervalSince(lastSave) >= Self.saveSpacing else { return }
        let snapshot = recordsToSave()
        let previousSave = lastSave
        recordsDirty = false
        lastSave = clock()
        let failed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            saveQueue.async { [store] in
                continuation.resume(returning: (try? store.save(Self.inSaveOrder(snapshot))) == nil)
            }
        }
        guard failed else { return }
        recordsDirty = true
        lastSave = previousSave
        showToast(settings.t(.errorSaveFailed), systemImage: "exclamationmark.triangle")
    }

    /// Testler: son yazmanın zamanı unutulur (5 saniyelik aralık beklenmez).
    func forgetLastSaveForTests() { lastSave = .distantPast }

    /// Dosyaya yazılacak kayıtlar (sırasız).
    private func recordsToSave() -> [TransferRecord] {
        // Pil beklemesinin duraklattıkları kayıtlarla saklanır (madde 476); tek kaynak `pausedForBattery`'dir.
        let held = pausedForBattery
        let queueHeld = pausedForQueueHold
        // Sürüklenen dosyaların geçici aktarımları (madde 457) kaydedilmez: söz uygulamayla biter.
        return records.values.filter { !filePromiseTransfers.contains($0.id) }.map { record in
            var record = record
            record.pausedForBattery = held.contains(record.id)
            record.pausedForQueueHold = queueHeld.contains(record.id)
            return record
        }
    }

    /// Dosyadaki sıra: eklenme zamanı, sonra kimlik. Madde 530: yalnızca anahtarlar sıralanır (büyük kayıtların yer
    /// değiştirmesi ve karşılaştırma başına iki anahtar okuması sıralamanın yarısıydı); kimlikler tekil olduğundan sıra
    /// kayıtların kendisini sıralamakla aynıdır.
    nonisolated static func inSaveOrder(_ records: [TransferRecord]) -> [TransferRecord] {
        records.indices.map { (addedAt: records[$0].addedAt, id: records[$0].id, index: $0) }
            .sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
            .map { records[$0.index] }
    }

    /// Veri taşıyan aktarımlar uyku engelini tutar (sırada bekleyen ve gönderilen torrentler tutmaz), Dock güncellenir.
    /// Çıkarken süren son yenileme engeli yeniden almaz.
    func updateActivity() {
        if !isTerminating {
            updateSleepGuard()
            updateBatteryHold()
            updateQueueHold()
            checkSchedules()
        }
        onActivityChange?()
    }

    // MARK: rclone işleri

    struct RcloneProgress: Equatable {
        var speed: Int64
        var eta: Int?
    }

    var rcloneProgress: [TransferID: RcloneProgress] = [:]
    /// Eski işi durdurulmakta olan rclone aktarımları; iş bitmeden yeniden başlatılmaz. rclone yarım dosya adını kaynaktan
    /// ve hedeften türetir (`<ad>.<crc32>.partial`): durdurulan iş kendi yarım dosyasını silerken aynı adla yazmaya
    /// başlayan yeni işin dosyasını da silerdi ("chtimes … .partial: no such file or directory").
    /// Değer, aynı aktarım için süren durdurma sayısıdır (hızlı duraklat/sürdür/duraklat üst üste binebilir).
    @ObservationIgnored private var stoppingRcloneTransfers: [TransferID: Int] = [:]
    /// Başlatma çağrısı beklenen rclone aktarımları (iş kimliği henüz bilinmiyor).
    @ObservationIgnored private var startingRcloneTransfers: Set<TransferID> = []
    /// "Hemen Sürdür" denen, sıranın sınırına bakılmadan başlatılacak rclone aktarımları (madde 18).
    @ObservationIgnored var startNowRcloneTransfers: Set<TransferID> = []
    /// Sunucusunun reddettiği için bekleyen aria2 indirmeleri (madde 532): sunucuda uygulamanın başka aktarımı kalmayınca
    /// sürdürülür. Sayaçta yer olmadığı için bekleyenler (madde 533) burada yoktur; onlar yer açılınca sürer.
    @ObservationIgnored var aria2RefusedByServer: Set<TransferID> = []
    /// Madde 535: birlikte başlatılan aktarımların (bir sürükleme, bir seçim, Bağlantı Ekle'nin bir listesi) ortak kimliği;
    /// bitişleri tek bildirimle haber verilir (`flushFinishedBatches`). Yalnızca bu oturumda tutulur: yeniden açılıştan sonra
    /// biten aktarım kendi bildirimini gönderir.
    @ObservationIgnored var transferBatches: [TransferID: UUID] = [:]
    /// Eşzamanlı bir başlatma döngüsü sürerken eklenen kayıtlar bu kimliği alır (`insertRecord`).
    @ObservationIgnored var currentTransferBatch: UUID?
    /// Bitmiş ama öbekteki öteki aktarımlar sürdüğü için bildirimi bekleyen kayıtlar.
    @ObservationIgnored var heldBatchFinishes: [UUID: [TransferRecord]] = [:]
    /// Durdurma isteğinden sonra beklenen sürede bitmeyen rclone işleri ve kullandıkları bağlantılar: bitene kadar bu
    /// bağlantılar meşgul sayılır (arka uç erken bırakılırsa işin bağlantısı boşta kalma süresi dolana kadar açık kalırdı).
    @ObservationIgnored private var lingeringJobs: [Int: [String]] = [:]

    /// - Parameter only: Yalnızca bu işler okunur (çıkışta `job/list`'in artık sürmüyor dediği işler, madde 153).
    /// - Parameter timeout: Her çağrının en çok bekleyeceği süre (çıkışta kısa).
    func refreshRcloneJobs(_ client: RcloneClient, only: Set<Int>? = nil, timeout: TimeInterval = 15) async {
        for (id, record) in records where id.engine == .rclone && record.status.isActive && !filePromiseTransfers.contains(id) {
            guard let job = record.rclone?.jobID, only?.contains(job) != false else { continue }
            let status = try? await client.jobStatus(job, timeout: timeout)
            let stats = try? await client.stats(job: job, timeout: timeout)
            // Beklerken aktarım duraklatıldı, kaldırıldı ya da yeniden başlatıldıysa bu iş artık onun değildir.
            guard records[id]?.rclone?.jobID == job, records[id]?.status.isActive == true else { continue }
            guard let status else {
                records[id]?.status = .paused
                records[id]?.note = .interrupted
                records[id]?.rclone?.jobID = nil
                rcloneProgress[id] = nil
                recordsDirty = true
                continue
            }
            if let stats {
                records[id]?.completedBytes = stats.bytes
                if let total = stats.totalBytes { records[id]?.totalBytes = max(total, stats.bytes) }
                rcloneProgress[id] = RcloneProgress(speed: status.finished ? 0 : stats.speed, eta: status.finished ? nil : stats.eta)
            }
            // Madde 501: rclone yalnızca son 100 bitmiş aktarımı tutar; eşitleme çalışmasınınkiler sürerken biriktirilir.
            if !status.finished, !isTerminating, let run = record.rclone?.sync {
                await collectSyncTransfers(id, run: run, job: job, client: client, timeout: timeout)
            }
            if status.finished {
                rcloneProgress[id] = nil
                records[id]?.rclone?.jobID = nil
                // Klasör eşitlemesinin çalışması (madde 31): özet, çiftin durumu, karantina.
                if let run = record.rclone?.sync {
                    await finishSyncRun(id, run: run, status: status, stats: stats, client: client, job: job)
                    recordsDirty = true
                    continue
                }
                if status.success {
                    records[id]?.status = .completed
                    records[id]?.note = nil
                    records[id]?.finishedAt = Date()
                    if let total = records[id]?.totalBytes { records[id]?.completedBytes = total }
                    if var updated = records[id] {
                        complete(&updated, transfer: updated.transfer)
                        records[id] = updated
                    }
                    // Çıkarken tarayıcı yeniden okunmaz (sunucunun listesi çıkışı bekletmesin).
                    // Saklama kuralı (madde 100): önceki sürümü saklanan dosya yüklemesinden sonra (onay verilen sunucuda).
                    if record.direction == .upload, !isTerminating, let spec = record.rclone { pruneVersionsAfterUpload(spec) }
                    // Madde 410: rclone bu yüklemenin önceki bir çalışması sürerken öldü; hedef klasöre bir kez bakılır.
                    if record.direction == .upload, !isTerminating, records[id]?.rclone?.killed == true {
                        Task { await checkKilledUploadPartials(id) }
                    }
                    if record.direction == .upload, !isTerminating, let fs = record.rclone?.dstFs.prefix(while: { $0 != ":" }).appending(":") {
                        for session in browserSessions where session.browser?.remote.fs == fs { await reloadBrowser(in: session) }
                    }
                } else {
                    let problem = DiskProblem.rclone(message: status.error)
                    // Yer beklemesinden az önce süren aktarım yine "yer yok" dedi (madde 137): bekleme değil hata.
                    let again = failsForSpaceAgain(id, problem: problem)
                    if !again, let current = records[id], let wait = diskWaitForFailure(current, problem: problem, completed: current.completedBytes) {
                        // Disk çıkarıldı ya da doldu (madde 67): hata değil bekleme; disk gelince ya da yer açılınca sıraya girer.
                        markWaiting(id, wait)
                    } else {
                        records[id]?.status = .failed
                        records[id]?.errorMessage = status.error
                        if again {
                            records[id]?.note = .noSpaceDespiteFreeSpace
                        } else if let current = records[id], isBlockedByMacOS(current, message: status.error) {
                            records[id]?.note = .blockedByMacOS
                        }
                        // Madde 505: hatalı sunucu klasör indirmesi `complete()`'e varmaz; gelenler şimdi karantinaya alınır
                        // (önceki hâl Yeniden Dene için kalır).
                        quarantineEndedRun(id, keep: true)
                        if let updated = records[id] { notifyFailure(updated) }
                    }
                }
                recordsDirty = true
            }
        }
    }

    /// rclone işini durdurur ve gerçekten bitene kadar bekler (en çok 30 sn): sürdürülünce yeni iş aynı yarım dosyaya
    /// yazar. Beklerken aktarım `stoppingRcloneTransfers`'ta tutulur, sıradan başlatılmaz.
    /// - Parameter registered: Durdurma `stoppingRcloneTransfers`'a çağıran tarafından zaten yazıldı (eşzamanlı olarak).
    func stopRcloneJob(_ job: Int, for id: TransferID, registered: Bool = false) async {
        if !registered { stoppingRcloneTransfers[id, default: 0] += 1 }
        defer {
            let remaining = (stoppingRcloneTransfers[id] ?? 1) - 1
            stoppingRcloneTransfers[id] = remaining > 0 ? remaining : nil
        }
        guard let client = await rclone.client else { return }
        try? await client.stopJob(job)
        for _ in 0..<300 {
            if (try? await client.jobStatus(job))?.finished != false { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let spec = records[id]?.rclone { lingeringJobs[job] = remoteNames(of: spec) }
    }

    /// Başlatma çağrısı dönünce yeni işin kimliği kayda yazılır mı: yalnızca başlatıcının yazdığı durum (`downloading`,
    /// `uploading`) sürüyorsa. Madde 529: çağrı beklenirken duraklatılıp yeniden sürdürülen aktarım `queued`'dur (etkin
    /// sayılır); iş kimliği sıradaki kayda yazılsaydı sonraki yenileme onu yeniden başlatır, iki iş aynı yarım dosyaya
    /// yazardı. Böyle bir iş de durdurulur; aktarım iş bitince sıradan başlar.
    static func keepsStartedRcloneJob(_ status: TransferStatus?) -> Bool {
        status == .downloading || status == .uploading
    }

    private func startQueuedRcloneTransfers() async {
        // Kum havuzu için yeniden başlatılırken iş başlatılmaz (durdurulan rcd işi keserdi).
        guard engineStates[.rclone]?.isRunning == true, !sandboxRestarts.contains(.rclone), let client = await rclone.client else { return }
        // Madde 531: işi süren aktarımlar FTP sunucusunun bağlantı kuyruğundaki yerlerini tutar; ötekilerinki bırakılır.
        await rclone.queue.retainTransfers(Set(records.values.filter { $0.id.engine == .rclone && Self.keepsStartedRcloneJob($0.status) }
            .map(\.id.native)))
        let running = records.values.filter { $0.id.engine == .rclone && $0.status.isActive && $0.status != .queued }.count
        // Pil kritik seviyede (madde 445): sıradan yeni aktarım başlamaz; kullanıcının sürdürdükleri "Hemen Sürdür" gibi başlar.
        // Kuyruk bekletiliyor (madde 105): pil beklemesi gibi.
        var slots = batteryHold || settings.queueHeld ? 0 : settings.maxActiveDownloads - running
        // "Hemen Sürdür" (madde 18): sırayı ve sınırı beklemeden başlar.
        startNowRcloneTransfers = startNowRcloneTransfers.filter { records[$0]?.status == .queued }
        guard slots > 0 || !startNowRcloneTransfers.isEmpty else { return }
        // Eski işi hâlâ duran aktarım sırada bekler; bir sonraki yenilemede başlatılır. Listedeki sırayla başlarlar.
        let queued = records.values.filter { $0.id.engine == .rclone && $0.status == .queued && stoppingRcloneTransfers[$0.id] == nil }
            .sorted { ($0.queueKey, $0.id) < ($1.queueKey, $1.id) }
        for record in queued where slots > 0 || startNowRcloneTransfers.contains(record.id) {
            guard var spec = record.rclone else { continue }
            // Aktarımın kendi hız sınırı (madde 112) işin `_config`'ine girer.
            spec.speedLimitKB = record.speedLimitKB
            // Eşitlemenin yerel klasörünün diski takılı değil (madde 99): başlamaz, bekler.
            if let run = spec.sync, let pair = syncPair(run.pairID), let wait = syncDiskWait(pair) {
                markWaiting(record.id, wait)
                continue
            }
            // Madde 410: diski yarıda giden taban çizgisi kendiliğinden yeniden `--resync` yapmaz (Sürdür ya da Yeniden Dene ile de).
            if let run = spec.sync, run.mustCompareBeforeResuming {
                failInterruptedBaseline(record.id, run: run)
                continue
            }
            // Kum havuzu klasöre henüz yazdırmıyor: rclone boşalınca yeniden başlatılır (`reconcileSandboxGrants`).
            if waitsForFolderAccess(record) {
                if records[record.id]?.note != .waitingForFolderAccess {
                    records[record.id]?.note = .waitingForFolderAccess
                    recordsDirty = true
                }
                continue
            }
            // Madde 531: FTP sunucusunda yer yoksa (IP başına bağlantı sınırı) aktarım sırada kalır; "Hemen Sürdür" de bekler.
            guard await rclone.queue.tryBegin(transfer: record.id.native, spec.serverRequest),
                  records[record.id]?.status == .queued else { continue }
            // Başlatma çağrısı beklenirken kayıt artık sırada değildir (başka bir geçiş onu yeniden başlatmasın).
            records[record.id]?.status = record.direction == .upload ? .uploading : .downloading
            records[record.id]?.sawIncomplete = true
            // Madde 67: kaynağın diski giderse yükleme ancak aynı dosyayla sürer; dosyanın bu başlatmadaki izi.
            stampUploadSource(record.id)
            if startNowRcloneTransfers.remove(record.id) == nil { slots -= 1 }
            startingRcloneTransfers.insert(record.id)
            defer { startingRcloneTransfers.remove(record.id) }
            // Madde 522: aynı ad sorusu sıraya girerken soruldu (yüklemede tarayıcının listesiyle); ilk başlatmada hedef yeniden
            // denetlenir: o arada başka bir istemcinin ya da uygulamanın koyduğu öğenin üzerine yazılmaz.
            if Self.rechecksTarget(record) {
                if record.direction == .download {
                    recheckDownloadTarget(record.id, spec: &spec)
                } else if await !recheckUploadTarget(record.id, spec: &spec, client: client) {
                    continue
                }
            }
            // Madde 370: eşitlemenin yerel klasöründe kalmış rclone yarım dosyaları her başlatmada yeniden bulunur ve
            // eşitlemenin dışında tutulur (sunucuya kopyalanmaz).
            if let run = spec.sync, var pair = syncPair(run.pairID) {
                pair.localPath = run.localPath
                let leftovers = await syncLeftoverPartials(pair)
                spec.sync?.leftoverPartials = leftovers.isEmpty ? nil : leftovers
                records[record.id]?.rclone?.sync?.leftoverPartials = spec.sync?.leftoverPartials
                // rclone'un tırnağını (U+201B) taşıyan yerel adlar her başlatmada yeniden bulunur, dışlanır ve söylenir.
                let quoted = await syncQuoteNames(pair, symlinks: run.symlinks)
                spec.sync?.quoteNames = quoted.isEmpty ? nil : quoted
                records[record.id]?.rclone?.sync?.quoteNames = spec.sync?.quoteNames
                announceSyncQuoteNames(run.pairID, quoted)
                // Madde 410: çift sıraya girdikten sonra öldürülmüş bir çalışma gördüyse bu çalışma da yarım dosyaları dışlar.
                if pair.excludesServerPartials, run.mode != .upload {
                    spec.sync?.excludesServerPartials = true
                    records[record.id]?.rclone?.sync?.excludesServerPartials = true
                }
                // Madde 500: açılışta ya da Sürdür ile yeniden başlayan çalışmanın klasör hâli bellekte yoktur (yalnızca
                // sıraya girerken alınır); sunucudan gelecek dosyalar bitince karantinaya alınsın diye başlamadan alınır.
                // Madde 505: önce diske yazılan önceki hâl okunur (çıkıştan önce gelen dosyalar hemen karantinaya alınır).
                // Madde 526: ilk başlatmada (kayıt bitmemiş hâlde hiç görülmedi) hâl yeniden alınır: sırada, diskini ya da
                // iznini beklerken kullanıcının klasöre koyduğu dosyalar çalışmanın getirdiği sayılmaz (karantina, geri alma).
                if run.mode != .upload, !record.sawIncomplete {
                    await recordBeforeState(record.id, root: pair.localURL)
                } else if run.mode != .upload {
                    let restored = await restoreBeforeState(record.id, sync: true, origin: run.remoteFs)
                    if !restored { await recordBeforeState(record.id, root: pair.localURL) }
                }
            }
            // Madde 505: sunucu klasör indirmesinin hedefinin hâli ilk başlatmada alınır (henüz bir şey gelmemişken);
            // yeniden başlayan indirme diskteki hâli okur. Hâli olmayan eski kayıt bitince bugünkü gibi bütün klasörü işaretler.
            if Self.isFolderDownload(record), let target = records[record.id]?.localPath {
                let restored = await restoreBeforeState(record.id, sync: false, origin: record.source)
                if !restored, record.completedBytes == 0 {
                    await recordBeforeState(record.id, root: URL(fileURLWithPath: target, isDirectory: true))
                }
            }
            do {
                // Klasörün içindeki korunan yerler ve kişisel dosyaların ikinci adları (madde 90–91) dışarıda kalır;
                // aktarımın satırı ve ayrıntısı bunu söyler.
                let check = await protectedContents(of: spec, direction: record.direction)
                // Madde 449: yalnızca iCloud'da duran öğeler motor başlamadan bir kez sorulur; yanıta kadar aktarım
                // duraklatılmış bekler (Vazgeç hiçbir şey başlatmaz). Yanıttan sonra hâlâ iCloud'da olanlar motora hiç
                // verilmez: klasörde köke bağlı kurallarla dışarıda kalır, tek dosya başlamaz.
                let icloud = check?.datalessItems ?? []
                if !icloud.isEmpty, let check, records[record.id] != nil {
                    // Madde 478: çift için "Dışarıda Bırak" hatırlandıysa sorulmaz (zamanlanmış çalışmalar her seferinde
                    // durmaz); yanıt bu çalışmanın kaydına da yazılır.
                    if spec.datalessAnswered != true, let run = spec.sync, syncPair(run.pairID)?.iCloudOnly == .leaveOut {
                        spec.datalessAnswered = true
                        records[record.id]?.rclone?.datalessAnswered = true
                        recordsDirty = true
                    }
                    if spec.datalessAnswered != true {
                        records[record.id]?.status = .paused
                        recordsDirty = true
                        askAboutDataless(record.id, check: check)
                        continue
                    }
                    if spec.sync == nil, !spec.isDirectory {
                        records[record.id]?.status = .failed
                        records[record.id]?.errorMessage = settings.t(.datalessStillInICloud, icloud.count)
                        recordsDirty = true
                        continue
                    }
                    appLog.info(.transfer, "Left out \(icloud.count) item(s) that are only in iCloud")
                }
                if records[record.id] != nil, records[record.id]?.rclone?.leftOutDataless ?? [] != icloud {
                    records[record.id]?.rclone?.leftOutDataless = icloud.isEmpty ? nil : icloud
                }
                let leftOut = check?.leftOut ?? []
                if records[record.id] != nil, records[record.id]?.leftOut ?? [] != leftOut {
                    records[record.id]?.leftOut = leftOut.isEmpty ? nil : leftOut
                }
                if !leftOut.isEmpty {
                    appLog.info(.transfer, "Left out \(leftOut.count) item(s) the rclone sandbox protects (personal-data folders or second names of personal files)")
                }
                // Madde 103: klasör yüklemesinin sembolik bağ seçeneği ilk başlatmada ayardan yazılır; atlananlar sayılır.
                if record.direction == .upload, spec.isDirectory, spec.sync == nil {
                    if spec.symlinks == nil { spec.symlinks = settings.uploadSymlinks }
                    if spec.symlinks == .skip {
                        let root = spec.srcFs
                        let patterns = settings.activeTransferExclusions
                        let links = await Task.detached(priority: .utility) { SymlinkMode.count(under: root, excluding: patterns) }.value
                        spec.skippedLinks = links > 0 ? links : nil
                        if links > 0 { appLog.info(.transfer, "Folder upload: \(links) symbolic link(s) skipped") }
                    }
                    if records[record.id] != nil {
                        records[record.id]?.rclone?.symlinks = spec.symlinks
                        records[record.id]?.rclone?.skippedLinks = spec.skippedLinks
                    }
                    // Madde 67: kaynağın diski giderse klasör yüklemesi ancak aynı ağaçla sürer; bu başlatmadaki izi.
                    await stampUploadFolder(record.id)
                }
                // Madde 390: FAT ya da exFAT'e inen sunucu klasörünün içindeki adlar (ilk başlatmada karar verilir).
                if record.direction == .download, spec.isDirectory, spec.sync == nil, spec.portableNames == nil {
                    spec.portableNames = await portableNamesForDownload(spec)
                    if records[record.id] != nil { records[record.id]?.rclone?.portableNames = spec.portableNames }
                    if spec.portableNames == true { appLog.info(.transfer, "Folder download onto FAT or exFAT: names as Windows-safe look-alikes") }
                }
                // Madde 420: eşitlemenin adları her çalışmadan önce denetlenir.
                if let run = spec.sync, let pair = syncPair(run.pairID) {
                    switch await portableNamesDecision(pair, run: run) {
                    case .off:
                        spec.sync?.portableNames = nil
                    case .on:
                        spec.sync?.portableNames = true
                    case .switchOn:
                        spec.sync?.portableNames = true
                        updatePair(pair.id) { $0.portableNames = true }
                        appLog.info(.transfer, "Folder sync onto FAT or exFAT: names as Windows-safe look-alikes from now on")
                    case .refuse(let name):
                        let message = settings.t(.syncPortablePlainName, OpenSafety.visibleName(name))
                        records[record.id]?.status = .failed
                        records[record.id]?.errorMessage = message
                        updatePair(pair.id) { $0.lastError = message }
                        recordsDirty = true
                        appLog.info(.transfer, "Folder sync did not start: a plain non-portable name in a look-alike folder")
                        continue
                    }
                    if records[record.id] != nil { records[record.id]?.rclone?.sync?.portableNames = spec.sync?.portableNames }
                }
                // Madde 103: izlenen bağlar arasında döngü varsa (rclone onu fark etmez, ölçüldü) aktarım başlamaz.
                if let root = Self.followedRoot(of: spec, direction: record.direction) {
                    let patterns = settings.activeTransferExclusions
                    if let loop = await Task.detached(priority: .utility, operation: { SymlinkMode.loop(under: root, excluding: patterns) }).value {
                        let message = settings.t(.symlinkLoopError, OpenSafety.visibleName(loop))
                        records[record.id]?.status = .failed
                        records[record.id]?.errorMessage = message
                        if let run = spec.sync { updatePair(run.pairID) { $0.lastError = message } }
                        recordsDirty = true
                        appLog.info(.transfer, "Follow refused: a symbolic link loops back to one of its folders")
                        continue
                    }
                }
                if let run = spec.sync {
                    // Madde 410: öldürülen çalışmanın bayat bisync kilidi (yalnızca çiftin kendi kilit dosyası).
                    if run.mode == .twoWay { await removeKilledRunLock(run, client: client, starting: record.id) }
                    // Madde 501: sunucuda geri alma için çalışmadan önceki klasörler (sürdürmede ilk liste kalır).
                    if run.mode != .download, syncServerFoldersBefore.index(forKey: record.id) == nil {
                        syncServerFoldersBefore.updateValue(try? await client.serverFolders(of: run), forKey: record.id)
                    }
                }
                // Madde 502: benzer adlı çiftte kurallar rclone'un adlarıyla yazılır.
                let job = try await spec.start(with: client, exclusions: settings.activeTransferExclusions,
                                               protectedRules: check?.excludeRules(standardNames: spec.sync?.portableNames == true) ?? [])
                guard records[record.id] != nil else {
                    // Başlarken listeden kaldırıldı.
                    try? await client.stopJob(job)
                    continue
                }
                guard Self.keepsStartedRcloneJob(records[record.id]?.status) else {
                    // Başlatma beklenirken duraklatıldı (ör. "Duraklat ve Bağlantıyı Kes"): duraklatma iş kimliğini henüz
                    // bilmiyordu, iş durdurulmasa görünmeden sürerdi. Durdurma kaydı hemen yazılır: bu arada sürdürülen
                    // aktarım eski iş bitmeden yeniden başlamaz (aynı yarım dosya, bkz. reflexion 12).
                    stoppingRcloneTransfers[record.id, default: 0] += 1
                    let id = record.id
                    Task { await self.stopRcloneJob(job, for: id, registered: true) }
                    continue
                }
                records[record.id]?.rclone?.jobID = job
            } catch {
                records[record.id]?.status = .failed
                records[record.id]?.errorMessage = settings.engineError(error)
                syncServerFoldersBefore[record.id] = nil
            }
            recordsDirty = true
        }
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.filter { $0.id.engine != .rclone }.map { ($0.id, $0) }))
    }

    // MARK: - Ekleme

    /// Bağlantı Ekle komutu (menü, kısayol, araç çubuğu, menü çubuğu menüsü) ve pencereye yapıştırılan metin. Sayfa açıkken
    /// (madde 250) yeni bir sayfa yazılanın ve gelenlerin yerine geçmez: metinsiz komut pencereyi yalnızca öne getirir, panoya
    /// bakmaz; yapıştırılan metnin satırları açık sayfanın metninin sonuna eklenir (yinelenenler atlanır, sınırı aşanlar sayılır).
    func beginAddLinks(_ text: String = "") {
        presentMainWindow()
        if let request = addLinksRequest {
            guard !text.isEmpty else { return }
            let lines = String(text.prefix(LinkClassifier.maxLength)).split(whereSeparator: \.isNewline)
                .compactMap { LinkClassifier.classify(String($0))?.text }
            let merged = appendToAddLinks(lines, request: request)
            appLog.info(.transfer, "Add Links window was open: \(merged.added) pasted link(s) appended, \(merged.overLimit) over the limit")
            return
        }
        let clipboard = text.isEmpty ? pasteboardText() : text
        // Panodaki metin yalnızca bağlantı içeriyorsa önceden doldurulur.
        let prefill = LinkClassifier.classify(text: clipboard).allSatisfy { $0.kind != .unsupported } ? clipboard : text
        // Kenar çubuğunda bir etiket seçiliyse eklenenler o etiketi ve grubun klasörünü alır (madde 21).
        let label: String? = if case .label(let label) = sidebarSelection { label } else { nil }
        let labelFolder = downloadFolder(forLabel: label)
        addLinksRequest = AddLinksRequest(text: String(prefill.prefix(LinkClassifier.maxLength)),
                                          directory: labelFolder ?? settings.downloadDirectory, label: label, followsRules: labelFolder == nil)
    }

    /// Bağlantıları motorlara ekler. - Returns: Eklenemeyen satırlar.
    @discardableResult
    /// - Parameter labels: Eklenen aktarımların etiketleri (madde 21).
    /// - Parameter checksum: Beklenen özet (madde 69); yalnızca tek bir http, https ya da ftp bağlantısına verilir.
    /// - Parameter followsRules: `directory` varsayılan klasördür; indirme klasörü kuralları (madde 71) her bağlantı için onun
    ///   yerine geçebilir (seçilen klasörde ve etiketin klasöründe false).
    /// - Parameter referer: Kaynak sayfa (madde 518): eklenen her http, https ve ftp bağlantısının `Referer` başlığı.
    func add(_ links: [ClassifiedLink], directory: URL, labels: [String] = [], checksum: ExpectedChecksum? = nil,
             followsRules: Bool = false, referer: String? = nil) async -> [ClassifiedLink] {
        await addCounting(links, directory: directory, labels: labels, checksum: checksum, followsRules: followsRules,
                          referer: referer).failed
    }

    /// Bir eklemenin sonucu: eklenenler, zaten listede olanlar ve eklenemeyenler.
    struct AddSummary {
        var added = 0
        var duplicates = 0
        var failed: [ClassifiedLink] = []
    }

    /// `add` ile aynı; sonucu sayılarla verir (kestirmeler, madde 6). Madde 535: bu çağrının eklediği aktarımlar (birden
    /// çoksa) bir öbektir, bitişleri tek bildirimle haber verilir. Eklenenler, çağrıdan önce olmayan kayıtlardır: ekleme
    /// beklerken başka bir yoldan eklenen kayıt da öbeğe girebilir (yalnızca bildirimi öbekle birlikte gelir).
    func addCounting(_ links: [ClassifiedLink], directory: URL, labels: [String] = [], checksum: ExpectedChecksum? = nil,
                     followsRules: Bool = false, referer: String? = nil) async -> AddSummary {
        let known = Set(records.keys)
        let summary = await addLinksCounting(links, directory: directory, labels: labels, checksum: checksum, followsRules: followsRules,
                                             referer: referer)
        let added = records.keys.filter { !known.contains($0) }
        if added.count > 1 {
            let batch = UUID()
            for id in added { transferBatches[id] = batch }
        }
        return summary
    }

    private func addLinksCounting(_ links: [ClassifiedLink], directory: URL, labels: [String], checksum: ExpectedChecksum?,
                                  followsRules: Bool, referer: String?) async -> AddSummary {
        let labels = TransferLabels.normalized(labels)
        let referer = referer.flatMap(LinkReferer.validated)
        // Özet indirme başına bir aria2 seçeneğidir: birden çok bağlantıda hiçbirine verilmez (sayfa bunu eklemeden önce söyler).
        let checksum = links.count == 1 && links.first?.kind == .web ? checksum : nil
        var failed: [ClassifiedLink] = []
        var added = 0
        var duplicates = 0
        // Adı klasörde kullanılan ve yeni adla eklenen torrentler.
        var keptBoth: [NameCheckOutcome.Renamed] = []
        // Üst öğesi klasörde kullanıldığı için belgede yeni adla eklenen Metalink öğeleri (madde 441).
        var metalinkKeptBoth: [MetalinkNames.Rename] = []
        // FAT ve exFAT diskinde uygun adla inenler (madde 82) ve her klasörde bu eklemenin verdiği adlar.
        var diskRenamed: [NameCheckOutcome.Renamed] = []
        // FAT32'ye sığmadığı için seçimden çıkarılan dosyalar ve durdurulan torrentler (madde 202).
        var tooLarge: [String] = []
        var stoppedTooLarge: [String] = []
        var givenNames: [String: Set<String>] = [:]
        // İndirme klasörü kuralları (madde 71): http/https/ftp bağlantısı adresteki adla, Metalink dosyalarının adlarıyla
        // kendi klasörünü alır. Torrentlerin klasörünü ad denetimi dosya listesiyle seçer (`followsFolderRules`).
        let rulesApply = followsRules && settings.folderRulesEnabled && !settings.folderRules.isEmpty
        var metalinks: [Int: Data] = [:]
        // Adresi `.meta4` ya da `.metalink` ile biten web bağlantıları (madde 470): aria2 belgeyi kendisi açsaydı dosyalarını
        // var olan klasöre yazabilirdi. Belgeyi uygulama indirir ve yerel Metalink gibi ekler; indirilemezse bağlantı eklenmez.
        var remoteMetalinks = Set<Int>()
        var fetchErrors: [Int: Error] = [:]
        var targets: [Int: (folder: URL, rule: DownloadFolderRule?)] = [:]
        for (index, link) in links.enumerated() where link.kind == .web || link.kind == .metalinkFile {
            if link.kind == .metalinkFile {
                metalinks[index] = try? Self.readSmallFile(URL(fileURLWithPath: link.text))
            } else if RemoteMetalink.isMetalinkURL(link.text) {
                remoteMetalinks.insert(index)
                do {
                    // App Transport Security'nin engellediği düz http belgesini paketteki aria2 indirir (madde 470'ten önceki gibi).
                    let engine = engineInfos[.aria2].map {
                        RemoteMetalink.EngineFetch(executable: $0.url,
                                                   folder: aria2.stateDirectory.appendingPathComponent("metalink-fetch", isDirectory: true),
                                                   sandbox: sandboxSetup(for: .aria2))
                    }
                    metalinks[index] = try await RemoteMetalink.fetch(link.text, name: Self.metalinkDisplayName(link), proxy: engineProxy,
                                                                      maxBytes: Self.maxMetadataFileBytes, engine: engine, referer: referer)
                } catch {
                    fetchErrors[index] = error
                }
            }
            let rule = rulesApply ? folderRule(for: link, metalink: metalinks[index]) : nil
            targets[index] = (rule?.targetURL(at: clock()) ?? directory, rule)
        }
        // Madde 78: adresinde dosya adı olmayan bağlantıların (`/dl?id=7`) kuralı sunucunun verdiği adla seçilir. Ad,
        // kullanıcı Ekle'ye bastıktan sonra ve veri yazılmadan önce sorulur (HEAD; adı vermezse tek baytlık GET, madde 391);
        // yanıt vermeyen ya da adı vermeyen sunucuda bugünkü gibi varsayılan klasör kullanılır. Sorulan adlar FAT ve exFAT
        // denetiminde de kullanılır (aynı bağlantıya ikinci kez sorulmaz).
        var probedNames: [String: String] = [:]
        var probedLinks = Set<String>()
        if rulesApply {
            let asked = links.indices.filter {
                links[$0].kind == .web && !remoteMetalinks.contains($0) && targets[$0]?.rule == nil
                    && DownloadFolderRules.needsServerName(links[$0].text)
            }.prefix(DownloadFolderRules.maxServerNameProbes)
            if !asked.isEmpty {
                probedLinks = Set(asked.map { links[$0].text })
                probedNames = await ServerFileName.names(for: Array(probedLinks), proxy: engineProxy, engine: serverNameEngine,
                                                         referer: referer, load: serverNameLoad)
                for index in asked {
                    guard let name = probedNames[links[index].text], let rule = folderRule(forName: name) else { continue }
                    targets[index] = (rule.folderURL, rule)
                }
            }
        }
        // Kum havuzu klasöre henüz izin vermiyorsa (motor meşgul) aktarım duraklatılmış eklenir ve klasör izni bekler. Bütün
        // klasörler eklemeden önce istenir: motor ilk eklemeden sonra meşgul olurdu.
        var waits: [String: Bool] = [:]
        func waitKey(_ folder: URL, _ kind: EngineKind) -> String { kind.rawValue + "|" + folder.standardizedFileURL.path }
        for (index, link) in links.enumerated() {
            guard let kind = Self.engine(for: link.kind) else { continue }
            let folder = targets[index]?.folder ?? directory
            if waits[waitKey(folder, kind)] == nil { waits[waitKey(folder, kind)] = await !prepareFolderAccess(folder, for: kind) }
        }
        // Klasörün diski takılı değil (madde 67): indirme duraklatılmış eklenir ve diski bekler; disk gelince başlar.
        refreshDiskMounts()
        var diskWaits: [String: DiskWait?] = [:]
        func diskWait(for folder: URL) -> DiskWait? {
            let key = folder.standardizedFileURL.path
            if let known = diskWaits[key] { return known }
            let wait = missingDiskWait(for: folder)
            diskWaits[key] = wait
            return wait
        }
        func addAria2(_ gid: String, name: String, source: String, checksum: ExpectedChecksum?, folder: URL, rule: DownloadFolderRule?,
                      referer: String? = nil) {
            let id = TransferID(engine: .aria2, native: gid)
            insertRecord(TransferRecord(id: id, name: name, status: .queued, source: source, directory: folder.path,
                                        note: waits[waitKey(folder, .aria2)] == true ? .waitingForFolderAccess : nil, sawIncomplete: true,
                                        labels: labels, expectedChecksum: checksum, referer: referer))
            if let rule { logFolderRuleApplied(id, rule) }
            if let wait = diskWait(for: folder) { markWaiting(id, wait) }
        }
        // aria2 yalnızca tek tek çakışan dosyaları yeniden adlandırır: üst öğesi (klasör ya da dosya) klasörde kullanılan
        // Metalink var olan klasöre yazıp içindekilerle karışırdı (madde 441). Üst öğe belgede boş bir adla değiştirilir;
        // yazılamazsa belge eklenmez. Okuyucunun okumadığı belge aria2'ye verilmez (madde 471); aynı klasörde bitmemiş aria2
        // indirmelerinin üst öğeleri de kullanılmış sayılır (madde 472).
        func addMetalinkDocument(_ document: Data, link: ClassifiedLink, folder: URL, rule: DownloadFolderRule?, holds: Bool) async throws {
            guard let client = await aria2.client else { throw EngineError.notFound(.aria2) }
            let prepared = try MetalinkNames.prepare(document, name: Self.metalinkDisplayName(link), in: folder,
                                                     excluding: (givenNames[folder.path] ?? []).union(unfinishedAria2TopLevels(in: folder)),
                                                     portable: destinationFileSystem(of: folder).restrictsNames)
            for gid in try await client.addMetalink(prepared.data, directory: folder, paused: holds) {
                addAria2(gid, name: gid, source: link.text, checksum: nil, folder: folder, rule: rule)
                records[TransferID(engine: .aria2, native: gid)]?.fromMetalink = true
            }
            givenNames[folder.path, default: []].formUnion(prepared.topLevels)
            var announced = Set<String>()
            metalinkKeptBoth += prepared.renames.filter { announced.insert($0.new).inserted }
        }
        // FAT ve exFAT'e inecek bağlantıların sunucudaki adları (madde 201; HEAD, eklemeden önce, aynı anda birkaçı).
        let serverNames = await serverFileNames(for: links.indices.filter {
            links[$0].kind == .web && !remoteMetalinks.contains($0) && !probedLinks.contains(links[$0].text)
        }.map { (links[$0].text, targets[$0]?.folder ?? directory) }, referer: referer).merging(probedNames) { first, _ in first }
        for (index, link) in links.enumerated() {
            let folder = targets[index]?.folder ?? directory
            let rule = targets[index]?.rule
            let holds = waits[waitKey(folder, .aria2)] == true || diskWait(for: folder) != nil
            do {
                switch link.kind {
                case .web where remoteMetalinks.contains(index):
                    guard let data = metalinks[index] else { throw fetchErrors[index] ?? EngineError.invalidPath(link.text) }
                    try await addMetalinkDocument(data, link: link, folder: folder, rule: rule, holds: holds)
                case .web:
                    guard let client = await aria2.client else { throw EngineError.notFound(.aria2) }
                    let serverName = serverNames[link.text]
                    let output = portableAria2Output(for: link.text, in: folder, excluding: givenNames[folder.path] ?? [],
                                                     serverName: serverName)
                    let gid = try await client.addURIs([link.text], directory: folder, paused: holds, checksum: checksum, output: output,
                                                       referer: referer)
                    let original = (output == nil ? nil : serverName) ?? Aria2Mapper.nameFromURI(link.text) ?? link.text
                    if let output {
                        givenNames[folder.path, default: []].insert(output)
                        diskRenamed.append(.init(old: original, new: output))
                    }
                    addAria2(gid, name: output ?? original, source: link.text, checksum: checksum, folder: folder, rule: rule,
                             referer: referer)
                case .metalinkFile:
                    let data = try metalinks[index] ?? Self.readSmallFile(URL(fileURLWithPath: link.text))
                    try await addMetalinkDocument(data, link: link, folder: folder, rule: rule, holds: holds)
                case .magnet, .torrentURL, .torrentFile:
                    // Hazırlık klasörüyle eklenir, adları klasörde denetlenir; ad kullanılıyorsa "ikisini de tut" uygulanır
                    // ve söylenir. "Eklenen torrentleri hemen başlat" kapalıysa duraklatılmış kalır (klasör izni gelince de).
                    let fileData = link.kind == .torrentFile ? try Self.readSmallFile(URL(fileURLWithPath: link.text)) : nil
                    let source: TorrentAddSource = if let fileData {
                        .metainfo(fileData)
                    } else if link.kind == .magnet {
                        .magnet(link.text)
                    } else {
                        .url(link.text)
                    }
                    switch try await addTorrentChecked(source, to: directory, starts: settings.startAddedTorrents, labels: labels,
                                                       followsFolderRules: rulesApply) {
                    case .duplicate:
                        duplicates += 1
                        continue
                    case .added(_, .failed):
                        failed.append(link)
                        continue
                    case .added(_, .placed(let renamed, let inner, let deselected)):
                        if let renamed { if renamed.forDisk { diskRenamed.append(renamed) } else { keptBoth.append(renamed) } }
                        diskRenamed += inner
                        tooLarge += deselected
                    case .added(_, .stoppedTooLarge(let name)):
                        // Madde 202: torrent notuyla durduruldu (listede kalır); kaynak .torrent dosyası eklenmiş sayılır.
                        stoppedTooLarge.append(name)
                    case .added:
                        break
                    }
                    // Eklendi: istenirse kaynak .torrent dosyası Çöp Sepeti'ne (madde 27).
                    if let fileData { trashAddedTorrentFile(URL(fileURLWithPath: link.text), added: fileData) }
                case .unsupported:
                    failed.append(link)
                    continue
                }
                added += 1
            } catch {
                failed.append(link)
                alert = AlertItem(title: settings.t(.errorAddTitle), message: settings.engineError(error))
            }
        }
        if added > 0 { showToast(settings.t(.toastAdded, added), systemImage: "arrow.down.circle.fill") }
        if duplicates > 0 { showToast(settings.t(.toastDuplicate, duplicates), systemImage: "doc.on.doc") }
        if let renamed = keptBoth.first {
            showToast(keptBoth.count == 1
                ? settings.t(.toastTorrentKeptBoth, OpenSafety.visibleName(renamed.old), OpenSafety.visibleName(renamed.new))
                : settings.t(.toastTorrentKeptBothMany, keptBoth.count), systemImage: "doc.on.doc")
        }
        if let renamed = metalinkKeptBoth.first {
            showToast(metalinkKeptBoth.count == 1
                ? settings.t(.toastMetalinkKeptBoth, OpenSafety.visibleName(renamed.old), OpenSafety.visibleName(renamed.new))
                : settings.t(.toastMetalinkKeptBothMany, metalinkKeptBoth.count), systemImage: "doc.on.doc")
        }
        announceDiskRenamed(diskRenamed)
        // FAT32'ye sığmayan dosyalar ve torrentler (madde 202) en son söylenir: en önemli uyarıdır.
        announceTooLargeDeselected(tooLarge)
        if let name = stoppedTooLarge.first {
            if stoppedTooLarge.count == 1 { announceTooLargeStopped(name) } else { announceTooLargeDeselected(stoppedTooLarge) }
        }
        saveRecords(force: true)
        await refresh()
        return AddSummary(added: added, duplicates: duplicates, failed: failed)
    }

    /// Metalink'in iletilerdeki adı: dosyanın ya da adresin son bileşeni.
    static func metalinkDisplayName(_ link: ClassifiedLink) -> String {
        link.kind == .metalinkFile ? (link.text as NSString).lastPathComponent : Aria2Mapper.nameFromURI(link.text) ?? link.text
    }

    /// Klasördeki bitmemiş aria2 indirmelerinin üst öğe adları (madde 472): sıradaki bir Metalink'in klasörü diskte henüz yoktur.
    func unfinishedAria2TopLevels(in folder: URL) -> Set<String> {
        MetalinkNames.topLevels(ofPaths: transfers.filter { $0.engine == .aria2 && !$0.status.isDone && !removedTransfers.contains($0.id) }
            .compactMap { $0.localPath?.path }, in: folder)
    }

    /// Bağlantının motoru (desteklenmeyen bağlantılarda nil).
    static func engine(for kind: LinkKind) -> EngineKind? {
        switch kind {
        case .web, .metalinkFile: .aria2
        case .magnet, .torrentURL, .torrentFile: .transmission
        case .unsupported: nil
        }
    }

    func insertRecord(_ record: TransferRecord) {
        // Ana sayfadayken eklenen aktarım görünsün: listeye geçilir (ana sayfa aktarımları göstermez).
        if sidebarSelection == .home, records[record.id] == nil { sidebarSelection = .filter(.all) }
        if let batch = currentTransferBatch { transferBatches[record.id] = batch }
        removedTransfers.remove(record.id)
        // Madde 524: aynı torrent yeniden eklendi; bekleyen bırakma yeni aktarımı kaldırmaz.
        if pendingEngineRemovals.remove(record.id) != nil { savePendingEngineRemovals() }
        if refreshInFlight { insertedDuringRefresh.insert(record.id) }
        if var existing = records[record.id] {
            existing.status = record.status
            existing.note = record.note
            existing.staysPausedAfterFolderAccess = record.staysPausedAfterFolderAccess
            // Madde 520: klasör uygulamanındır. Yenileme aktarımı bu kayıttan önce gördüyse kayıt klasörsüz doğmuştu
            // (motorun bildirdiği klasör kayda yazılmaz).
            if let directory = record.directory { existing.directory = directory }
            if record.nameCheck != nil {
                // Yenileme torrenti bu kayıttan önce gördüyse kayıt hazırlık klasörünü göstermesin.
                existing.nameCheck = record.nameCheck
                existing.directory = record.directory
                existing.finalDirectory = record.finalDirectory
                existing.localPath = nil
                existing.source = existing.source ?? record.source
            }
            records[record.id] = existing
        } else {
            records[record.id] = record
            logTransferAdded(record)
        }
        recordsDirty = true
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) }))
    }

    /// .torrent ve .metalink dosyaları küçüktür; daha büyük dosyalar okunmaz (Hızlı Bakış eklentisiyle aynı sınır).
    nonisolated static let maxMetadataFileBytes = TorrentMetainfo.maxFileBytes

    /// Yalnızca olağan dosyalar okunur ve okuma sınırlıdır: bir aygıtı ya da adlandırılmış boruyu gösteren bağlantı
    /// (boyutu 0 görünür) ana iş parçacığını sonsuza dek bekletemez, belleği dolduramaz; boyut denetiminden sonra büyüyen
    /// dosya da sınırı aşamaz.
    nonisolated static func readSmallFile(_ url: URL) throws -> Data {
        // Olağan bir dosyayı gösteren bağlantı okunur (kaynak değerleri son bileşendeki bağlantıyı izlemez).
        let url = url.resolvingSymlinksInPath()
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= maxMetadataFileBytes else { throw EngineError.invalidPath(url.path) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxMetadataFileBytes + 1) ?? Data()
        guard data.count <= maxMetadataFileBytes else { throw EngineError.invalidPath(url.path) }
        return data
    }

    /// Finder'dan açılan, Dock'a ya da pencereye bırakılan dosyalar ve magnet bağlantıları; tarayıcı eklentisinin
    /// `descarcator:` adresleri (madde 8); pencereye bırakılan bağlantılar (kullanıcının kendi eylemi: hemen eklenir), Aç paneli
    /// ve Finder hizmetinin .torrent dosyaları. Başka uygulamaların açtırdıkları `openFromOtherApp`'ten gelir: oradan buraya
    /// yalnızca dosyalar, geçerli magnet bağlantıları ve `descarcator:` adresleri ulaşır; http, https ve ftp adresleri ve `xt`'siz
    /// magnet bağlantıları yalnızca Bağlantı Ekle sayfasını doldurur (madde 140 ve 147).
    func open(_ urls: [URL]) {
        // Tarayıcı eklentisinin adresleri yalnızca Bağlantı Ekle sayfasını doldurur: hiçbir şey eklenmez ya da başlatılmaz ve
        // bilinmeyen bir adres hiçbir zaman sayfaya metin olarak düşmez. Hemen okunurlar; açılış bitmeden gelenler Hizmetler
        // menüsünden gelenlerle birlikte, geldikleri sırayla bekler (`receiveLinks`).
        for url in urls where BrowserLinkRequest.isBrowserLink(url) { openBrowserLink(url) }
        let urls = urls.filter { !BrowserLinkRequest.isBrowserLink($0) }
        // Motorlar başlarken gelen dosyalar ve bağlantılar açılış bitince açılır: ekleme penceresi motorsuz açılmaz.
        guard launchFinished else {
            pendingOpens += urls
            return
        }
        var links: [ClassifiedLink] = []
        var other: [String] = []
        for url in urls {
            let text = url.isFileURL ? url.path : url.absoluteString
            if let link = LinkClassifier.classify(text, line: links.count + 1), link.kind != .unsupported {
                links.append(link)
            } else if !url.isFileURL {
                other.append(text)
            }
        }
        guard !links.isEmpty || !other.isEmpty else { return }
        presentMainWindow()
        // .torrent dosyaları ve magnet bağlantıları önce ekleme penceresinde gösterilir (klasör, dosyalar, başlatma).
        if settings.showAddTorrentWindow {
            let torrents = links.filter { $0.kind == .torrentFile || $0.kind == .magnet }
            links.removeAll { $0.kind == .torrentFile || $0.kind == .magnet }
            links += beginAddTorrents(torrents)
            // Metalink dosyaları da hemen eklenmez (değişmez 16): bir belge binlerce indirme başlatabilir ve hangi
            // sunuculara bağlanılacağını o seçer. Bağlantı Ekle sayfasını doldururlar; kullanıcı Ekle'ye basar.
            other += links.filter { $0.kind == .metalinkFile }.map(\.text)
            links.removeAll { $0.kind == .metalinkFile }
        }
        // Kenar çubuğunda bir etiket seçiliyse eklenenler o etiketi ve grubun klasörünü alır (madde 21); grubun klasörü yoksa
        // indirme klasörü kuralları (madde 71) varsayılan klasörün yerine geçebilir.
        let label = currentSidebarLabel
        let labelFolder = downloadFolder(forLabel: label)
        let directory = labelFolder ?? settings.downloadDirectory
        if !links.isEmpty { Task { await add(links, directory: directory, labels: label.map { [$0] } ?? [], followsRules: labelFolder == nil) } }
        // Anlaşılmayan adresler (pencereye bırakılan bir sftp: adresi gibi) sayfanın metni olur; açık bir sayfanın yerine hiçbir
        // zaman geçmez, yazılanın sonuna eklenir (madde 147).
        if !other.isEmpty, let request = addLinksRequest {
            appendToAddLinks(other, request: request)
        } else if !other.isEmpty {
            addLinksRequest = AddLinksRequest(text: other.joined(separator: "\n"), directory: directory, label: label,
                                              followsRules: labelFolder == nil)
        }
    }

    /// Pencereye bırakılanlar. Listeden geri bırakılan bir indirmenin kendi öğesi (madde 66) yeniden eklenmez.
    func handleDrop(_ urls: [URL]) {
        let added = droppedURLsToAdd(urls)
        guard !added.isEmpty else { return }
        // Madde 126: torrent ya da Metalink olmayan dosyalar sessizce yok sayılmaz; torrent oluşturma ya da yükleme önerilir.
        let ordinary = Self.ordinaryFiles(added)
        let rest = added.filter { url in !ordinary.contains { $0.path == url.standardizedFileURL.path } }
        if !rest.isEmpty { open(rest) }
        if !ordinary.isEmpty { offerOrdinaryFiles(ordinary) }
    }

    func droppedURLsToAdd(_ urls: [URL]) -> [URL] {
        let listed = transfers
        return urls.filter { !TransferItems.isLocalItem($0, of: listed) }
    }

    // MARK: - Denetim

    var selectedTransfers: [Transfer] { transfers.filter { selection.contains($0.id) } }

    func transfer(_ id: TransferID) -> Transfer? { transfers.first { $0.id == id } }

    /// Diski bekleyen aktarım da duraklatılabilir (madde 67): duraklatılınca kendiliğinden sürmez.
    static func canPause(_ transfer: Transfer) -> Bool {
        transfer.status.isActive || transfer.status == .seeding || transfer.status == .waitingForDisk
    }

    static func canResume(_ transfer: Transfer) -> Bool {
        switch transfer.status {
        case .paused: true
        // Yer bildiren birimde yine "yer yok" (madde 137): yer açılınca yeniden denenebilir.
        // macOS klasöre yazdırmadı (madde 447): izin verilince yeniden denenir.
        case .failed: transfer.engine != .transmission || [nil, .noSpaceDespiteFreeSpace, .blockedByMacOS].contains(transfer.noteKey)
        case .completed: transfer.engine == .transmission
        default: false
        }
    }

    func pause(_ ids: Set<TransferID>) {
        // Kullanıcının duraklattığı aktarım güç gelince kendiliğinden sürmez (madde 445), kuyruk sürünce de (madde 105).
        pausedForBattery.subtract(ids)
        pausedForQueueHold.subtract(ids)
        Task { await pauseTransfers(ids) }
    }

    /// Duraklat'ın beklenen hâli: Aktarımı Duraklat kestirmesi (madde 98) bunu bekler.
    func pauseTransfers(_ ids: Set<TransferID>) async {
        pausedForBattery.subtract(ids)
        pausedForQueueHold.subtract(ids)
        await pauseNow(ids)
        await refresh()
    }

    /// Duraklatır ve rclone işleri gerçekten durana kadar bekler (pil beklemesi de bununla duraklatır, madde 445).
    func pauseNow(_ ids: Set<TransferID>) async {
        // Madde 146: kullanıcının duraklattığı torrent başlama denetimince yeniden başlatılmaz.
        cancelStartConfirmations(ids)
        for transfer in transfers where ids.contains(transfer.id) && Self.canPause(transfer) {
            // Diski bekleyen aktarım motorda zaten durdu: yalnızca kendiliğinden sürmesi kalkar (madde 67).
            if transfer.status == .waitingForDisk {
                holdDiskWait(transfer.id)
                continue
            }
            // aria2'nin listelemediği indirmenin dosyası denetleniyor (madde 59): motorda duraklatılacak bir şey yok.
            if leftoverChecks[transfer.id] != nil { continue }
            do {
                switch transfer.engine {
                case .aria2: try await aria2.client?.pause(transfer.id.native)
                case .transmission: try await transmission.client?.stop([transfer.id.native])
                case .rclone:
                    let job = records[transfer.id]?.rclone?.jobID
                    records[transfer.id]?.rclone?.jobID = nil
                    records[transfer.id]?.status = .paused
                    records[transfer.id]?.note = .restartsCurrentFile
                    rcloneProgress[transfer.id] = nil
                    recordsDirty = true
                    if let job { await stopRcloneJob(job, for: transfer.id) }
                }
            } catch {
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            }
        }
    }

    func resume(_ ids: Set<TransferID>) {
        Task { await resumeTransfers(ids) }
    }

    /// Sürdürür ve yenilemeyi bekler.
    /// - Parameter byUser: false, zamanlanmış sürdürme (madde 517): pil ve kuyruk beklemeleri aşılmaz.
    func resumeTransfers(_ ids: Set<TransferID>, byUser: Bool = true) async {
        if byUser {
            batteryHoldResumedByUser(ids)
            queueHoldResumedByUser(ids)
        }
        refreshDiskMounts()
        for transfer in transfers where ids.contains(transfer.id) && Self.canResume(transfer) {
            // Madde 520: kullanıcının kendi Sürdür'ü, klasörü için reddedilen (ya da kapatılan) izin sorusunu yeniden sordurur.
            if byUser, let record = records[transfer.id] { askAgainAboutFolders(of: record) }
            // Başlamadan önce disk (madde 67): takılı değilse ya da yer yetmiyorsa aktarım bekler, motor hiç başlatılmaz.
            if let record = records[transfer.id], record.nameCheck == nil, let wait = diskWaitBeforeStart(record) {
                markWaiting(transfer.id, wait)
                continue
            }
            // Diski beklerken duraklatılan aktarım: motor disk hatasıyla durmuş olabilir.
            let afterDiskWait = records[transfer.id]?.note == .pausedWhileWaitingForDisk
            if afterDiskWait { records[transfer.id]?.note = nil }
            do {
                switch transfer.engine {
                case .aria2:
                    if try await resumeHeldMetalinkRecord(transfer.id) {
                        // Madde 498: kayıt, aria2'nin oturumundaki duraklatılmış Metalink bağlantısıyla sürer.
                    } else if transfer.status == .failed, records[transfer.id]?.note == .missingInEngine {
                        // aria2'nin listelemediği kayıt (madde 151): önce dosyaya bakılır; tam dosya biter, yanına ikinci
                        // kopya ("ad.1.uzantı") inmez. Bitmemişse bağlantı yeniden eklenir.
                        checkUnlistedAria2Download(transfer.id, retryIfUnfinished: true)
                    } else if transfer.status == .failed {
                        try await retryAria2(transfer)
                    } else if await !mustWaitForFolderAccess(transfer) {
                        do {
                            try await aria2.client?.unpause(transfer.id.native)
                        } catch where afterDiskWait {
                            // aria2 indirmeyi disk hatasıyla bıraktı: aynı klasöre yeniden eklenir (`.aria2` ile sürer).
                            var retry = transfer
                            retry.status = .failed
                            try await retryAria2(retry)
                        }
                    }
                case .transmission:
                    // Elle sürdürülen torrent klasör izni gelince başlar.
                    records[transfer.id]?.staysPausedAfterFolderAccess = false
                    // Diski beklerken duraklatılan torrent önce doğrulanır ("No data found!" yerine kaldığı yerden).
                    if afterDiskWait { try await transmission.client?.verify([transfer.id.native]) }
                    if records[transfer.id]?.nameCheck != nil {
                        // Bilgisini bekleyen magnet hazırlık klasöründe başlar; adları denetlenince de başlatılır.
                        records[transfer.id]?.nameCheck?.starts = true
                        recordsDirty = true
                        try await transmission.client?.start([transfer.id.native])
                    } else if await !mustWaitForFolderAccess(transfer) {
                        try await transmission.client?.start([transfer.id.native])
                    }
                case .rclone:
                    records[transfer.id]?.status = .queued
                    records[transfer.id]?.errorMessage = nil
                    records[transfer.id]?.note = nil
                    // Pil beklemesinde sıra durur (madde 445): elle sürdürülen aktarım sırayı beklemeden başlar.
                    // Kuyruk bekletilirken de (madde 105).
                    if byUser, batteryHold || settings.queueHeld { startNowRcloneTransfers.insert(transfer.id) }
                    recordsDirty = true
                }
            } catch {
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            }
        }
        await refresh()
    }

    /// Kum havuzu aktarımın klasörüne henüz yazdırmıyor ve motor meşgul: aktarım duraklatılmış kalır, klasör izni bekler
    /// (motor boşalınca yeniden başlatılır ve aktarım kendiliğinden başlar).
    func mustWaitForFolderAccess(_ transfer: Transfer) async -> Bool {
        guard let record = records[transfer.id], let folder = sandboxFolders(for: record).first else { return false }
        if await prepareFolderAccess(folder, for: transfer.engine) { return false }
        records[transfer.id]?.note = .waitingForFolderAccess
        recordsDirty = true
        return true
    }

    /// Hatalı ya da motorun tanımadığı aria2 indirmesi aynı bağlantıyla yeniden eklenir; yarım dosya (.aria2 denetim
    /// dosyasıyla) kaldığı yerden sürer.
    /// Özeti uymayan indirme (madde 69): aria2'nin `.aria2` dosyasıyla yeniden eklenen indirme aynı dosyanın üzerine
    /// baştan yazardı (1.37.0'da ölçüldü); uymayan dosya önce Çöp Sepeti'ne taşınır, taşınamazsa yeniden denenmez.
    /// - Parameter waitingForServer: Sunucunun reddettiği indirme (madde 532) duraklatılmış eklenir ve sunucusunu bekler.
    /// - Returns: Yeniden eklenen indirmenin kimliği.
    @discardableResult
    func retryAria2(_ transfer: Transfer, waitingForServer: Bool = false) async throws -> TransferID {
        // Metalink bağlantısı ya da dosyası (madde 470) yeniden eklenmez: aria2 belgeyi yeniden açıp bütün dosyalarını yazardı.
        // İleti bunu söyler (madde 483; eskiden "geçersiz yanıt").
        // aria2'nin bir bağlantıdan açtığı belgenin dosyası (madde 482) kayıttan bilinir: aria2 hatalı sonucu hemen unutur.
        let source = records[transfer.id]?.source ?? transfer.source
        if records[transfer.id]?.fromMetalink == true
            || source.map({ RemoteMetalink.isMetalinkURL($0) || LinkClassifier.classify($0)?.kind == .metalinkFile }) == true {
            throw MetalinkAddError.retryRefused(name: transfer.name)
        }
        guard let client = await aria2.client else { throw EngineError.notFound(.aria2) }
        guard let source, let link = LinkClassifier.classify(source), link.kind == .web else {
            throw RPCError.invalidResponse
        }
        // Madde 520: kaydın (uygulamanın verdiği) klasörü; motorun bildirdiği klasör yeniden eklemeyle izne dönüşmez.
        let directory = records[transfer.id]?.directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? settings.downloadDirectory
        let trashed = try trashChecksumMismatchRecording(transfer, directory: directory)
        try? await client.remove(transfer.id.native)
        let checksum = records[transfer.id]?.expectedChecksum
        // FAT ve exFAT'te (madde 82) ilk eklemenin verdiği uygun ad korunur: `.aria2` dosyasıyla aynı adda sürer.
        let output = portableAria2Output(for: source, in: directory, current: transfer.localPath?.path ?? records[transfer.id]?.localPath,
                                         serverName: await serverFileNames(for: [(source, directory)], referer: records[transfer.id]?.referer)[source])
        let referer = records[transfer.id]?.referer
        // Yarım dosyası ve `.aria2` dosyası klasörde duran indirme aynı adla sürer: aria2 adı yeniden seçseydi (ör. "ad.1.zip"
        // olarak inmişti, sonra "ad.zip" silindi) sıfırdan başlar, yarım dosya sahipsiz kalırdı.
        let partial = (transfer.localPath?.path ?? records[transfer.id]?.localPath).map { URL(fileURLWithPath: $0) }
        // Aynı adı bitmemiş başka bir indirme taşıyorsa ad verilmez: `.aria2` dosyası onun olabilir.
        let others = unfinishedDownloadNames(in: directory, except: transfer.id)
        let pinned = partial.flatMap { file in
            file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
                && !others.contains(file.lastPathComponent)
                && FileManager.default.fileExists(atPath: file.path + ".aria2") ? file.lastPathComponent : nil
        }
        let gid = try await client.addURIs([source], directory: directory, paused: waitingForServer, checksum: checksum,
                                           output: output ?? pinned, referer: referer)
        let old = records.removeValue(forKey: transfer.id) ?? TransferRecord(id: transfer.id, name: transfer.name, status: .queued)
        var record = TransferRecord(id: TransferID(engine: .aria2, native: gid), name: old.name, status: waitingForServer ? .paused : .queued,
                                    source: source, directory: directory.path, addedAt: old.addedAt,
                                    note: waitingForServer ? .waitingForServer : nil, sawIncomplete: true, openWhenDone: old.openWhenDone,
                                    queueOrder: old.queueOrder, labels: old.labels, expectedChecksum: checksum, referer: referer)
        // Madde 454: Geri Al uymayan dosyayı geri koyar (yeniden indirilen dosya adı aldıysa "ad 2" olarak).
        if let trashed {
            showToast(settings.t(.toastChecksumRetryTrashed, OpenSafety.visibleName(trashed.name)), systemImage: "trash", putBack: trashed.items)
        }
        // Kaldığı yerden süren indirme (madde 67): ilerleme ve diski korunur.
        record.completedBytes = old.completedBytes
        record.totalBytes = old.totalBytes
        record.volume = old.volume
        // Zaman çizelgesi (madde 107) yeni kimlikte sürer: motoruna yeniden eklendi.
        record.timeline = old.timeline
        record.noteEvent(.restarted)
        removedTransfers.insert(transfer.id)
        if selection.remove(transfer.id) != nil { selection.insert(record.id) }
        rekeySchedules(from: transfer.id, to: record.id)
        // Yer beklemesinden sürüş (madde 137) yeni kimlikte de bilinir.
        if let resumed = spaceResumedAt.removeValue(forKey: transfer.id) { spaceResumedAt[record.id] = resumed }
        rekeyHistory(from: transfer.id, to: record.id)
        // Aktarımın kendi hız sınırı (madde 112) yeni indirmede de geçerlidir.
        record.speedLimitKB = old.speedLimitKB
        if old.speedLimitKB != nil { try? await client.changeOptions(gid, Aria2Configuration.itemLimitOptions(kilobytes: old.speedLimitKB)) }
        // Birlikte başlatıldığı aktarımlarla aynı bildirimde kalır (madde 535).
        if let batch = transferBatches.removeValue(forKey: transfer.id) { transferBatches[record.id] = batch }
        insertRecord(record)
        return record.id
    }

    func pauseAll() {
        Task { await pauseAllNow() }
    }

    /// Tümünü Duraklat; bitince yenilemeyi bekler. - Returns: Duraklatılabilir durumdaki aktarımların sayısı.
    @discardableResult
    func pauseAllNow() async -> Int {
        // Tümünü Duraklat (madde 445): pil yüzünden duraklatılanlar da artık kullanıcının; güç gelince sürmezler.
        pausedForBattery.removeAll()
        // Kuyruk bekletmesinin duraklattıkları da (madde 105): kuyruk sürünce kendiliğinden sürmezler.
        pausedForQueueHold.removeAll()
        cancelAllStartConfirmations()
        let count = transfers.filter(Self.canPause).count
        try? await aria2.client?.pauseAll()
        try? await transmission.client?.stop(nil)
        // Diski bekleyenler de duraklatılmış kalır (madde 67): disk gelince kendiliğinden sürmezler.
        for transfer in transfers where transfer.status == .waitingForDisk { holdDiskWait(transfer.id) }
        await pauseNow(Set(transfers.filter { $0.engine == .rclone && Self.canPause($0) }.map(\.id)))
        await refresh()
        return count
    }

    func resumeAll() {
        Task { await resumeAllNow() }
    }

    /// Tümünü Sürdür; bitince yenilemeyi bekler. - Returns: Sürdürülen aktarımların sayısı (klasör izni bekleyenler hariç).
    @discardableResult
    func resumeAllNow() async -> Int {
        batteryHoldResumedByUser(Set(transfers.filter(Self.canResume).map(\.id)))
        queueHoldResumedByUser(Set(transfers.filter(Self.canResume).map(\.id)))
        // Klasör izni bekleyen aktarımlar duraklatılmış kalır (motor onlara henüz yazamaz).
        var waiting = Set(records.values.filter { $0.note == .waitingForFolderAccess }.map(\.id))
        let count = transfers.filter { transfer in
            !waiting.contains(transfer.id)
                && (transfer.status == .paused || (transfer.engine == .transmission && transfer.status == .completed))
        }.count
        // Madde 67: diski bekleyenler kendiliğinden sürer; diski takılı olmayan ya da yeri yetmeyen duraklatılmış aktarımlar
        // ve diski beklerken duraklatılanlar motorun toplu sürdürmesine girmez, tek tek denetlenerek sürdürülür.
        refreshDiskMounts()
        waiting.formUnion(records.values.filter { $0.status == .waitingForDisk }.map(\.id))
        var checked = Set<TransferID>()
        for transfer in transfers where transfer.status == .paused || (transfer.engine == .transmission && transfer.status == .completed) {
            guard let record = records[transfer.id], record.nameCheck == nil else { continue }
            if record.note == .pausedWhileWaitingForDisk || diskWaitBeforeStart(record) != nil { checked.insert(transfer.id) }
        }
        waiting.formUnion(checked)
        // Bilgisini bekleyen magnetler de: adları denetlenince başlarlar.
        for id in records.keys where records[id]?.nameCheck != nil { records[id]?.nameCheck?.starts = true }
        if waiting.contains(where: { $0.engine == .aria2 }) {
            for transfer in transfers where transfer.engine == .aria2 && transfer.status == .paused && !waiting.contains(transfer.id) {
                try? await aria2.client?.unpause(transfer.id.native)
            }
        } else {
            try? await aria2.client?.unpauseAll()
        }
        if waiting.contains(where: { $0.engine == .transmission }) {
            let hashes = transfers.filter { $0.engine == .transmission && !waiting.contains($0.id) }.map(\.id.native)
            if !hashes.isEmpty { try? await transmission.client?.start(hashes) }
        } else {
            try? await transmission.client?.start(nil)
        }
        await resumeTransfers(Set(transfers.filter { $0.engine == .rclone && $0.status == .paused }.map(\.id)).union(checked))
        return count
    }

    /// Seçilenleri listeden kaldırır; `trashData` ise indirilen verileri Çöp Sepeti'ne taşır (yüklemelerde yerel
    /// kaynaklara hiçbir zaman dokunulmaz).
    func requestRemove(_ ids: Set<TransferID>, trashData: Bool) {
        let chosen = transfers.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        guard trashData else {
            remove(chosen, trashData: false)
            return
        }
        // Madde 454: soru Çöp Sepeti'ne gidecek verinin boyutunu da söyler (motorların bildirdiği indirilen bayt; disk okunmaz).
        let size = chosen.filter { $0.direction == .download }.map(\.completedBytes).saturatingSum()
        let message = size > 0 ? settings.t(.removeTrashMessage) + "\n\n" + settings.t(.removeTrashSize, settings.bytes(size))
            : settings.t(.removeTrashMessage)
        let ids = Set(chosen.map(\.id))
        alert = AlertItem(
            title: settings.t(.removeTrashTitle, chosen.count), message: message,
            actionTitle: settings.t(.removeTrashButton), action: { [weak self] in self?.removeAsConfirmed(ids, trashData: true) },
            isDestructive: true
        )
    }

    /// Madde 529: uyarının düğmesi aktarımların basıldığı andaki hâline uygulanır (durum, yerel yol, veri), uyarı açılırkenki
    /// kopyasına değil; o arada listeden kalkan aktarım atlanır, hiçbiri kalmadıysa bir şey yapılmaz.
    private func removeAsConfirmed(_ ids: Set<TransferID>, trashData: Bool) {
        let current = transfers.filter { ids.contains($0.id) }
        guard !current.isEmpty else { return }
        remove(current, trashData: trashData)
    }

    /// Satırdaki ✕: biten (bitti, hatalı, durduruldu) aktarımlar hemen listeden kalkar. Bitmemiş olanlar (etkin,
    /// sırada, gönderiliyor, duraklatılmış) önce sorulur: "Kaldır" durdurup listeden kaldırır ve veriyi yerinde bırakır;
    /// "Kaldır ve Verileri Çöp Sepeti'ne Taşı" indirilen ve yarım dosyaları da Çöp Sepeti'ne taşır.
    func requestRemoveFromList(_ ids: Set<TransferID>) {
        let chosen = transfers.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        guard chosen.contains(where: { !$0.status.isFinished }) else {
            remove(chosen, trashData: false)
            return
        }
        let downloads = chosen.contains { $0.direction == .download }
        let ids = Set(chosen.map(\.id))
        alert = AlertItem(
            title: chosen.count == 1 ? settings.t(.removeAskTitleOne, OpenSafety.visibleName(chosen[0].name))
                : settings.t(.removeAskTitleMany, chosen.count),
            message: settings.t(.removeAskMessage),
            actionTitle: settings.t(.removeAskButton), action: { [weak self] in self?.removeAsConfirmed(ids, trashData: false) },
            secondaryTitle: downloads ? settings.t(.removeAskTrashButton) : nil,
            secondaryAction: downloads ? { [weak self] in self?.removeAsConfirmed(ids, trashData: true) } : nil,
            secondaryIsDestructive: true
        )
    }

    private func remove(_ chosen: [Transfer], trashData: Bool) {
        // Beklerken başlamış bir yenileme eski motor durumunu birleştirip kaydı geri getirmesin.
        removedTransfers.formUnion(chosen.map(\.id))
        cancelStartConfirmations(chosen.map(\.id))
        logTransfersRemoved(chosen, trashData: trashData, stopped: false)
        Task {
            var trashProblems = 0
            var trashedNames: [String] = []
            var trashedItems: [TrashedItem] = []
            // Madde 410: rclone'un öldüğü, bitmeden kaldırılan yüklemelerin sunucu klasörlerine kaldırmadan sonra bir kez bakılır.
            var killedUploads: [KilledUploadPlace] = []
            for transfer in chosen {
                if let place = killedUploadPlaceOnRemoval(transfer.id) { killedUploads.append(place) }
                // Madde 501: Geri Koy aktarımı yeniden ekleyebilsin diye kayıt motordan bırakılmadan önce bellekte tutulur.
                let kept = trashData ? records[transfer.id] : nil
                // Torrent: daemon kaldırınca .torrent dosyasını siler; yeniden ekleme için önce okunur (dosya seçimi ve
                // kendi ayarlarıyla).
                let torrent = await torrentForPutBack(transfer, record: kept)
                await detachFromEngine(transfer)
                // Madde 505: bitmeden kaldırılan çalışmanın getirdikleri karantinaya alınır (Çöp Sepeti'ne de işaretli gider).
                let pass = quarantineEndedRun(transfer.id)
                if trashData { await pass?.value }
                let outcome: (items: [TrashedItem], moved: Bool)? = trashData ? moveDownloadedDataToTrash(transfer) : (items: [], moved: false)
                if trashData, outcome == nil { trashProblems += 1 }
                let items = outcome?.items ?? []
                if !items.isEmpty {
                    trashedNames.append(transfer.name)
                    trashedItems += items
                    if let kept { keepForPutBack(kept, items: items, torrent: torrent) }
                }
                // Madde 529: yalnızca Çöp Sepeti'ne gerçekten bir şey taşındıysa (eski yolda hiçbir şey yoksa işaret konmaz).
                recordRemovalInHistory(transfer.id, dataTrashed: outcome?.moved == true, trashedItems: items)
                records[transfer.id] = nil
                selection.remove(transfer.id)
            }
            saveHistory(force: true)
            if trashData { saveRemovedForPutBack() }
            recordsDirty = true
            saveRecords(force: true)
            showTrashResult(problems: trashProblems, names: trashedNames, items: trashedItems)
            await refresh()
            for place in killedUploads where !isTerminating { await checkRemovedKilledUpload(place) }
        }
    }

    /// Aktarımı motordan bırakır, verilere dokunmaz: aria2 ve Transmission listelerinden kaldırılır (Transmission'a
    /// her zaman `delete-local-data: false`), rclone işi durdurulur ve bitmesi beklenir.
    private func detachFromEngine(_ transfer: Transfer) async {
        switch transfer.engine {
        case .aria2:
            // Madde 524: aria2 çalışmıyorsa ya da yanıt vermediyse bırakma, aria2 yeniden başlayınca yapılır.
            if await !removeFromEngine(transfer.id) { notePendingEngineRemoval(transfer.id) }
            // Madde 498: son kaydıyla birlikte, onu bekleten duraklatılmış Metalink bağlantısı da aria2'den kalkar.
            await releaseHeldMetalinkLink(of: transfer.id)
        case .transmission:
            if await !removeFromEngine(transfer.id) { notePendingEngineRemoval(transfer.id) }
            // Ad denetimi bekleyen torrentin hazırlık klasörü yalnızca uygulamanın verisidir.
            if let staging = records[transfer.id]?.nameCheck?.staging {
                removeStagingFolder(staging)
                records[transfer.id]?.nameCheck = nil
            }
        case .rclone:
            let job = records[transfer.id]?.rclone?.jobID
            records[transfer.id]?.rclone?.jobID = nil
            if let job { await stopRcloneJob(job, for: transfer.id) }
            rcloneProgress[transfer.id] = nil
        }
    }

    /// İndirmenin kendi öğesini ve motorun yarım dosyalarını Çöp Sepeti'ne taşır (yalnızca indirme klasörünün içinde;
    /// yüklemelerde bu Mac'teki kaynaklara hiç dokunulmaz). - Returns: Çöp Sepeti'ne düşen öğeler (madde 454, Geri Koy) ve
    /// bir şey taşındı mı (madde 529: düştüğü yer bilinmeyen öğe listede yoktur, boş liste "taşınmadı" demek değildir);
    /// nil: taşınamadı.
    private func moveDownloadedDataToTrash(_ listed: Transfer) -> (items: [TrashedItem], moved: Bool)? {
        guard listed.direction == .download else { return ([], false) }
        // Madde 330: disk "USB 1" olarak bağlandıysa öğe oradadır; diski takılı değilse eski yolda aynı adla takılı başka bir
        // diskin öğesi hiçbir zaman Çöp Sepeti'ne taşınmaz (taşınamadı sayılır).
        // Madde 520 (e): aria2 indirmesinde öğe kaydın klasörünün (uygulamanın verdiği) içinde olmalıdır, aria2'nin bildirdiği
        // klasörün değil; `DownloadTrash.check` iki yanı da gerçek yoluna çözer (klasöre konan bağlantı dışarıyı gösteremez).
        guard let transfer = onCurrentDisk(onActionFolder(listed)) else { return nil }
        guard let path = transfer.localPath ?? records[transfer.id]?.localPath.map({ URL(fileURLWithPath: $0) }),
              let directory = transfer.directory ?? records[transfer.id]?.directory.map({ URL(fileURLWithPath: $0, isDirectory: true) })
        else { return ([], false) }
        do {
            let result = try DownloadTrash.moveToTrashCounting(path, engine: transfer.engine, inside: directory, trash: trashItem)
            return (result.items, result.moved > 0)
        } catch {
            return nil
        }
    }

    // MARK: Durdurma ve satır düğmeleri

    /// "Durdur"un bu aktarım için anlamı.
    enum StopKind: Equatable {
        /// Gönderilen torrent durur ve "bitti" olur (Sürdür ile yeniden gönderilir).
        case stopSeeding
        /// Etkin ya da sıradaki aktarım, sorulduktan sonra iptal edilir ve "durduruldu" olur.
        case cancel
    }

    static func stopKind(_ transfer: Transfer) -> StopKind? {
        if transfer.status == .seeding { return transfer.engine == .transmission ? .stopSeeding : nil }
        return transfer.status.isActive ? .cancel : nil
    }

    /// Satırın sağındaki, her zaman görünen düğmeler.
    static func rowActions(for transfer: Transfer) -> TransferRowActions {
        let stop = stopKind(transfer)
        let toggle: TransferRowActions.Toggle? = if stop == .stopSeeding {
            // Gönderilen torrentte duraklatmak göndermeyi durdurmakla aynıdır; yalnızca "Göndermeyi Durdur" gösterilir.
            nil
        } else if canPause(transfer) {
            .pause
        } else if canResume(transfer) {
            transfer.status == .failed ? .retry : .resume
        } else {
            nil
        }
        return TransferRowActions(toggle: toggle, stop: stop, removeAsks: !transfer.status.isFinished)
    }

    /// Satırdaki ya da menüdeki "Durdur": gönderilen torrentler hemen durur ("bitti" olur). Etkin ve sıradaki aktarımlar
    /// önce sorulur, sonra iptal edilir; yarım veri yerinde kalır ya da kullanıcı seçerse Çöp Sepeti'ne taşınır.
    func requestStop(_ ids: Set<TransferID>) {
        let chosen = transfers.filter { ids.contains($0.id) }
        let seeding = Set(chosen.filter { Self.stopKind($0) == .stopSeeding }.map(\.id))
        let active = chosen.filter { Self.stopKind($0) == .cancel }
        guard !active.isEmpty else {
            if !seeding.isEmpty { pause(seeding) }
            return
        }
        var message = settings.t(.stopMessage)
        if active.contains(where: { $0.engine == .rclone && $0.direction == .download }) {
            message += "\n\n" + settings.t(.stopMessageRclone)
        }
        let downloads = active.contains { $0.direction == .download }
        let ids = Set(active.map(\.id))
        alert = AlertItem(
            title: active.count == 1 ? settings.t(.stopTitleOne, OpenSafety.visibleName(active[0].name))
                : settings.t(.stopTitleMany, active.count),
            message: message,
            actionTitle: settings.t(.stopButton),
            action: { [weak self] in
                if !seeding.isEmpty { self?.pause(seeding) }
                self?.stop(ids, trashData: false)
            },
            secondaryTitle: downloads ? settings.t(.stopAndTrashButton) : nil,
            secondaryAction: downloads ? { [weak self] in
                if !seeding.isEmpty { self?.pause(seeding) }
                self?.stop(ids, trashData: true)
            } : nil,
            secondaryIsDestructive: true
        )
    }

    /// Etkin ya da sıradaki aktarımları iptal eder: motor bırakır, kayıt "durduruldu" olarak listede kalır (Listeyi
    /// Temizle ya da ✕ kaldırır). Onaydan sonra hâlâ etkin olanlara uygulanır.
    private func stop(_ ids: Set<TransferID>, trashData: Bool) {
        let chosen = transfers.filter { ids.contains($0.id) && Self.stopKind($0) == .cancel }
        guard !chosen.isEmpty else { return }
        cancelStartConfirmations(chosen.map(\.id))
        logTransfersRemoved(chosen, trashData: trashData, stopped: true)
        // Kayıt motor beklenmeden işaretlenir: liste hemen "durduruldu" gösterir, arada gelen yenileme eski durumu yazmaz
        // (`merge` durdurulan kayıtları atlar), sıradaki rclone aktarımı da başlatılmaz.
        for transfer in chosen {
            records[transfer.id]?.status = .stopped
            records[transfer.id]?.note = nil
            records[transfer.id]?.errorMessage = nil
        }
        recordsDirty = true
        rebuildTransfers(live: Dictionary(uniqueKeysWithValues: transfers.filter { $0.id.engine != .rclone }.map { ($0.id, $0) }))
        Task {
            var trashProblems = 0
            var trashedNames: [String] = []
            var trashedItems: [TrashedItem] = []
            for transfer in chosen {
                await detachFromEngine(transfer)
                // Madde 505: durdurulan çalışma sürmez; getirdikleri karantinaya alınır, önceki hâli silinir.
                let pass = quarantineEndedRun(transfer.id)
                if trashData { await pass?.value }
                let outcome: (items: [TrashedItem], moved: Bool)? = trashData ? moveDownloadedDataToTrash(transfer) : (items: [], moved: false)
                if trashData, outcome == nil { trashProblems += 1 }
                let items = outcome?.items ?? []
                if !items.isEmpty {
                    trashedNames.append(transfer.name)
                    trashedItems += items
                }
                if let record = records[transfer.id] {
                    // Madde 529: yalnızca Çöp Sepeti'ne gerçekten bir şey taşındıysa.
                    recordHistory(record, result: .stopped, dataTrashed: outcome?.moved == true, trashedItems: items)
                }
            }
            saveRecords(force: true)
            saveHistory(force: true)
            showTrashResult(problems: trashProblems, names: trashedNames, items: trashedItems)
            await refresh()
        }
    }

    func removeCompleted() {
        remove(transfers.filter { $0.status == .completed }, trashData: false)
    }

    // MARK: Listeyi temizleme

    /// "Listeyi Temizle"nin kaldıracağı aktarımlar: süzgeçteki biten (bitti, hatalı, durduruldu) aktarımlar. Etkin,
    /// sıradaki, gönderilen ve duraklatılan (bitmemiş iş) aktarımlar kalır.
    func clearableTransfers(in filter: TransferFilter) -> [Transfer] {
        transfers.filter { $0.status.isFinished && filter.matches($0) }
    }

    /// Süzgeçteki biten aktarımları listeden kaldırır ("Tümü"nde hepsini). Yalnızca liste temizlenir: verilere hiç
    /// dokunulmaz (torrentler Transmission'dan `delete-local-data: false` ile kaldırılır).
    func clearList(_ filter: TransferFilter) {
        let chosen = clearableTransfers(in: filter)
        guard !chosen.isEmpty else { return }
        remove(chosen, trashData: false)
        showToast(settings.t(.toastCleared, chosen.count), systemImage: "checkmark.circle")
    }

    /// Etiket seçiliyken (madde 21) yalnızca o etiketi taşıyan biten aktarımlar.
    func clearableTransfers(inLabel label: String) -> [Transfer] {
        transfers.filter { $0.status.isFinished && $0.labels.contains(label) }
    }

    func clearList(label: String) {
        let chosen = clearableTransfers(inLabel: label)
        guard !chosen.isEmpty else { return }
        remove(chosen, trashData: false)
        showToast(settings.t(.toastCleared, chosen.count), systemImage: "checkmark.circle")
    }

    func verify(_ id: TransferID) {
        guard id.engine == .transmission else { return }
        Task {
            try? await transmission.client?.verify([id.native])
            await refresh()
        }
    }

    func reannounce(_ id: TransferID) {
        guard id.engine == .transmission else { return }
        Task { try? await transmission.client?.reannounce([id.native]) }
    }

    /// Finder'da Göster: öğe yerindeyse seçili, yoksa klasörü açılır. Disk "USB 1" olarak bağlandıysa oradaki öğe; diski
    /// takılı değilse eski yolda aynı adla takılı başka bir diske bakılmaz, kısa bildirim söyler (madde 330).
    func reveal(_ id: TransferID) {
        guard let listed = transfer(id) else { return }
        // Madde 520 (e): aria2 indirmesinde açılan klasör kaydınkidir (aria2'nin bildirdiği `dir` bir uygulama paketi bile
        // olabilirdi); öğe ancak üst klasörü gerçek yoluyla o klasörün içindeyse seçilir.
        guard let transfer = onCurrentDisk(onActionFolder(listed)) else {
            reportMissingItems([listed])
            return
        }
        if let path = transfer.localPath, FileManager.default.fileExists(atPath: path.path),
           staysInsideActionFolder(path, of: listed, located: transfer) {
            revealInFinder(path)
        } else if let directory = transfer.directory {
            openFolder(directory)
        }
    }

    func copySource(_ id: TransferID) {
        guard let source = transfer(id)?.source else { return }
        copyText(source)
        showToast(settings.t(.toastCopied), systemImage: "doc.on.clipboard")
    }

    func toggleInspector() { isInspectorVisible.toggle() }

    // MARK: Ayarlar

    /// Hız, kuyruk ve torrent ayarlarını çalışan motorlara uygular (yeniden başlatmadan).
    func applyEngineSettings() {
        Task {
            try? await aria2.client?.changeGlobalOptions(settings.aria2Settings.runtimeOptions)
            // Rastgele kapı oturum boyunca değişmez; kapanınca ayarlanan kapı hemen kullanılır.
            var transmissionSettings = settings.transmissionSettings
            if settings.peerPortRandomOnStart, let port = activePeerPort { transmissionSettings.peerPort = port }
            var session = transmissionSettings.sessionValues
            session["download-dir"] = .string(settings.downloadDirectory.path)
            try? await transmission.client?.setSession(session)
            if let port = try? await transmission.client?.peerPort(), port != activePeerPort {
                activePeerPort = port
                portCheck = .idle
            }
            try? await rclone.client?.setBandwidth(settings.limitsInEffect)
        }
    }

    // MARK: - Sayılar

    func count(for filter: TransferFilter) -> Int { transfers.lazy.filter(filter.matches).count }

    /// Her süzgecin `count(for:)` sayısı, listenin tek bir geçişinde (madde 530: kenar çubuğu yedisini birden gösterir).
    var filterCounts: [TransferFilter: Int] {
        var counts: [TransferFilter: Int] = [:]
        for transfer in transfers {
            for filter in TransferFilter.allCases where filter.matches(transfer) { counts[filter, default: 0] += 1 }
        }
        return counts
    }

    /// Kenar çubuğundaki süzgeçler: "Disk Bekleyenler" (madde 67) yalnızca böyle bir aktarım varken ya da seçiliyken.
    var sidebarFilters: [TransferFilter] {
        let waiting = sidebarSelection == .filter(.waitingForDisk) || transfers.contains { $0.status == .waitingForDisk }
        return waiting ? TransferFilter.allCases : TransferFilter.alwaysShown
    }

    var activeCount: Int { transfers.lazy.filter { $0.status.isActive }.count }

    /// Bir motor başlıyor ya da açılış motorlara henüz gelmedi (durum yok).
    var isStartingEngines: Bool {
        EngineKind.allCases.contains { kind in
            switch engineStates[kind] {
            case .starting, nil: true
            default: false
            }
        }
    }

    var combinedFraction: Double? { TransferMath.combinedFraction(transfers) }

    /// Dock simgesi ve menü çubuğu için canlı hızlar ("↓ 7,4 MB/sn"); sıfır olan hız gösterilmez.
    var speedTexts: (download: String?, upload: String?) {
        (totalDownloadSpeed > 0 ? "↓ " + settings.speed(totalDownloadSpeed) : nil,
         totalUploadSpeed > 0 ? "↑ " + settings.speed(totalUploadSpeed) : nil)
    }

    /// Kenar çubuğunda seçili süzgece ya da etikete giren aktarım (arama hariç).
    func inSidebarScope(_ transfer: Transfer) -> Bool {
        switch sidebarSelection {
        case .filter(let filter): filter.matches(transfer)
        case .label(let label): transfer.labels.contains(label)
        case .home, .remote: false
        }
    }

    /// Gösterilen aktarımlar, seçili sıralamayla (madde 26).
    var visibleTransfers: [Transfer] { settings.transferSort.sorted(visibleTransfersInQueueOrder) }

    /// Gösterilen aktarımlar liste sırasıyla: sıra taşımaları (madde 18) gösterim sıralamasından bağımsız buna göre yapılır.
    var visibleTransfersInQueueOrder: [Transfer] {
        guard sidebarSelection.showsTransfers else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return transfers.filter { inSidebarScope($0) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }

    /// Aktarım listesinin yerine gösterilen boş hâl; nil: liste gösterilir. Karşılama ekranı yalnızca hiç aktarım yokken
    /// "Tümü"nde çıkar: önceden her süzgeçte çıktığı için süzgeçe tıklamak hiçbir şeyi değiştirmiyor gibiydi.
    var transferListEmptyState: TransferListEmptyState? { transferListEmptyState(visible: visibleTransfers) }

    /// Karşılama ekranı mı (`transferListEmptyState == .welcome`). Madde 530: karşılama yalnızca hiç aktarım yokken çıkar,
    /// gösterilen aktarımlara bakılmaz: ana pencere her yenilemede bütün listeyi yalnızca bunun için süzüp sıralamasın.
    var showsWelcome: Bool { transferListEmptyState(visible: []) == .welcome }

    /// Madde 530: liste, gösterdiği aktarımları (`visibleTransfers`) bir kez hesaplar ve boş hâli onlardan çıkarır; liste
    /// yalnızca gerektiğinde istenir (sunucu ve karşılama ekranında hiç).
    func transferListEmptyState(visible: @autoclosure () -> [Transfer]) -> TransferListEmptyState? {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        switch sidebarSelection {
        case .home:
            return .welcome
        case .remote:
            return nil
        case .label(let label):
            guard visible().isEmpty else { return nil }
            if !query.isEmpty, transfers.contains(where: inSidebarScope) { return .labelSearch(query: query, label: label) }
            return .label(label)
        case .filter(let filter):
            if transfers.isEmpty, filter == .all { return .welcome }
            guard visible().isEmpty else { return nil }
            if !query.isEmpty, transfers.contains(where: filter.matches) { return .search(query: query, filter: filter) }
            return .filter(filter)
        }
    }

    // MARK: - Oturumlar ve bağlantıyı kesme (Cyberduck'taki Disconnect, ⌘Y)

    /// rclone önbellekteki arka ucu bu kadar süre kullanılmayınca kendisi bırakır (`--fs-cache-expire-duration`, 5 dk).
    static let sessionLifetime: TimeInterval = 300

    func touchSession(_ name: String) {
        sessionUse[name] = Date()
        if !openSessions.contains(name) { openSessions.insert(name) }
    }

    /// Aktarımın kullandığı bağlantılar ("ad:yol" biçimindeki rclone adları).
    private func remoteNames(of spec: RcloneSpec) -> [String] {
        [spec.srcFs, spec.dstFs].compactMap { fs in
            guard let colon = fs.firstIndex(of: ":") else { return nil }
            let name = String(fs[..<colon])
            return remotes.contains { $0.name == name } ? name : nil
        }
    }

    /// Oturum işaretlerini günceller; aktarımları biten, bağlantısı kesilmiş bağlantılar rclone'un önbelleğinden bırakılır.
    func updateSessions() async {
        for record in records.values where record.status.isActive {
            if let spec = record.rclone { remoteNames(of: spec).forEach { touchSession($0) } }
        }
        if !lingeringJobs.isEmpty, let client = await rclone.client {
            for job in lingeringJobs.keys where (try? await client.jobStatus(job))?.finished != false {
                lingeringJobs[job] = nil
            }
        }
        for name in pendingDisconnects where !isRemoteBusy(name) {
            // Durum beklemeden önce yazılır: bırakma sürerken başka bir yenileme oturumu açık göstermesin.
            pendingDisconnects.remove(name)
            sessionUse[name] = nil
            openSessions.remove(name)
            try? await rclone.client?.dropCachedBackend(name)
        }
        let now = Date()
        var open = Set<String>()
        for (name, used) in sessionUse {
            // Açık oturumlar bütün tarayıcılarınkidir (madde 37).
            if pendingDisconnects.contains(name) || browserSessions.contains(where: { $0.browser?.remote.name == name })
                || now.timeIntervalSince(used) < Self.sessionLifetime {
                open.insert(name)
            } else {
                sessionUse[name] = nil
            }
        }
        if open != openSessions { openSessions = open }
    }

    /// Bağlantıyı kullanan bir rclone işi süren, başlatılan ya da durdurulmakta olan aktarım var: arka ucu bırakmak için
    /// beklenir (iş bitmeden bırakılırsa bağlantısı rclone'un boşta kalma süresi dolana kadar açık kalırdı).
    private func isRemoteBusy(_ name: String) -> Bool {
        lingeringJobs.values.contains { $0.contains(name) } || records.values.contains { record in
            guard let spec = record.rclone, remoteNames(of: spec).contains(name) else { return false }
            return record.status.isActive || startingRcloneTransfers.contains(record.id) || stoppingRcloneTransfers[record.id] != nil
        }
    }

    /// Kesilebilecek bağlantı: verilen ad, yoksa tarayıcıda açık ya da (ana pencerede) kenar çubuğunda seçili olan.
    func disconnectTarget(_ name: String? = nil, in session: BrowserSession? = nil) -> String? {
        let session = session ?? mainBrowser
        let candidate = name ?? session.browser?.remote.name ?? (session.isMain ? selectedRemoteName : nil)
        guard let candidate, browserSessions.contains(where: { $0.browser?.remote.name == candidate }) || openSessions.contains(candidate)
        else { return nil }
        return candidate
    }

    /// Bağlantıyı keser. Süren aktarımlar sessizce kesilmez: sürsünler mi, duraklatılsınlar mı diye sorulur (ikisinde de veri
    /// kaybolmaz). Ayarlarda istenmişse aktarım yokken de onay alınır.
    /// - Parameter session: Soran tarayıcı (madde 37); soru onda gösterilir.
    func requestDisconnect(_ name: String? = nil, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let name = disconnectTarget(name, in: session) else { return }
        let active = records.values.filter { record in
            record.status.isActive && record.rclone.map { remoteNames(of: $0).contains(name) } == true
        }.count
        if active > 0 {
            showAlert(AlertItem(
                title: settings.t(.disconnectTransfersTitle, OpenSafety.visibleName(name)), message: settings.t(.disconnectTransfersMessage, active),
                actionTitle: settings.t(.disconnectKeepTransfers), action: { [weak self] in Task { await self?.disconnect(name, stopTransfers: false) } },
                secondaryTitle: settings.t(.disconnectStopTransfers),
                secondaryAction: { [weak self] in Task { await self?.disconnect(name, stopTransfers: true) } }), in: session)
        } else if settings.confirmDisconnect {
            showAlert(AlertItem(
                title: settings.t(.disconnectConfirmTitle, OpenSafety.visibleName(name)), message: settings.t(.disconnectConfirmMessage),
                actionTitle: settings.t(.browserDisconnect), action: { [weak self] in Task { await self?.disconnect(name, stopTransfers: false) } }),
                      in: session)
        } else {
            Task { await disconnect(name, stopTransfers: false) }
        }
    }

    /// Tarayıcı oturumunu bitirir ve rclone'un bu bağlantı için önbellekte tuttuğu arka ucu bırakır (boştaki FTP, SFTP ve
    /// SMB bağlantıları kapanır; başka bağlantılara ve onların işlerine dokunulmaz). `stopTransfers` ise bu bağlantının
    /// aktarımları önce duraklatılır; değilse sürer ve arka uç onlar bitince bırakılır.
    func disconnect(_ name: String, stopTransfers: Bool) async {
        // Tarayıcı oturumu hemen biter (bu bağlantıyı gösteren her pencerede, madde 37; başka bağlantılara dokunulmaz);
        // aktarımların durması (rclone işi bitene kadar) ardından beklenir.
        for session in browserSessions where session.browser?.remote.name == name {
            session.browser = nil
            session.selection = []
            session.disconnectedRemote = name
        }
        if stopTransfers {
            let ids = Set(records.values.filter { record in
                record.status.isActive && record.rclone.map { remoteNames(of: $0).contains(name) } == true
            }.map(\.id))
            await pauseNow(ids)
        }
        sessionUse[name] = nil
        if isRemoteBusy(name) {
            pendingDisconnects.insert(name)
        } else {
            pendingDisconnects.remove(name)
            openSessions.remove(name)
            try? await rclone.client?.dropCachedBackend(name)
        }
        await updateSessions()
    }

    /// Bağlantısı kesilen bağlantıyı tarayıcıda yeniden açar.
    func reconnect(_ name: String, in session: BrowserSession? = nil) {
        selectRemote(name, in: session)
    }

    // MARK: - Yerel ağdaki sunucular (Bonjour)

    /// Taramayı başlatır (ayar açılınca ya da açılışta ayar açıksa). İlk taramada macOS yerel ağ izni ister.
    func startNearbyDiscovery() {
        guard bonjour == nil else { return }
        let browser = BonjourBrowser()
        bonjour = browser
        browser.start { [weak self] servers in
            Task { @MainActor in
                guard let self, self.bonjour === browser else { return }
                self.nearbyServers = servers
            }
        }
        scheduleNearbyQuietNotice()
    }

    /// Sunucu çıkmazsa bir süre sonra "Aranıyor…" yerine "Sunucu bulunamadı" gösterilir; tarama arka planda sürer.
    func scheduleNearbyQuietNotice() {
        nearbySearchIsQuiet = false
        nearbyQuietTask?.cancel()
        nearbyQuietTask = Task { [weak self] in
            try? await Task.sleep(for: Self.nearbyQuietInterval)
            guard !Task.isCancelled, let self else { return }
            self.nearbySearchIsQuiet = true
        }
    }

    func stopNearbyDiscovery() {
        bonjour?.stop()
        bonjour = nil
        nearbyServers = []
        nearbyQuietTask?.cancel()
        nearbyQuietTask = nil
        nearbySearchIsQuiet = false
    }

    /// Sunucunun adresi çözülür, bağlantı sayfası sunucu ve kapı (WebDAV'da adres) doldurulmuş olarak açılır.
    func openNearby(_ server: NearbyServer) async {
        do {
            let resolved = try await resolveNearby(server)
            newConnectionRequest = NewConnectionRequest(draft: server.draft(resolved: resolved, existingNames: Set(remotes.map(\.name))))
        } catch {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.nearbyResolveFailed, OpenSafety.visibleName(server.name)))
        }
    }

    func nearbyForPreview(_ servers: [NearbyServer]) { nearbyServers = servers }

    // MARK: - Paylaşım bağlantıları

    /// Öğe için paylaşım bağlantısı oluşturulabilir: arka uç `PublicLink` destekler; imzalı bağlantılar (S3, B2, Azure)
    /// klasörler için verilmez.
    func canShareLink(_ entry: RemoteEntry, in session: BrowserSession? = nil) -> Bool {
        guard let remote = (session ?? mainBrowser).browser?.remote, remoteFeatures[remote.name]?.contains("PublicLink") == true else { return false }
        return !(entry.isDirectory && RemoteShareLink.signsLinks(type: remote.type))
    }

    func requestShareLink(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let remote = session.browser?.remote, canShareLink(entry, in: session) else { return }
        session.shareLinkRequest = ShareLinkRequest(remote: remote, entry: entry)
    }

    /// Bağlantıyı oluşturur ve panoya kopyalar.
    func createShareLink(_ request: ShareLinkRequest, expiry: ShareLinkExpiry?) async throws -> RemoteShareLink {
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        let link = try await client.publicLink(request.remote, path: request.entry.path, expire: expiry)
        touchSession(request.remote.name)
        copyText(link.url.absoluteString)
        return link
    }

    func featuresForPreview(_ remote: String, _ features: Set<String>) { remoteFeatures[remote] = features }

    /// Bağlantının özelliklerini ve ad kuralını bir kez okur (tarayıcı listelediğinde; başarısız okuma bir sonraki
    /// listelemede yeniden denenir). Okunamazsa yüklemeler sunucudaki adları büyük küçük harf ayrımsız karşılaştırır.
    private func loadRemoteFeatures(_ remote: RemoteConnection, client: RcloneClient) async {
        guard remoteFeatures[remote.name] == nil || remoteNameCases[remote.name] == nil else { return }
        let generation = remoteNameCaseGeneration
        do {
            let features = try await readFeatures(client, remote)
            remoteFeatures[remote.name] = features.enabled
            featureReadFailures.remove(remote.name)
            guard generation == remoteNameCaseGeneration else { return }
            var nameCase = features.nameCase
            // Madde 150: rclone'un yerel arka ucu macOS'te birim ne olursa olsun ayrımsız der; klasörün birimi kendi kuralını
            // söyler. Okunamazsa rclone'un yanıtı kalır (güvenli taraf). Ağ birimi yanıt vermezse ana iş parçacığı beklemez.
            if let root = remoteLocalRoots[remote.name],
               let volume = await Task.detached(priority: .utility, operation: { LocalFolderNameCase.volumeRule(at: root) }).value,
               volume != nameCase {
                guard generation == remoteNameCaseGeneration else { return }
                appLog.info(.remote, volume == .sensitive
                    ? "A local folder's volume tells upper and lower case apart although rclone reported otherwise; uploads keep both names"
                    : "A local folder's volume does not tell upper and lower case apart although rclone reported otherwise; uploads ask")
                nameCase = volume
            }
            guard generation == remoteNameCaseGeneration else { return }
            remoteNameCases[remote.name] = nameCase
            if nameCase == .unreported {
                appLog.info(.remote, "rclone did not report whether a server tells upper and lower case apart; uploads treat it as one that does not")
            }
        } catch {
            // Her listelemede yeniden denenir; günlüğe bir kez yazılır.
            guard featureReadFailures.insert(remote.name).inserted else { return }
            let (kind, detail) = AppLog.describe(error)
            appLog.warning(.remote, "Could not read a server's features (\(kind)); uploads treat its names as case-insensitive", detail: detail)
        }
    }

    /// Yüklemeler bu bağlantıda sunucudaki adları büyük küçük harf ayrımsız karşılaştırır (madde 136): rclone açıkça
    /// ayrımlı demedikçe (`CaseInsensitive: false`) evet.
    func uploadNamesIgnoreCase(on remote: RemoteConnection) -> Bool {
        remoteNameCases[remote.name]?.ignoresCase ?? true
    }

    /// Madde 148: rclone SFTP, FTP ve WebDAV için sunucunun yazdığı disk ne olursa olsun `CaseInsensitive: false` der (macOS,
    /// Windows ya da NAS'taki bir sunucu "Rapor.pdf"i yüklerken "rapor.pdf"nin yerine yazar). Ayrımlı denen sunucuda adı
    /// sunucudakinden yalnızca harfleriyle ayrılan yüklenen adlar önce sorulur (`operations/stat`): sunucu listede olmayan
    /// tam adı bulursa adları ayrımsız karşılaştırıyordur ve bağlantı `fsinfo` yanıtı gibi ayrımsız hatırlanır (aynı yer,
    /// yapılandırma değişince unutulur). Soru başarısız olursa bu yükleme ayrımsız karşılaştırır (sorar, üzerine yazmaz).
    /// - Returns: Yükleme sunucudaki adları ayrımsız karşılaştırır.
    func uploadNamesIgnoreCase(on remote: RemoteConnection, folder: String, probing names: [String]) async -> Bool {
        // Madde 150: yerel klasörde yükleme klasörünün birimi söyler. rclone'un yerel arka ucu macOS'te kendini ayrımsız sayıp
        // `operations/stat`'ta harf ayrımsız arar: büyük küçük harfi ayıran APFS'te "Rapor.pdf" sorulunca "rapor.pdf"yi verdi.
        if let root = remoteLocalRoots[remote.name] {
            let path = (root as NSString).appendingPathComponent(folder)
            if let volume = await Task.detached(priority: .utility, operation: { LocalFolderNameCase.volumeRule(at: path) }).value {
                return volume.ignoresCase
            }
        }
        let generation = remoteNameCaseGeneration
        for name in names {
            let path = RemotePath.join(folder, name)
            let found: RemoteEntry?
            do {
                if let statUploadName {
                    found = try await statUploadName(remote, path)
                } else {
                    guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
                    found = try await client.stat(remote, path: path)
                    touchSession(remote.name)
                }
            } catch {
                let (kind, detail) = AppLog.describe(error)
                appLog.warning(.remote, "Could not ask a server about a name that differs only in case (\(kind)); this upload asks about it",
                               detail: detail)
                return true
            }
            guard found != nil else { continue }
            if generation == remoteNameCaseGeneration, remoteNameCases[remote.name] == .sensitive {
                remoteNameCases[remote.name] = .insensitive
                appLog.info(.remote, "A server reported as case-sensitive found a name that differs only in case; uploads treat it as one that does not")
            }
            return true
        }
        return uploadNamesIgnoreCase(on: remote)
    }

    /// Testler ve ekran dışı çizim için.
    func nameCaseForPreview(_ remote: String, _ nameCase: RemoteNameCase?) { remoteNameCases[remote] = nameCase }

    /// Kenar çubuğunda seçili bağlantının adı.
    var selectedRemoteName: String? {
        if case .remote(let name) = sidebarSelection { return name }
        return nil
    }

    var isBrowsingRemote: Bool {
        if case .remote = sidebarSelection { return true }
        return false
    }

    var currentFilter: TransferFilter {
        if case .filter(let filter) = sidebarSelection { return filter }
        return .all
    }

    // MARK: - Uzak bağlantılar

    func refreshRemotes() async {
        guard let client = await rclone.client else { return }
        var pathsChanged = false
        if let (list, paths, fingerprints, localRoots) = try? await client.remotesAndPaths(
            home: FileManager.default.homeDirectoryForCurrentUser, workingDirectory: rclone.stateDirectory) {
            remoteLocalRoots = localRoots
            // Yapılandırma kum havuzunun kapsamadığı bir yerel klasör ya da anahtar dosyası adlandırıyor olabilir.
            pathsChanged = rcloneConfigPathsChanged(paths)
            // Bir bölüm eklendi, silindi ya da değişti (ör. alias başka bir yere gösteriyor): sunucuların ad kuralları
            // yeniden okunur (madde 136); o zamana dek yüklemeler adları ayrımsız karşılaştırır.
            if remoteConfigFingerprints != fingerprints {
                remoteConfigFingerprints = fingerprints
                remoteNameCases = [:]
                remoteNameCaseGeneration += 1
            }
            // Kurulumu süren yeni bağlantı gizlenir; yeniden oturum açılan bağlantı listede kalır.
            let settingUp = remoteSetup.flatMap { $0.mode == .create ? $0.name : nil }
            let hidden = removingRemotes.union(settingUp.map { [$0] } ?? [])
            let updated = list.filter { !hidden.contains($0.name) }
            if updated != remotes {
                remotes = updated
                // Siri cümlelerindeki bağlantı adları (madde 98).
                refreshShortcutParameters()
            }
            if let local = try? await client.remotesOnThisMac(), local != remotesOnThisMac { remotesOnThisMac = local }
            // Açık tarayıcılardaki bağlantının bilgileri (ör. yeniden oturum açınca istemci kimliği) güncel tutulur.
            for session in browserSessions {
                if let open = session.browser?.remote, let current = updated.first(where: { $0.name == open.name }), current != open {
                    session.browser?.remote = current
                }
            }
        }
        if case .remote(let name) = sidebarSelection, !remotes.contains(where: { $0.name == name }) {
            sidebarSelection = .filter(.all)
            mainBrowser.browser = nil
        }
        // Silinen bağlantıyı gösteren tarayıcı pencereleri boşalır.
        for session in browserWindows.values {
            if let open = session.browser?.remote.name, !remotes.contains(where: { $0.name == open }) { session.browser = nil }
        }
        // rclone boştaysa kum havuzu hemen genişletilir (bağlantı listesi yenilenip tarayıcı açılmadan önce).
        if pathsChanged, !sandboxRestarts.contains(.rclone) { await reconcileSandboxGrants() }
    }

    /// Bağlantıyı tarayıcıda açar. - Parameter path: Açılacak klasör (geçmiş, son bağlantı); verilmezse tarayıcı bu
    /// bağlantıda zaten açıksa olduğu yerde kalır, değilse başlangıç klasöründe açılır.
    /// - Returns: Başlayan listeleme (madde 97'nin yüklemeleri onu bekler); tarayıcı zaten oradaysa nil.
    @discardableResult
    func selectRemote(_ name: String, path: String? = nil, in session: BrowserSession? = nil) -> Task<Void, Never>? {
        let session = session ?? mainBrowser
        guard let remote = remotes.first(where: { $0.name == name }) else { return nil }
        session.disconnectedRemote = nil
        pendingDisconnects.remove(name)
        let folder = path.map(RemotePath.normalized)
        if session.browser?.remote.name != remote.name || (folder != nil && folder != session.browser?.path) {
            session.browser = RemoteBrowserState(remote: remote, path: folder ?? settings.startFolder(for: name))
            session.selection = []
            session.renamingEntry = nil
            resetBrowserSearch(in: session)
            return Task { await reloadBrowser(in: session) }
        }
        return nil
    }

    /// Bağlantıyı bu klasörde açar ve (`show` ise) kenar çubuğunda seçer (geçmiş ve açılışta son bağlantı).
    func openRemote(_ name: String, path: String, show: Bool = true) {
        guard remotes.contains(where: { $0.name == name }) else { return }
        selectRemote(name, path: path)
        if show {
            presentMainWindow()
            sidebarSelection = .remote(name)
        }
    }

    /// Klasörü açar. - Parameter recordsHistory: Geçerli klasör Geri geçmişine eklenir ve İleri geçmişi temizlenir
    /// (Finder'daki gibi); Geri, İleri ve açılıştaki geri dönüş eklemez.
    func navigate(to path: String, recordsHistory: Bool = true, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard var state = session.browser else { return }
        let target = RemotePath.normalized(path)
        if recordsHistory, target != state.path {
            state.back.append(state.path)
            if state.back.count > Self.browserHistoryLimit { state.back.removeFirst(state.back.count - Self.browserHistoryLimit) }
            state.forward = []
        }
        state.path = target
        state.entries = []
        state.error = nil
        session.browser = state
        session.selection = []
        session.renamingEntry = nil
        resetBrowserSearch(in: session)
        Task { await reloadBrowser(in: session) }
    }

    /// Geri ve İleri geçmişinin en çok uzunluğu.
    static let browserHistoryLimit = 100

    /// Geri (⌘[): önceki klasör; geçerli klasör İleri geçmişine girer.
    func goBack(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard var state = session.browser, let previous = state.back.popLast() else { return }
        state.forward.append(state.path)
        session.browser = state
        navigate(to: previous, recordsHistory: false, in: session)
    }

    /// İleri (⌘]).
    func goForward(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard var state = session.browser, let next = state.forward.popLast() else { return }
        state.back.append(state.path)
        session.browser = state
        navigate(to: next, recordsHistory: false, in: session)
    }

    func open(_ entry: RemoteEntry, in session: BrowserSession? = nil) {
        if entry.isDirectory { navigate(to: entry.path, in: session) } else { download([entry], in: session) }
    }

    /// Tarayıcıdaki klasörü yeniden listeler. Listelemeler üst üste binebilir (yeniden adlandırma, yükleme bitişi, Yenile):
    /// yalnızca en son başlayan listeleme tarayıcıya yazılır. Önce başlayıp sonra biten eski bir liste (ör. değişiklikten
    /// önce başlamış olan) yenisinin üzerine yazmaz ve yükleniyor göstergesini yenisi sürerken kapatmaz.
    func reloadBrowser(in session: BrowserSession? = nil) async {
        let session = session ?? mainBrowser
        // rclone kum havuzu için yeniden başlatılıyorsa (ör. yeni eklenen yerel klasör bağlantısı) bitmesi beklenir: o sırada
        // istemci yoktur ve klasör "motora ulaşılamıyor" hatasıyla boş kalırdı.
        for _ in 0..<300 where sandboxRestarts.contains(.rclone) { try? await Task.sleep(for: .milliseconds(100)) }
        // Durum rclone beklendikten sonra okunur: bu arada açılan başka bir klasör eski durumla geri alınmaz.
        guard let client = await rclone.client else {
            if session.browser != nil { session.browser?.error = settings.t(.errorEngineUnreachable) }
            return
        }
        guard let state = session.browser else { return }
        session.listing += 1
        let listing = session.listing
        session.browser?.isLoading = true
        func isCurrent() -> Bool {
            listing == session.listing && session.browser?.remote.name == state.remote.name && session.browser?.path == state.path
        }
        do {
            let entries = try await listFolder(client, state.remote, state.path)
            touchSession(state.remote.name)
            await loadRemoteFeatures(state.remote, client: client)
            guard isCurrent() else { return }
            session.browser?.entries = entries.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            session.browser?.error = nil
            // Çalışma alanı (madde 41) ve geçmiş (madde 52): açılan klasör hatırlanır (son bağlantı yalnızca ana pencerede).
            session.restoringPath = nil
            if !session.isClosed { browserOpened(state.remote.name, path: state.path, in: session) }
        } catch {
            guard isCurrent() else { return }
            // Açılışta geri yüklenen klasör artık yoksa (silindi, taşındı) başlangıç klasörüne dönülür.
            if let restoring = session.restoringPath, restoring.remote == state.remote.name, restoring.path == state.path {
                session.restoringPath = nil
                let start = settings.startFolder(for: state.remote.name)
                if start != state.path {
                    session.browser?.isLoading = false
                    navigate(to: start, recordsHistory: false, in: session)
                    return
                }
            }
            session.browser?.entries = []
            session.browser?.error = settings.engineError(error)
        }
        session.browser?.isLoading = false
    }

    func chooseUpload(in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard session.browser != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = settings.t(.browserUpload)
        // Madde 103: klasörlerdeki sembolik bağlar bu yükleme için seçilir (Ayarlar'daki seçenekle başlar).
        let option = UploadPanel.symlinkOption(settings)
        panel.accessoryView = option.view
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return }
        requestUpload(panel.urls, in: session, symlinks: UploadPanel.chosen(option.popUp, settings: settings))
    }

    func makeFolder(named name: String, in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let state = session.browser else { return }
        let clean = UniqueName.sanitized(name)
        // Madde 93: denetim karakterli ad sunucuya gönderilmez.
        if let problem = UniqueName.remoteNameProblem(clean) {
            showAlert(AlertItem(title: settings.t(.errorTitle), message: settings.engineError(problem)), in: session)
            return
        }
        Task {
            let (failure, long) = await withBrowserActivity(.creating, item: clean, in: session) { _ -> Error? in
                do {
                    guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
                    try await client.makeDirectory(state.remote, path: RemotePath.join(state.path, clean))
                    await reloadAfterChange(in: session, remote: state.remote.name, folders: [state.path])
                    return nil
                } catch {
                    return error
                }
            }
            reportBrowserJob(failure == nil ? settings.t(.notifyCreatedRemote, OpenSafety.visibleName(clean)) : nil,
                             systemImage: "folder.badge.plus", toast: false, long: long, remote: state.remote.name, in: session)
            if let failure { showAlert(AlertItem(error: failure, settings: settings), in: session) }
        }
    }

    /// Uzak öğeleri siler (çoğu sunucuda kalıcıdır; önce onay istenir).
    func requestDeleteRemote(_ entries: [RemoteEntry], in session: BrowserSession? = nil) {
        let session = session ?? mainBrowser
        guard let state = session.browser, !entries.isEmpty else { return }
        showAlert(AlertItem(
            title: settings.t(.deleteRemoteTitle, entries.count),
            message: settings.t(.deleteRemoteMessage, state.remote.name) + "\n"
                + entries.prefix(5).map { OpenSafety.visibleName($0.name) }.joined(separator: "\n"),
            actionTitle: settings.t(.deleteRemoteButton),
            action: { [weak self] in
                Task { await self?.deleteRemote(entries, in: state.remote, session: session) }
            },
            isDestructive: true
        ), in: session)
    }

    private func deleteRemote(_ entries: [RemoteEntry], in remote: RemoteConnection, session: BrowserSession) async {
        guard let client = await rclone.client else { return }
        let targets = entries.filter { !RemotePath.normalized($0.path).isEmpty }
        // Madde 534: iş sürerken tarayıcının ilerleme kartında görünür; klasörlerde silinen dosyalar sayılır.
        let (outcome, long) = await withBrowserActivity(.deleting, total: targets.count, in: session) { activity in
            var deleted = 0
            var failures: [String] = []
            for entry in targets {
                activity.item = entry.name
                do {
                    if entry.isDirectory {
                        let before = activity.files
                        try await client.purge(remote, path: entry.path) { @MainActor count in activity.files = before + count }
                    } else {
                        try await client.deleteFile(remote, path: entry.path)
                    }
                    deleted += 1
                } catch {
                    failures.append(settings.engineError(error))
                }
                activity.done += 1
            }
            session.selection = []
            await reloadAfterChange(in: session, remote: remote.name, folders: entries.map { RemotePath.parent($0.path) })
            return (deleted: deleted, failures: failures)
        }
        if outcome.deleted > 0 || !outcome.failures.isEmpty {
            reportBrowserJob(outcome.deleted > 0 ? settings.t(.toastDeletedRemote, outcome.deleted) : nil, systemImage: "trash",
                             long: long, remote: remote.name, in: session)
        }
        if let first = outcome.failures.first { showAlert(AlertItem(title: settings.t(.errorTitle), message: first), in: session) }
    }

    func beginNewConnection() {
        presentMainWindow()
        newConnectionRequest = NewConnectionRequest()
    }

    /// Bağlantıyı rclone yapılandırmasına ekler ve tarayıcıda açar (başlangıç klasörüyle).
    func addConnection(_ draft: ConnectionDraft) async throws {
        guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        // Madde 520 (d): kullanıcının bu sayfada verdiği anahtar dosyası sorulmadan okunur.
        approveReadItems(chosenIn: draft)
        try await client.createRemote(name: name, type: draft.kind.backend, parameters: draft.parameters)
        settings.setStartFolder(draft.startFolder, for: name)
        await refreshRemotes()
        sidebarSelection = .remote(name)
        selectRemote(name)
    }

    // MARK: - Düzenleme ve çoğaltma

    /// Bağlantı Düzenle sayfası (Cyberduck'ta ⌘E): değerler yapılandırmadan okunur, gizli değerler gösterilmez.
    func beginEditConnection(_ name: String) async {
        guard let client = await rclone.client else {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.errorEngineUnreachable))
            return
        }
        do {
            let section = try await client.section(name)
            let draft = ConnectionDraft.editing(name: name, section: section, startFolder: settings.startFolder(for: name))
                ?? ConnectionDraft(name: name, startFolder: settings.startFolder(for: name))
            newConnectionRequest = NewConnectionRequest(draft: draft, mode: .edit(name: name, section: section))
        } catch {
            alert = AlertItem(error: error, settings: settings)
        }
    }

    /// Bağlantının kopyası: ayarları ve parolaları yeni adla kopyalanır. Tarayıcıda oturum açılan hizmetlerde oturum
    /// belirteci kopyalanmaz (iki bağlantı aynı belirteci yenileyince biri geçersiz kalabilir; ör. Box): sayfa aynı hizmet
    /// ve istemci kimliğiyle yeni bir oturum açmak üzere açılır.
    func beginDuplicateConnection(_ name: String) async {
        guard let client = await rclone.client else {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.errorEngineUnreachable))
            return
        }
        do {
            let section = try await client.section(name)
            let copyName = ConnectionDraft.copyName(of: name, existing: Set(remotes.map(\.name)))
            let startFolder = settings.startFolder(for: name)
            guard var draft = ConnectionDraft.editing(name: copyName, section: section, startFolder: startFolder) else {
                // Tanınmayan arka uç: bölüm olduğu gibi kopyalanır.
                newConnectionRequest = NewConnectionRequest(draft: ConnectionDraft(name: copyName, startFolder: startFolder),
                                                            mode: .duplicate(section: section))
                return
            }
            if draft.profile.usesSetupFlow {
                if let own = section["client_id"], !own.isEmpty, !(remotes.first { $0.name == name }?.usesDescarcatorClient(oauthRegistrations) ?? false) {
                    draft.values[.clientID] = own
                    draft.values[.clientSecret] = section["client_secret"]
                } else {
                    draft.values[.clientID] = nil
                }
                newConnectionRequest = NewConnectionRequest(draft: draft)
            } else {
                newConnectionRequest = NewConnectionRequest(draft: draft, mode: .duplicate(section: section))
            }
        } catch {
            alert = AlertItem(error: error, settings: settings)
        }
    }

    /// Düzenlenen ya da çoğaltılan bağlantıyı kaydeder. Ad değişirse süren aktarım olmamalı; sıradaki ve duraklatılmış
    /// aktarımlar ve başlangıç klasörü yeni ada taşınır.
    func saveConnection(_ draft: ConnectionDraft, mode: NewConnectionRequest.Mode) async throws {
        guard case .new = mode else {
            guard let client = await rclone.client else { throw EngineError.notFound(.rclone) }
            let name = draft.name.trimmingCharacters(in: .whitespaces)
            // Madde 520 (d): yalnızca kullanıcının bu sayfada değiştirdiği dosya alanı sorulmadan okunur.
            approveReadItems(chosenIn: draft, original: mode.section)
            switch mode {
            case .new:
                break
            case .edit(let previous, let section):
                if name != previous, hasActiveTransfers(on: previous) { throw ConnectionChangeError.transfersActive }
                // Bağlı birimin süreci eski adı kullanır; birim önce kaldırılmalı.
                if name != previous, volume(previous) != nil { throw ConnectionChangeError.mounted }
                // Liste yenilenince eski ad seçimden düşer; açık olduğu önceden bilinmeli.
                let wasOpen = mainBrowser.browser?.remote.name == previous || selectedRemoteName == previous
                let openWindows = browserWindows.values.filter { $0.browser?.remote.name == previous }
                try await client.saveRemote(name: name, edit: draft.edit(of: section), replacing: previous)
                settings.setStartFolder(nil, for: previous)
                settings.setStartFolder(draft.startFolder, for: name)
                if name != previous { moveReferences(from: previous, to: name) }
                await refreshRemotes()
                if wasOpen {
                    mainBrowser.browser = nil
                    sidebarSelection = .remote(name)
                    selectRemote(name)
                }
                // Tarayıcı pencereleri de bağlantıyı yeni adıyla açar (madde 37).
                for session in openWindows {
                    session.browser = nil
                    selectRemote(name, in: session)
                }
            case .duplicate(let section):
                try await client.saveRemote(name: name, edit: draft.edit(of: section))
                settings.setStartFolder(draft.startFolder, for: name)
                await refreshRemotes()
                sidebarSelection = .remote(name)
                selectRemote(name)
            }
            return
        }
        try await addConnection(draft)
    }

    /// Bağlantıyı kullanan sıradaki ya da süren aktarım var.
    func hasActiveTransfers(on remote: String) -> Bool {
        records.values.contains { record in
            guard record.status.isActive, let spec = record.rclone else { return false }
            return spec.srcFs.hasPrefix(remote + ":") || spec.dstFs.hasPrefix(remote + ":")
        }
    }

    /// Adı değişen bağlantının aktarım kayıtları (rclone işi, kaynak) yeni adı kullanır.
    private func moveReferences(from old: String, to new: String) {
        let oldFs = old + ":"
        let newFs = new + ":"
        func moved(_ text: String) -> String { text.hasPrefix(oldFs) ? newFs + text.dropFirst(oldFs.count) : text }
        for (id, record) in records where id.engine == .rclone {
            guard var spec = record.rclone, spec.srcFs.hasPrefix(oldFs) || spec.dstFs.hasPrefix(oldFs) else { continue }
            spec.srcFs = moved(spec.srcFs)
            spec.dstFs = moved(spec.dstFs)
            if var run = spec.sync {
                run.remoteFs = moved(run.remoteFs)
                run.remoteBackup = moved(run.remoteBackup)
                spec.sync = run
            }
            records[id]?.rclone = spec
            records[id]?.source = record.source.map(moved)
            recordsDirty = true
        }
        saveRecords(force: true)
        rebuildTransfers()
        settings.connectionHistory.rename(old, to: new)
        if settings.lastConnection == old { settings.lastConnection = new }
        // Eşitleme çiftleri ve sunucuda kalıcı kaldırma onayı bağlantıyla birlikte yeni ada geçer: eski ad boşta kalsaydı
        // sonradan o adla kurulan başka bir sunucu çiftleri ve onayı devralırdı.
        // İki yönlü çiftin taban çizgisi (bisync'in liste dosyaları) bağlantının adını taşır: yeni adla bulunmaz, çift
        // yeniden karşılaştırılır.
        for pair in syncPairs where pair.remote == old {
            updatePair(pair.id) {
                $0.remote = new
                if $0.mode == .twoWay {
                    $0.hasBaseline = false
                    $0.confirmed = false
                }
            }
        }
        if settings.serverRetentionConsent.remove(old) != nil { settings.serverRetentionConsent.insert(new) }
    }

    /// S3 ve Google Cloud Storage önerilerini rclone'dan bir kez okur (rclone çalışmıyorsa sonra yeniden denenir).
    func loadS3Hints() async {
        guard s3Hints.isEmpty, let client = await rclone.client, let hints = try? await client.connectionHints() else { return }
        s3Hints = hints.s3
        gcsHints = hints.gcs
    }

    // MARK: - Tarayıcıyla oturum açılan bağlantılar

    /// Google Drive, OneDrive, Dropbox, Box ya da pCloud bağlantısının kurulumunu başlatır; Yeni Bağlantı sayfası
    /// `remoteSetup`'ı izler. Bitince bağlantı seçilir ve sayfa kapanır.
    func beginRemoteSetup(_ draft: ConnectionDraft) async {
        await awaitSetupCleanup(draft.name.trimmingCharacters(in: .whitespaces))
        guard remoteSetup == nil, let client = await rclone.client else {
            if remoteSetup == nil { alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.errorEngineUnreachable)) }
            return
        }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        pendingStartFolders[name] = draft.startFolder
        let setup = RemoteSetup(name: name, profile: draft.profile,
                                usesDescarcatorClient: draft.usesDescarcatorClient(oauthRegistrations), client: client,
                                settings: settings, openURL: { [weak self] in self?.openURL($0) })
        start(setup, parameters: draft.parameters(using: oauthRegistrations))
    }

    private func start(_ setup: RemoteSetup, parameters: [String: String]) {
        configureSetup?(setup)
        setup.onFinish = { [weak self, weak setup] in
            guard let self, let setup else { return }
            await self.finishRemoteSetup(setup)
        }
        remoteSetup = setup
        setup.start(parameters: parameters)
    }

    /// Bağlantıda yeniden oturum açılabilir (tarayıcıda oturum açılan bir hizmet; hizmet hesabıyla kurulmamış).
    func canReauthorize(_ remote: RemoteConnection) -> Bool {
        remote.oauthService != nil && (remote.clientID != nil || remote.usesRcloneSharedClient)
    }

    /// Bağlantı rclone'un paylaşılan istemcisini kullanıyor ve hizmetin Descarcator kaydı var: tek tıkla geçilebilir.
    func offersDescarcatorClient(_ remote: RemoteConnection) -> Bool {
        remote.usesRcloneSharedClient && oauthRegistrations.client(forBackend: remote.type) != nil
    }

    /// Var olan bağlantıda yeniden oturum açar (Bağlantı sayfasında, yeni bağlantı gibi adım adım). Bağlantı rclone'un
    /// paylaşılan istemcisini kullanıyorsa ve hizmetin Descarcator kaydı varsa Descarcator'ın istemcisine geçilir;
    /// kendi istemci kimliği olan bağlantı onu korur. Vazgeçilirse ya da yeni oturum denenemezse bağlantı eski hâline
    /// döner (silinmez).
    /// - Parameter session: Tarayıcı penceresinin bildiriminden başlatıldıysa (madde 158) bağlantı sayfası ana penceredir:
    ///   önce o öne getirilir (`beginSyncPair` gibi).
    func beginReauthorization(_ name: String, from session: BrowserSession? = nil) async {
        if let session, !session.isMain { presentMainWindow() }
        await awaitSetupCleanup(name)
        guard remoteSetup == nil, let client = await rclone.client else {
            if remoteSetup == nil { alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.errorEngineUnreachable)) }
            return
        }
        do {
            let original = try await client.section(name)
            guard let type = original["type"], let profile = ConnectionProfile.matching(type: type, values: original),
                  let remote = remotes.first(where: { $0.name == name }), canReauthorize(remote) else {
                return
            }
            let switches = offersDescarcatorClient(remote)
            let parameters = switches ? oauthRegistrations.parameters(forBackend: type) : [:]
            let setup = RemoteSetup(name: name, profile: profile,
                                    mode: .reauthorize(original: original),
                                    usesDescarcatorClient: switches || remote.usesDescarcatorClient(oauthRegistrations),
                                    client: client, settings: settings, openURL: { [weak self] in self?.openURL($0) })
            // Ana penceredeki kenar çubuğundan ya da tarayıcı uyarısından başlatılır (tarayıcı penceresinden gelince ana pencere
            // yukarıda öne getirildi).
            start(setup, parameters: parameters)
            // Sayfa zaten açıksa (Yeniden Dene) yenisi açılmaz: kapanan sayfa kurulumu durdururdu.
            if newConnectionRequest == nil { newConnectionRequest = NewConnectionRequest() }
        } catch {
            alert = AlertItem(error: error, settings: settings)
        }
    }

    /// Başarısız kurulumu yeniden dener: yeni bağlantıda form yeniden gösterilir, yeniden oturum açma baştan başlar.
    func retryRemoteSetup() {
        guard let setup = remoteSetup else { return }
        guard case .reauthorize = setup.mode else {
            cancelRemoteSetup()
            return
        }
        remoteSetup = nil
        Task {
            await setup.cancel()
            await beginReauthorization(setup.name)
        }
    }

    private func finishRemoteSetup(_ setup: RemoteSetup) async {
        guard remoteSetup === setup else { return }
        remoteSetup = nil
        newConnectionRequest = nil
        await refreshRemotes()
        if setup.mode.isReauthorization {
            showToast(settings.t(.toastReauthorized, OpenSafety.visibleName(setup.name)), systemImage: "checkmark.circle.fill")
            await reloadSessions(showing: setup.name)
        } else {
            settings.setStartFolder(pendingStartFolders.removeValue(forKey: setup.name), for: setup.name)
            sidebarSelection = .remote(setup.name)
            selectRemote(setup.name)
        }
        if let notice = setup.notice {
            alert = AlertItem(title: settings.t(.setupNoticeTitle), message: OpenSafety.visibleName(notice))
        }
    }

    /// Kurulumdan vazgeçer (sayfa kapanınca da çağrılır): oturum açma durdurulur, yarım bağlantı silinir (yeniden oturum
    /// açmada bağlantı eski hâline döner).
    func cancelRemoteSetup() {
        guard let setup = remoteSetup else { return }
        remoteSetup = nil
        let removes = setup.mode == .create
        if removes {
            removingRemotes.insert(setup.name)
            pendingStartFolders[setup.name] = nil
        }
        let previous = setupCleanups[setup.name]
        let cleanup = Task {
            await previous?.value
            await setup.cancel()
            if removes { removingRemotes.remove(setup.name) }
            await refreshRemotes()
        }
        setupCleanups[setup.name] = cleanup
        Task {
            await cleanup.value
            if setupCleanups[setup.name] == cleanup { setupCleanups[setup.name] = nil }
        }
    }

    /// Bu adla vazgeçilen kurulumun temizliği bitene kadar bekler.
    func awaitSetupCleanup(_ name: String) async {
        await setupCleanups[name]?.value
    }

    // MARK: - rclone yapılandırması ve şifreleme

    private var configBackupDirectory: URL {
        supportDirectory.appendingPathComponent("rclone", isDirectory: true).appendingPathComponent("config-backups", isDirectory: true)
    }

    /// Yapılandırmayı şifreleme ayarına göre hazırlar (`rclone rcd` başlamadan önce).
    /// - Boş ya da olmayan yapılandırma sormadan şifrelenir (ayar kapalı değilse).
    /// - Bağlantı içeren düz metin dosya, ayar açıksa yedeklenip şifrelenir; ayar hiç seçilmediyse bir kez sorulur.
    /// - Şifreli dosyanın parolası anahtar zincirinde yoksa rclone başlatılmaz.
    /// - Returns: rcd'ye verilecek parola komutu (anahtar zincirinde parola yoksa nil).
    private func prepareRcloneConfig(executable: URL) async throws -> String? {
        let config = settings.rcloneConfigURL
        let command = keychain.passwordCommandValue(for: config)
        let vault = RcloneConfigVault(executable: executable, config: config, keychain: keychain, sandbox: oneShotSandbox(for: .rclone))
        defer { rcloneConfigState = RcloneConfigFile.state(of: config) }
        switch RcloneConfigFile.state(of: config) {
        case .encrypted:
            guard await keychain.hasPassword(for: config) else { throw RcloneConfigError.passwordMissing }
            return command
        case .missing, .empty:
            guard settings.rcloneEncryptConfig != false else { break }
            do {
                pendingEncryptionNotice = try await vault.encrypt(backupDirectory: configBackupDirectory)
                rcloneConfigBackup = pendingEncryptionNotice ?? rcloneConfigBackup
                settings.rcloneEncryptConfig = true
                return command
            } catch {
                // Şifrelenemese de rclone düz metin yapılandırmayla çalışır; hata gösterilir.
                alert = AlertItem(error: error, settings: settings)
            }
        case .plain:
            if settings.rcloneEncryptConfig == nil { offersConfigEncryption = true }
            guard settings.rcloneEncryptConfig == true else { break }
            do {
                pendingEncryptionNotice = try await vault.encrypt(backupDirectory: configBackupDirectory)
                rcloneConfigBackup = pendingEncryptionNotice ?? rcloneConfigBackup
                return command
            } catch {
                alert = AlertItem(error: error, settings: settings)
            }
        }
        return await keychain.hasPassword(for: config) ? command : nil
    }

    /// Açılışta: şifrelenen yapılandırmanın yedeğini bildirir ya da düz metin yapılandırma için şifrelemeyi bir kez önerir.
    private func presentConfigEncryptionNotices() {
        guard alert == nil else { return }
        if let backup = pendingEncryptionNotice {
            pendingEncryptionNotice = nil
            alert = encryptionNotice(backup: backup)
        } else if offersConfigEncryption {
            offersConfigEncryption = false
            alert = AlertItem(
                title: settings.t(.encryptTitle), message: settings.t(.encryptMessage, OpenSafety.visibleName(settings.rcloneConfigURL.path)),
                actionTitle: settings.t(.encryptButton),
                action: { [weak self] in
                    Task {
                        guard let self else { return }
                        let previous = self.rcloneConfigBackup
                        if let failure = await self.applyRcloneEncryption(true) {
                            self.alert = AlertItem(title: self.settings.t(.errorTitle), message: failure)
                        } else if let backup = self.rcloneConfigBackup, backup != previous {
                            self.alert = self.encryptionNotice(backup: backup)
                        }
                    }
                },
                cancelTitle: settings.t(.encryptDecline),
                cancelAction: { [weak self] in self?.settings.rcloneEncryptConfig = false }
            )
        }
    }

    private func encryptionNotice(backup: URL) -> AlertItem {
        AlertItem(title: settings.t(.encryptedTitle), message: settings.t(.encryptedMessage, OpenSafety.visibleName(backup.path)),
                  actionTitle: settings.t(.buttonShowInFinder),
                  action: { NSWorkspace.shared.activateFileViewerSelecting([backup]) },
                  cancelTitle: settings.t(.buttonOK))
    }

    /// Şifrelemeyi açar ya da kapatır: rclone aktarımları duraklatılır, rclone durdurulur, yapılandırma şifrelenir
    /// (önce yedeklenir) ya da şifresi çözülür, rclone yeniden başlar.
    /// - Returns: Hata açıklaması; başarılıysa nil.
    @discardableResult
    func applyRcloneEncryption(_ enabled: Bool) async -> String? {
        let executable: URL
        if let info = engineInfos[.rclone] {
            executable = info.url
        } else {
            do {
                executable = try await EngineLocator.probe(.rclone, customPath: await enginePathToRun(.rclone),
                                                           sandbox: oneShotSandbox(for: .rclone)).url
            } catch {
                return settings.engineError(error)
            }
        }
        return await holdingRcloneRestarts {
            await interruptRcloneTransfers()
            await stopEngine(.rclone)
            var failure: String?
            let vault = RcloneConfigVault(executable: executable, config: settings.rcloneConfigURL, keychain: keychain,
                                          sandbox: oneShotSandbox(for: .rclone))
            do {
                if enabled {
                    // Yedeğin yeri Ayarlar'da ve Yeni Bağlantı sayfasında gösterilir.
                    if let backup = try await vault.encrypt(backupDirectory: configBackupDirectory) { rcloneConfigBackup = backup }
                } else {
                    try await vault.decrypt()
                }
                settings.rcloneEncryptConfig = enabled
            } catch {
                failure = settings.engineError(error)
            }
            await startEngine(.rclone)
            await refreshRemotes()
            return failure
        }
    }

    /// rclone'un yapılandırmasını değiştiren işlem: süren bir kum havuzu yeniden başlatması önce biter, işlem sürerken yenisi
    /// başlamaz (işlem rclone'u sonunda gereken klasörlerle kendisi başlatır). 2026-10-29: Şifrelemeyi Kaldır sürerken
    /// her yenilemedeki `reconcileSandboxGrants` rclone'u yeniden başlatıyordu; başlatma düz metne dönen dosyayı ayar henüz
    /// açıkken görüp yeniden şifreliyordu (`plainConfigIsEncryptedOnlyAfterConsent` ara sıra).
    func holdingRcloneRestarts<T>(_ operation: () async -> T) async -> T {
        for _ in 0..<300 where sandboxRestarts.contains(.rclone) { try? await Task.sleep(for: .milliseconds(100)) }
        let held = sandboxRestarts.insert(.rclone).inserted
        defer { if held { sandboxRestarts.remove(.rclone) } }
        return await operation()
    }

    /// Şifreli yapılandırmanın parolasını anahtar zincirine yazar (ya da değiştirir) ve rclone'u yeniden başlatır.
    /// - Returns: Hata açıklaması; başarılıysa nil.
    @discardableResult
    func storeRcloneConfigPassword(_ password: String) async -> String? {
        do {
            try await keychain.store(password, for: settings.rcloneConfigURL)
        } catch {
            return settings.engineError(error)
        }
        return await holdingRcloneRestarts {
            await interruptRcloneTransfers()
            await stopEngine(.rclone)
            await startEngine(.rclone)
            await refreshRemotes()
            if case .failed(let message) = engineStates[.rclone] { return message }
            return nil
        }
    }

    /// Terminal'de aynı yapılandırmayı kullanmak için kabuk satırları.
    var rcloneTerminalSetup: String {
        keychain.terminalSetup(for: settings.rcloneConfigURL, includeConfigPath: settings.rcloneConfigPath != nil)
    }

    /// rclone durdurulmadan önce süren aktarımları kesilmiş olarak duraklatır (sürdürülünce yeniden başlar).
    private func interruptRcloneTransfers() async {
        for (id, record) in records where id.engine == .rclone && record.status.isActive {
            if let job = record.rclone?.jobID { try? await rclone.client?.stopJob(job) }
            records[id]?.status = .paused
            records[id]?.note = .interrupted
            records[id]?.rclone?.jobID = nil
            rcloneProgress[id] = nil
        }
        recordsDirty = true
        rebuildTransfers()
    }

    /// rclone.conf'u (ve klasörünü) izler: Terminal'de ya da başka bir uygulamada eklenen bağlantılar hemen görünür.
    private func watchRcloneConfig() {
        let url = settings.rcloneConfigURL
        if configWatcher?.url == url { return }
        configWatcher?.stop()
        let watcher = FileChangeWatcher(url: url) { [weak self] in
            Task { @MainActor in await self?.rcloneConfigChanged() }
        }
        watcher.start()
        configWatcher = watcher
    }

    /// rclone.conf diskte değişti ya da uygulama etkinleşti: durum ve bağlantı listesi yenilenir (rclone rcd değişen
    /// dosyayı kendisi yeniden okur).
    func rcloneConfigChanged() async {
        guard launchTask != nil, !isTerminating else { return }
        rcloneConfigState = RcloneConfigFile.state(of: settings.rcloneConfigURL)
        await refreshRemotes()
    }

    func requestRemoveConnection(_ name: String) {
        // Bağlı birimin süreci bağlantıyı kullanır: önce birim kaldırılmalı (yüklenmemiş değişiklikler kaybolmasın).
        if volume(name) != nil {
            alert = AlertItem(title: settings.t(.errorTitle), message: settings.t(.connectionMounted))
            return
        }
        alert = AlertItem(
            title: settings.t(.removeConnectionTitle, OpenSafety.visibleName(name)), message: settings.t(.removeConnectionMessage),
            actionTitle: settings.t(.removeConnectionButton),
            action: { [weak self] in
                Task {
                    try? await self?.rclone.client?.deleteRemote(name)
                    self?.settings.setStartFolder(nil, for: name)
                    self?.settings.connectionHistory.removeRemote(name)
                    // Sunucuda kalıcı kaldırma onayı (madde 100) aynı adla kurulacak yeni bir bağlantıya geçmez.
                    self?.settings.serverRetentionConsent.remove(name)
                    self?.settings.retentionVersionFolders.removeAll { $0.hasPrefix(name + ":") }
                    if self?.settings.lastConnection == name { self?.settings.lastConnection = nil }
                    await self?.refreshRemotes()
                }
            },
            isDestructive: true
        )
    }

    // MARK: - Bildirimler

    /// Bildirim balonu (3 sn). Tarayıcı penceresinin işlemleri (madde 159) balonu o pencerede gösterir; ana pencerenin
    /// tarayıcısı, oturumsuz işler ve bu arada kapanan pencereler ana pencerenin balonunu kullanır.
    func showToast(_ message: String, systemImage: String, reveal: URL? = nil, putBack: [TrashedItem] = [],
                   in session: BrowserSession? = nil) {
        let shown = Toast(message: message, systemImage: systemImage, revealURL: reveal, putBack: putBack)
        let duration = putBack.isEmpty ? Self.toastDuration : Self.undoToastDuration
        if let session, !session.isMain, !session.isClosed {
            session.toast = shown
            session.toastTask?.cancel()
            session.toastTask = Task { [weak session] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                session?.toast = nil
            }
            return
        }
        toast = shown
        shownToasts.append(message)
        if shownToasts.count > Self.shownToastLimit { shownToasts.removeFirst(shownToasts.count - Self.shownToastLimit) }
        toastObserver?(shown)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    /// Bildirim balonunun görünme süresi (ana pencere ve tarayıcı pencereleri).
    static let toastDuration: Double = 3
    /// Geri Al düğmeli balonun süresi (madde 454): düğmeye basmaya zaman kalsın.
    static let undoToastDuration: Double = 8

    /// - Parameter sound: Bitiş sesi (madde 24): ayar açıksa bildirim sesle gelir.
    /// - Parameter category: Bildirimin düğmeleri (madde 68; `NotificationActions`); bildirim yalnızca aktarımın kimliğini taşır.
    func notify(title: String, body: String, id: TransferID, sound: Bool = false, category: String? = nil) {
        guard settings.notifyOnFinish else { return }
        postNotification(title: title, body: body, userInfo: [NotificationActions.transferKey: id.description],
                         sound: sound && settings.finishSound, category: category)
    }

    /// Pil beklemesinin bildirimleri (madde 445): bitiş bildirimleri açıksa; tek bir aktarıma bağlı değildir.
    func notifyPower(title: String, body: String) {
        guard settings.notifyOnFinish else { return }
        postNotification(title: title, body: body, userInfo: [:])
    }

    /// Eşitlenmeyen çiftlerin hatırlatması (madde 116): kendi ayarı vardır (Ayarlar › Genel; 0 kapalı), Şimdi Eşitle
    /// düğmesiyle gelir; bildirim yalnızca çiftlerin kimliklerini taşır (yol ya da ad değil, adlar metindedir).
    func notifySyncReminder(title: String, body: String, pairs: [UUID]) {
        postNotification(title: title, body: body,
                         userInfo: [NotificationActions.syncPairsKey: pairs.map(\.uuidString).joined(separator: ",")],
                         category: NotificationActions.syncReminderCategory)
    }

    /// "Bitince" bildirimleri (madde 80, 101): çıkarılamayan disk bitiş bildirimleri açıksa; uyutma geri sayımı her zaman
    /// (kullanıcı seçti ve vazgeçmek için tek fırsatı budur).
    func notifyWhenDone(title: String, body: String, always: Bool = false) {
        guard always || settings.notifyOnFinish else { return }
        postNotification(title: title, body: body, userInfo: [:])
    }

    /// Finder birimlerinin bildirimleri (bağlandı, kaldırıldı, yükleme başarısız; Ayarlar › Birimler).
    func notifyVolume(title: String, body: String, name: String) {
        guard settings.notifyVolumes else { return }
        volumeNotificationObserver?(title, body)
        postNotification(title: title, body: body, userInfo: [NotificationActions.volumeKey: name])
    }

    /// İstenen bildirim izinleri. Rozet de istenir: bildirimlere kaydolmuş bir uygulamanın Dock rozetini ve Dock
    /// simgesine çizdiği ilerleme çubuğunu macOS 26 yalnızca bildirim ayarlarında "simge göstergesi" açıkken gösterir
    /// (2026-10-27 elle denemede yalnızca uyarı ve sesle kaydolmuş Descarcator'ın Dock simgesi boş kaldı).
    static let notificationOptions: UNAuthorizationOptions = [.alert, .sound, .badge]

    /// Bildirim izni daha önce rozetsiz verilmişse açılışta rozet de istenir (yeni bir soru çıkmaz, ayarlara
    /// "simge göstergesi" eklenir). İzin hiç sorulmamışsa açılışta sorulmaz: kaydolmamış uygulamanın Dock'u kısıtlanmaz.
    func requestBadgePermissionIfNeeded() async {
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return }
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings()
        logNotificationPermission(current)
        guard current.authorizationStatus != .notDetermined, current.badgeSetting == .notSupported else { return }
        let granted = (try? await center.requestAuthorization(options: Self.notificationOptions)) ?? false
        appLog.info(.app, "Asked again for notification badges: \(granted ? "granted" : "not granted")")
    }

    /// Bildirimler yalnızca gerçek uygulama paketinde gösterilir (testlerde ve `swift run`'da değil). Bitiş sesi (madde 24)
    /// bildirimin sesidir (`UNNotificationSound.default`): macOS onu Odak'ta (Rahatsız Etme) ve Descarcator'ın bildirim
    /// ayarlarında ses kapalıyken çalmaz; uygulama hiçbir zaman kendisi ses çalmaz. Testler `notificationSink` ile görür.
    /// Madde 152: her gönderim `notificationDeliveries`'te izlenir; çıkış motorları durdurmadan önce onları en çok
    /// `quitNotificationWait` bekler (`finishBeforeQuit`), süreç Bildirim Merkezi yanıt vermeden bitmesin.
    private func postNotification(title: String, body: String, userInfo: [String: String], sound: Bool = false, category: String? = nil) {
        let notification = AppNotification(title: title, body: body, userInfo: userInfo, playsSound: sound, category: category)
        notificationSink?(notification)
        let options = Self.notificationOptions
        let deliver = notificationDelivery
            ?? (Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier ? { await Self.deliverToNotificationCenter($0, options: options) } : nil)
        guard let deliver else { return }
        let id = UUID()
        notificationDeliveries[id] = Task { [weak self] in
            let result = await deliver(notification)
            self?.notificationDeliveries[id] = nil
            if case .refused(let detail) = result {
                self?.logNotificationRefused(detail)
                // Madde 450: bant izin verilmediğini söylesin (macOS soruyu göstermese de).
                await self?.notificationRequestAnswered(granted: false)
            }
        }
    }

    /// Bildirimi Bildirim Merkezi'ne verir; izin yanıtından ve `add`'in yanıtından sonra döner (madde 152).
    nonisolated static func deliverToNotificationCenter(_ notification: AppNotification,
                                                        options: UNAuthorizationOptions) async -> NotificationDelivery {
        await withCheckedContinuation { continuation in
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: options) { granted, error in
                guard granted else {
                    continuation.resume(returning: .refused(error.map { AppLog.describe($0).detail ?? AppLog.describe($0).kind }))
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = notification.title
                content.body = notification.body
                content.userInfo = notification.userInfo
                if let category = notification.category { content.categoryIdentifier = category }
                if notification.playsSound { content.sound = .default }
                center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
                    continuation.resume(returning: error == nil ? .delivered : .failed)
                }
            }
        }
    }

    /// Süren bildirim gönderimleri biter ya da süre dolar (madde 152). - Returns: Hepsi bitti.
    func waitForNotificationDeliveries(limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !notificationDeliveries.isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return notificationDeliveries.isEmpty
    }

    // MARK: - Ekran dışı çizim testleri

    /// Görünüm testleri için örnek aktarımlar (motor gerekmez).
    func injectForPreview(_ list: [Transfer]) {
        transfers = list
        totalDownloadSpeed = list.map(\.downloadSpeed).saturatingSum()
        totalUploadSpeed = list.map(\.uploadSpeed).saturatingSum()
    }

    func remotesForPreview(_ list: [RemoteConnection]) { remotes = list }

    /// Ekran dışı çizim ve motorsuz model testleri: açılış bitmiş sayılır (motorlar başlatılmaz). Açılışı bekleyen yollar
    /// (`open`, `receiveLinks`) böylece hemen işler.
    func markLaunchedForPreview() { launchFinished = true }

    func sessionsForPreview(_ open: Set<String>, disconnected: String? = nil) {
        openSessions = open
        mainBrowser.disconnectedRemote = disconnected
    }

    func connectionSetupForPreview(_ setup: RemoteSetup?, configState: RcloneConfigState) {
        remoteSetup = setup
        rcloneConfigState = configState
    }
}

import UniformTypeIdentifiers

enum AppLinks {
    static var repository: URL { URL(string: "https://github.com/\(AppInfo.repository)")! }
    static func website(_ kind: EngineKind) -> URL {
        switch kind {
        case .aria2: URL(string: "https://aria2.github.io")!
        case .transmission: URL(string: "https://transmissionbt.com")!
        case .rclone: URL(string: "https://rclone.org")!
        }
    }
    static func source(_ kind: EngineKind) -> URL {
        switch kind {
        case .aria2: URL(string: "https://github.com/aria2/aria2")!
        case .transmission: URL(string: "https://github.com/transmission/transmission")!
        case .rclone: URL(string: "https://github.com/rclone/rclone")!
        }
    }
}

enum AppInfo {
    nonisolated static let bundleIdentifier = "com.babadogantech.descarcator"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1" }
    /// GitHub deposu ("sahip/ad"); tek kaynağı Info.plist'teki DescarcatorRepository anahtarıdır.
    static var repository: String {
        Bundle.main.object(forInfoDictionaryKey: "DescarcatorRepository") as? String ?? "berkbb/descarcator"
    }
    static var currentYear: String { String(Calendar.current.component(.year, from: .now)) }
}

enum WindowID {
    static let main = "main"
    static let about = "about"
    /// İstatistikler ve İleti Günlüğü (madde 25).
    static let statistics = "statistics"
    static let messageLog = "messageLog"
    /// Uygulama Günlüğü (uygulamanın kendi olayları; Arhivar'dan uyarlandı).
    static let appLog = "appLog"
    /// Tanılama raporu (madde 118).
    static let diagnosticReport = "diagnosticReport"
    /// Aktarım geçmişi (madde 72).
    static let transferHistory = "transferHistory"
    /// Yardım sayfası (madde 133).
    static let help = "help"
    /// Tarayıcı pencereleri (madde 37; `WindowGroup(for: UUID.self)`, değer oturumun kimliği).
    static let browser = "browser"
}
