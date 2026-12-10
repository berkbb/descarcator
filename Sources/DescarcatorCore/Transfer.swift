// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation

/// Uygulamanın içinde gelen üç motor. Her biri ayrı bir süreç olarak çalışır ve yerel (127.0.0.1) RPC ile yönetilir.
public enum EngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// HTTP(S), FTP ve Metalink indirmeleri.
    case aria2
    /// BitTorrent (torrent dosyaları ve magnet bağlantıları).
    case transmission
    /// Uzak depolama (SFTP, FTP, WebDAV, S3, SMB, HTTP ve rclone yapılandırmasındaki tüm bağlantılar).
    case rclone

    public var id: String { rawValue }

    /// Paketteki (Contents/MacOS) çalıştırılabilir dosyanın adı.
    public var executableName: String {
        switch self {
        case .aria2: "aria2c"
        case .transmission: "transmission-daemon"
        case .rclone: "rclone"
        }
    }

    /// Program adı; her dilde aynıdır, çevrilmez.
    public var displayName: String {
        switch self {
        case .aria2: "aria2"
        case .transmission: "Transmission"
        case .rclone: "rclone"
        }
    }

    /// Lisans metni ve kaynak bilgisinin paketteki adı.
    public var licenseFileName: String { "\(rawValue)-License.txt" }
    public var sourceFileName: String { "\(rawValue)-SOURCE.txt" }
}

/// Bir aktarımın kalıcı kimliği: motor ve motorun kendi kimliği (aria2 GID, torrent özeti ya da rclone kaydının UUID'si).
/// Transmission'ın sayısal kimlikleri oturuma özgüdür; bu yüzden torrentler `hashString` ile tanınır.
public struct TransferID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let engine: EngineKind
    public let native: String

    public init(engine: EngineKind, native: String) {
        self.engine = engine
        self.native = native
    }

    /// "aria2:2089b05ecca3d829" biçimindeki metinden.
    public init?(string: String) {
        guard let colon = string.firstIndex(of: ":"), let engine = EngineKind(rawValue: String(string[..<colon])) else { return nil }
        let native = String(string[string.index(after: colon)...])
        guard !native.isEmpty else { return nil }
        self.init(engine: engine, native: native)
    }

    public var description: String { "\(engine.rawValue):\(native)" }

    public static func < (lhs: TransferID, rhs: TransferID) -> Bool { lhs.description < rhs.description }
}

/// Motordan bağımsız aktarım durumu.
public enum TransferStatus: String, Codable, CaseIterable, Sendable {
    /// Motorun kuyruğunda sırasını bekliyor.
    case queued
    /// Magnet bağlantısının torrent bilgisi eşlerden alınıyor.
    case fetchingMetadata
    /// Diskteki veri denetleniyor.
    case checking
    case downloading
    case uploading
    /// İndirme bitti; torrent başkalarına gönderiliyor.
    case seeding
    case paused
    case completed
    case failed
    /// Kullanıcı durdurdu (iptal): motor aktarımı bıraktı, sürmez. Yarım veri, kullanıcı Çöp Sepeti'ne taşımadıkça
    /// yerinde kalır. Kayıt yalnızca uygulamadadır; listeden kaldırılana kadar gösterilir.
    case stopped
    /// Hedef disk takılı değil ya da dolu (madde 67): motor aktarımı duraklattı, disk geri gelince ya da yer açılınca
    /// aktarım kendiliğinden sürer. Ayrıntısı `Transfer.diskWait`'tedir. Eski sürümler bu değeri duraklatılmış okur.
    case waitingForDisk

    /// Motor üzerinde çalışan (ilerleyen ya da sırasını bekleyen) durum.
    public var isActive: Bool {
        switch self {
        case .queued, .fetchingMetadata, .checking, .downloading, .uploading: true
        case .seeding, .paused, .completed, .failed, .stopped, .waitingForDisk: false
        }
    }

    /// İndirme kısmı bitmiş durum (torrent gönderiyor olsa da).
    public var isDone: Bool { self == .completed || self == .seeding }

    /// Artık hiçbir iş yapılmayan durum: bitti, hata verdi ya da durduruldu. Duraklatılan (bitmemiş iş) ve gönderilen
    /// (veri paylaşan) aktarımlar bitmiş sayılmaz. "Listeyi Temizle" ve satırdaki ✕ buna bakar.
    public var isFinished: Bool { self == .completed || self == .failed || self == .stopped }

    /// Bilinmeyen değerler (daha yeni bir sürümün yazdığı kayıtlar) duraklatılmış sayılır: hiçbir şey kendiliğinden başlamaz.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TransferStatus(rawValue: raw) ?? .paused
    }
}

public enum TransferDirection: String, Codable, Sendable {
    case download
    case upload

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TransferDirection(rawValue: raw) ?? .download
    }
}

/// Bir aktarımın içindeki dosya (torrentlerde ve çok dosyalı indirmelerde).
public struct TransferFile: Hashable, Sendable {
    /// Aktarımın klasörüne göre yol.
    public var path: String
    public var length: Int64
    public var completed: Int64
    public var isWanted: Bool
    /// Torrent dosyalarında indirme önceliği (öbür motorlarda normal).
    public var priority: TorrentPriority

    public init(path: String, length: Int64, completed: Int64, isWanted: Bool = true, priority: TorrentPriority = .normal) {
        self.path = path
        self.length = length
        self.completed = completed
        self.isWanted = isWanted
        self.priority = priority
    }

    public var fraction: Double { length > 0 ? min(1, max(0, Double(completed) / Double(length))) : (isWanted ? 0 : 1) }
}

/// Listede gösterilen aktarım: üç motorun durumlarının ortak biçimi.
public struct Transfer: Identifiable, Equatable, Sendable {
    public var id: TransferID
    public var name: String
    public var status: TransferStatus
    public var direction: TransferDirection
    /// Bilinmiyorsa nil (ör. magnet bilgisi henüz gelmedi, sunucu boyut bildirmedi).
    public var totalBytes: Int64?
    public var completedBytes: Int64
    public var uploadedBytes: Int64
    /// Bayt/saniye.
    public var downloadSpeed: Int64
    public var uploadSpeed: Int64
    public var etaSeconds: Int?
    /// aria2: sunucu bağlantıları; Transmission: bağlı eşler.
    public var connections: Int?
    public var seeders: Int?
    public var leechers: Int?
    public var ratio: Double?
    /// İndirmenin yazıldığı klasör (yüklemelerde yerel kaynak).
    public var directory: URL?
    /// Aktarımın en üstteki yerel öğesi (dosya ya da klasör).
    public var localPath: URL?
    /// Bağlantı, magnet ya da "uzak:yol".
    public var source: String?
    /// Motorun bildirdiği hata ya da uyarı (ham metin; `OpenSafety.visibleName` ile gösterilir).
    public var errorMessage: String?
    /// Motordan değil uygulamadan gelen, çevrilebilir açıklama (ör. "uygulama kapanınca kesildi").
    public var noteKey: TransferNote?
    public var addedAt: Date?
    public var finishedAt: Date?
    public var queuePosition: Int?
    public var files: [TransferFile]
    /// Torrentlerde izleyici bilgisi ya da hata uyarısı yalnızca bilgi amaçlıdır (aktarım sürer).
    public var isWarning: Bool
    /// Eşlerden alınan bayt (Transmission `downloadedEver`, torrentin ömrü boyunca): 0'dan büyükse veri indirilmiştir ve
    /// bitince karantinaya alınır. Öbür motorlarda 0.
    public var receivedBytes: Int64
    /// Torrent gönderim sınırına (oran ya da boşta kalma) ulaştı ve Transmission onu durdurdu (`isFinished`, madde 16).
    public var seedLimitReached: Bool
    /// Klasör eşitlemesi çalışmasının özeti (madde 31).
    public var syncSummary: SyncSummary?
    /// Etiketler (madde 21): torrentlerde Transmission'ın `labels`'ı, öbür motorlarda kayıttakiler.
    public var labels: [String]
    /// Torrentin parça çubuğu (madde 26; yalnızca bitmemiş torrentlerde, ayar açıkken istenir).
    public var pieces: PieceSummary?
    /// Bitince yapılan doğrulamanın sonucu (madde 24; kayıttan).
    public var verification: TransferVerification?
    /// Motorun bildirdiği disk sorunu (madde 67; yalnızca hatalı aktarımlarda): uygulama birime bakıp beklemeye alır.
    public var diskProblem: DiskProblem?
    /// Diski bekleyen aktarımın nedeni (madde 67; kayıttan, `status == .waitingForDisk` iken).
    public var diskWait: DiskWait?
    /// Klasör yüklemesinde ya da eşitlemesinde dışarıda bırakılan korunan öğeler (madde 90–91; kayıttan).
    public var leftOut: [String] = []
    /// Klasör yüklemesinde ya da eşitlemesinde dışarıda bırakılan, yalnızca iCloud'da duran öğeler (madde 449; kayıttan).
    public var leftOutICloud: [String] = []
    /// Klasör yüklemesinde atlanan sembolik bağlar (madde 103; kayıttan, eşitlemelerde özettedir).
    public var skippedLinks = 0
    /// Madde 410: öldürülen yüklemenin sunucuda kalan yarım dosyaları (`RcloneSpec.serverPartials`).
    public var serverPartials = 0

    public init(
        id: TransferID, name: String, status: TransferStatus, direction: TransferDirection = .download,
        totalBytes: Int64? = nil, completedBytes: Int64 = 0, uploadedBytes: Int64 = 0,
        downloadSpeed: Int64 = 0, uploadSpeed: Int64 = 0, etaSeconds: Int? = nil,
        connections: Int? = nil, seeders: Int? = nil, leechers: Int? = nil, ratio: Double? = nil,
        directory: URL? = nil, localPath: URL? = nil, source: String? = nil, errorMessage: String? = nil,
        noteKey: TransferNote? = nil, addedAt: Date? = nil, finishedAt: Date? = nil, queuePosition: Int? = nil,
        files: [TransferFile] = [], isWarning: Bool = false, receivedBytes: Int64 = 0, seedLimitReached: Bool = false,
        syncSummary: SyncSummary? = nil, labels: [String] = [], verification: TransferVerification? = nil,
        diskProblem: DiskProblem? = nil, diskWait: DiskWait? = nil
    ) {
        self.diskProblem = diskProblem
        self.diskWait = diskWait
        self.labels = labels
        self.verification = verification
        self.id = id
        self.name = name
        self.status = status
        self.direction = direction
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
        self.uploadedBytes = uploadedBytes
        self.downloadSpeed = downloadSpeed
        self.uploadSpeed = uploadSpeed
        self.etaSeconds = etaSeconds
        self.connections = connections
        self.seeders = seeders
        self.leechers = leechers
        self.ratio = ratio
        self.directory = directory
        self.localPath = localPath
        self.source = source
        self.errorMessage = errorMessage
        self.noteKey = noteKey
        self.addedAt = addedAt
        self.finishedAt = finishedAt
        self.queuePosition = queuePosition
        self.files = files
        self.isWarning = isWarning
        self.receivedBytes = receivedBytes
        self.seedLimitReached = seedLimitReached
        self.syncSummary = syncSummary
    }

    public var engine: EngineKind { id.engine }

    /// 0…1; toplam bilinmiyorsa nil.
    public var fraction: Double? {
        if status.isDone { return 1 }
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
    }
}

/// Uygulamanın eklediği, çevrilebilir aktarım notları.
public enum TransferNote: String, Codable, Sendable {
    /// Uygulama ya da motor kapanırken aktarım sürüyordu; sürdürülebilir.
    case interrupted
    /// Motor bu aktarımı artık tanımıyor (ör. oturum dosyası silindi); bağlantıyla yeniden denenebilir.
    case missingInEngine
    /// rclone aktarımı duraklatılınca yarım kalan dosya sürdürülürken baştan alınır.
    case restartsCurrentFile
    /// Motorun kum havuzu klasöre henüz yazdırmıyor: motor süren aktarımlarını bitirince klasöre izinle yeniden başlatılır
    /// ve aktarım başlar (madde 1).
    case waitingForFolderAccess
    /// Torrent bitti, gönderim sırasında bekliyor (Transmission'ın gönderim sırası doluyken, madde 16).
    case queuedToSeed
    /// Torrent bir süredir veri alıp göndermiyor; sıradaysa yerini bekleyen bir torrente bırakır (madde 16).
    case stalled
    /// Kullanıcı diski bekleyen aktarımı duraklattı (madde 67): motorun disk hatası "hata" değil duraklatılmış gösterilir,
    /// aktarım kendiliğinden sürmez; Sürdür önce diski denetler.
    case pausedWhileWaitingForDisk
    /// aria2 dosyayı indirdi ama dosya özetine uymadı (madde 69, hata 32; Metalink özetleri de): dosya yerinde kalır,
    /// karantinaya alınır, açılmaz. Yeniden Dene onu Çöp Sepeti'ne taşıyıp yeniden indirir.
    case checksumMismatch
    /// Yer beklemesinden süren aktarımda motor kısa süre içinde yine "yer yok" dedi (madde 137): birim yer bildiriyor ama
    /// yazdırmıyor (kota ya da birimin bir sınırı). Aktarım beklemez, hata verir; not satırda motorun iletisinden önce
    /// gösterilir.
    case noSpaceDespiteFreeSpace
    /// FAT32 diskine sığmayan (4 GiB − 1 bayttan büyük) dosya, boyutu eklemeden sonra bilindi (madde 202): aria2 indirmesi
    /// hemen kaldırılır, yarım dosyası Çöp Sepeti'ne taşınır (hata); torrent hazırlık klasöründeyken durdurulur.
    case tooLargeForFat
    /// macOS'un gizlilik koruması indirme klasörüne yazdırmadı (madde 447, `FolderPrivacy`): satır ve bildirim bunu söyler,
    /// Gizlilik ayarlarını açar ve Yeniden Dene sunar; uygulamaya dönülünce klasöre yazılabiliyorsa not kalkar.
    case blockedByMacOS
    /// Gönderen (ya da bitmiş) torrentin verisi bulunamadı ve en üstteki öğesi bir Çöp Sepeti'nde (madde 448): torrent hata
    /// vermez, durur (Transmission'dan verisi silinmeden kaldırılır); Çöp Sepeti'nde Göster ve Listeden Kaldır sunulur.
    case dataInTrash
    /// aria2 indirme klasörünü oluşturamadı (madde 474, hata 18 "Download aborted.", neden yok): satır motorun iletisi yerine
    /// bunu söyler. Klasör korunan bir yerdeyse ve uygulama da oraya yazamıyorsa not `blockedByMacOS` olur.
    case folderNotCreated
    /// aria2 var olan indirme klasörüne yazamadı (madde 485, hata 16 "Download aborted.", neden yok): `folderNotCreated` gibi
    /// sınıflandırılır; klasör korunan bir yerdeyse ve uygulama da yazamıyorsa not `blockedByMacOS` olur.
    case folderNotWritable
    /// Verisinin yalnızca bir kısmı Çöp Sepeti'nde (madde 481: eksik ya da küçük dosyalar, `.part` dosyaları): torrent yine
    /// hata vermez, durur; Çöp Sepeti'nde Göster sunulur.
    case dataPartlyInTrash
    /// Kuyruk bekletiliyor (madde 105): sıradaki aktarım başlamasın diye motorda duraklatıldı ya da (rclone) sırada bekliyor;
    /// yalnızca gösterilir, kayda yazılmaz. Kuyruk sürdürülünce kendiliğinden başlar.
    case heldInQueue
    /// Düz yüklemenin kaynağının diski çıkarılmışken dosya değişti (madde 67, yükleme kaynağı: boyut ya da değişiklik
    /// zamanı farklı, ya da dosya yok): disk gelince yükleme sürmez, hata verir; Yeniden Dene yeni hâlini baştan yükler.
    case uploadSourceChanged
    /// aria2 dosyayı oluşturamadı (hata 16 "Download aborted.") ve dosyanın adı 255 bayttan uzun (madde 498, 1.37.0'da
    /// ölçüldü: adresten de `out` ile de aynı hata): satır klasör notu yerine bunu söyler.
    case fileNameTooLong
    /// Sunucu aria2 indirmesinin bağlantısını reddetti (madde 532, `ServerBusy`) ve aynı sunucuyu uygulamanın başka bir
    /// aktarımı kullanıyor: indirme hata vermez, duraklatılmış bekler ve o aktarımlar bitince kendiliğinden sürer.
    case waitingForServer
    /// Motoru çöktü ya da başlayamadı (madde 525): veri taşıyor görünen aktarım duraklatılmış gösterilir; motor yeniden
    /// başlayınca kendi durumundan sürer. Yalnızca gösterilir, kayda yazılmaz.
    case engineNotRunning
    /// Klasör izni bekleyen aktarımın klasörü uygulamanın kendi destek klasöründe (madde 520 (f)): motorlara hiç verilmez
    /// ve sorulmaz, aktarım başka bir klasör seçilene kadar bekler. Yalnızca gösterilir; kayıttaki not
    /// `waitingForFolderAccess` kalır.
    case folderInAppData
    /// rclone aktarımının bağlantısı, yapılandırmanın adını verdiği ve kullanıcının henüz izin vermediği (ya da rclone'un
    /// kum havuzunun henüz kapsamadığı) bir anahtar dosyasını ya da kimlik bilgisi klasörünü okumak zorunda (madde 520 (d)).
    /// Yalnızca gösterilir; kayıttaki not `waitingForFolderAccess` kalır.
    case waitingForFileAccess

    /// Verisi (ya da bir kısmı) Çöp Sepeti'nde duran torrent (madde 448, 481).
    public var isTrashedData: Bool { self == .dataInTrash || self == .dataPartlyInTrash }

    /// aria2'nin nedensiz klasör hataları (madde 474 ve 485): uygulama macOS'un engelleyip engellemediğine kendisi bakar.
    public var isAria2FolderFailure: Bool { self == .folderNotCreated || self == .folderNotWritable }

    /// aria2'nin nedensiz "Download aborted." iletisinin yerine gösterilen notlar (madde 474, 485, 498).
    public var replacesAria2Message: Bool { isAria2FolderFailure || self == .fileNameTooLong }
}

/// Kenar çubuğundaki süzgeçler (Transmission'daki gibi).
public enum TransferFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case downloading
    case seeding
    case paused
    case completed
    case failed
    /// Diski bekleyenler (madde 67); kenar çubuğunda yalnızca böyle bir aktarım varken (ya da seçiliyken) gösterilir.
    case waitingForDisk

    public var id: String { rawValue }

    /// Kenar çubuğunda her zaman gösterilen süzgeçler.
    public static let alwaysShown: [TransferFilter] = allCases.filter { $0 != .waitingForDisk }

    public func matches(_ transfer: Transfer) -> Bool {
        switch self {
        case .all: true
        case .downloading: transfer.status.isActive
        case .seeding: transfer.status == .seeding
        case .paused: transfer.status == .paused
        case .completed: transfer.status.isDone
        case .failed: transfer.status == .failed
        case .waitingForDisk: transfer.status == .waitingForDisk
        }
    }
}

/// Kalan süre hesabı: hız sıfırsa ya da toplam bilinmiyorsa tahmin yoktur.
public enum TransferMath {
    public static func eta(total: Int64?, completed: Int64, speed: Int64) -> Int? {
        guard let total, total > 0, speed > 0, completed < total else { return nil }
        // Double ile: motorun negatif ya da dev bir `completed`'i Int64 çıkarmasını taşırırdı (madde 135'in bulanıklık testi).
        let remaining = (Double(total) - Double(completed)) / Double(speed)
        guard remaining.isFinite, remaining < Double(Int32.max) else { return nil }
        return Int(remaining.rounded(.up))
    }

    /// Etkin aktarımların toplam ilerlemesi (Dock çubuğu için); toplamı bilinenler sayılır.
    public static func combinedFraction(_ transfers: [Transfer]) -> Double? {
        let known = transfers.filter { $0.status.isActive && ($0.totalBytes ?? 0) > 0 }
        guard !known.isEmpty else { return nil }
        let total = known.compactMap(\.totalBytes).saturatingSum()
        let done = known.map { min($0.completedBytes, $0.totalBytes ?? 0) }.saturatingSum()
        guard total > 0 else { return nil }
        return min(1, max(0, Double(done) / Double(total)))
    }
}
