// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// MARK: - Klasör eşitleme (madde 31)
//
// Yerel bir klasörle uzak bir klasör arasında eşitleme, iki biçimde:
// - Tek yönlü (Mac → sunucu ya da sunucu → Mac): `sync/copy` ile yalnızca eksik ya da daha yeni dosyalar kopyalanır
//   (`UpdateOlder`); hedefte değiştirilen dosyanın önceki hâli tarihli bir yedek klasörüne taşınır (`BackupDir`). Hiçbir
//   şey silinmez; `sync/sync` hiç kullanılmaz.
// - İki yönlü: `sync/bisync`. Bir tarafta silinen ya da değiştirilen dosya öbür tarafta silinmez veya üzerine yazılmaz:
//   tarihli yedek klasörlerine taşınır (`backupDir1` yerelde uygulamanın klasöründe, `backupDir2` aynı sunucuda eşitlenen
//   klasörün içinde, süzgeçle eşitlemenin dışında). İlk çalışma bir taban çizgisidir (`resync`) ve önce deneme olarak
//   (`dryRun`) gösterilir; işaret dosyaları (`checkAccess`) boş ya da yanlış bir klasörle eşitlemeyi durdurur; `maxDelete`
//   bir çalışmanın silebileceği oranı sınırlar; çakışmalarda iki sürüm de kalır (`conflictResolve none`,
//   `conflictLoser num`, `conflictSuffix`); `resilient`, `recover` ve `maxLock` yarıda kalan bir çalışmanın sürmesini ve
//   bayat bir kilidin temizlenmesini sağlar.
//
// rclone v1.75.2'nin `sync/bisync` rc çağrısı `maxDelete`'i yüzde olarak alır ve verilmezse 0 sayar (her silme durdurur):
// değer her zaman gönderilir. `force`, `filtersFile`, `checkSync`, `noCleanup` ve `createEmptySrcDirs` gönderilmez.

/// Madde 113: iki yönlü çiftte iki tarafta da değişen dosya. rclone v1.75.2'de ölçüldü (2026-11-06, `alias` uzakları):
/// `conflictLoser num` kaybedeni `.conflict1` adıyla iki tarafa da kopyalar; `conflictLoser delete` `backupDir1`/`backupDir2`
/// varken kaybedeni kendi tarafının yedek klasörüne taşır ve kazananı iki tarafa da koyar (hiçbir şey kalıcı olarak
/// silinmez); kazanan yoksa (`newer` ile zamanlar eşit) iki sürüm de yeniden adlandırılarak kalır. Kural bu yüzden
/// kaybedeni yedeklerde tutar; varsayılan ikisini de saklamaktır.
public enum ConflictPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// İki sürüm de çakışma adıyla kalır (`conflictResolve none`, `conflictLoser num`).
    case keepBoth
    /// Değiştirilme zamanı yeni olan kazanır (`newer`).
    case newer
    /// Mac'teki sürüm kazanır (`path1`).
    case mac
    /// Sunucudaki sürüm kazanır (`path2`).
    case server

    public var id: String { rawValue }

    /// Bilinmeyen değer (daha yeni bir sürümün kaydı) ikisini de saklamak sayılır.
    public init(from decoder: Decoder) throws {
        self = ConflictPolicy(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .keepBoth
    }

    /// rclone `conflictResolve`.
    public var resolve: String {
        switch self {
        case .keepBoth: "none"
        case .newer: "newer"
        case .mac: "path1"
        case .server: "path2"
        }
    }

    /// rclone `conflictLoser`: kazanan varken kaybeden yedek klasörüne taşınır (`delete` ile `backupDir1`/`backupDir2`).
    public var loser: String { self == .keepBoth ? "num" : "delete" }
}

/// Eşitlemenin yönü.
public enum SyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Mac → sunucu (tek yönlü, `sync/copy`).
    case upload
    /// Sunucu → Mac (tek yönlü, `sync/copy`).
    case download
    /// İki yönlü (`sync/bisync`).
    case twoWay

    public var id: String { rawValue }

    /// Bilinmeyen değer (daha yeni bir sürümün kaydı) iki yönlü sayılır ve yeniden karşılaştırılmadan çalışmaz.
    public init(from decoder: Decoder) throws {
        self = SyncMode(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .twoWay
    }
}

/// Bir eşitleme çalışmasının özeti: kopyalanan, yedeğe taşınan (silinen ya da değiştirilen) ve çakışan dosyalar.
public struct SyncSummary: Codable, Equatable, Sendable {
    public var copied: Int
    public var backedUp: Int
    public var conflicts: Int
    /// Madde 180: `false`, çalışma çıkışta bittiyse ve sunucudaki yedek klasörü listelenmediyse (`backedUp` yalnızca Mac'teki
    /// yedekleri sayar). nil: listelendi ya da sunucuda yedek yok (Sunucudan Mac'e). Eski kayıtlarda yoktur.
    public var remoteBackupsListed: Bool?
    /// Madde 103: atlanan yerel sembolik bağlar (çiftin seçeneği "Atla" iken; yoksa ya da Sunucudan Mac'e ise nil).
    public var skippedLinks: Int?

    public init(copied: Int = 0, backedUp: Int = 0, conflicts: Int = 0, remoteBackupsListed: Bool? = nil, skippedLinks: Int? = nil) {
        self.copied = copied
        self.backedUp = backedUp
        self.conflicts = conflicts
        self.remoteBackupsListed = remoteBackupsListed
        self.skippedLinks = skippedLinks
    }

    /// Madde 79: çalışma bir şey yaptı (kopyaladı, yedeğe taşıdı, çakışma buldu) ya da sunucudaki yedekleri sayılmadı.
    /// Yapacak bir şeyi olmayan çalışma geçmişe yazılmaz.
    public var didWork: Bool { copied > 0 || backedUp > 0 || conflicts > 0 || remoteBackupsListed == false }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        copied = max(0, (try? container.decodeIfPresent(Int.self, forKey: .copied)) ?? 0)
        backedUp = max(0, (try? container.decodeIfPresent(Int.self, forKey: .backedUp)) ?? 0)
        conflicts = max(0, (try? container.decodeIfPresent(Int.self, forKey: .conflicts)) ?? 0)
        remoteBackupsListed = try? container.decodeIfPresent(Bool.self, forKey: .remoteBackupsListed)
        skippedLinks = (try? container.decodeIfPresent(Int.self, forKey: .skippedLinks)).flatMap { $0 > 0 ? $0 : nil }
    }
}

/// Çiftin yerel klasöründe yalnızca iCloud'da duran öğeler için hatırlanan yanıt (madde 478).
public enum ICloudOnlyAnswer: String, Codable, Sendable, Equatable {
    /// Her çalışmada sorulur (varsayılan).
    case ask
    /// Sormadan dışarıda bırakılır.
    case leaveOut
}

/// Bir klasör çifti (`<destek>/sync-pairs.json`). Eksik ya da bilinmeyen alanlar varsayılanlarla okunur; eski anahtarlar
/// hiçbir zaman silinmez.
public struct SyncPair: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Yerel klasörün yolu.
    public var localPath: String
    /// rclone bağlantısının adı.
    public var remote: String
    /// Bağlantının kökünden göreli uzak klasör ("" kök).
    public var remotePath: String
    public var mode: SyncMode
    /// Kendiliğinden çalışma aralığı (dakika); nil: yalnızca "Şimdi Eşitle".
    public var intervalMinutes: Int?
    /// İki yönlü eşitlemede bir çalışmanın bir tarafta silebileceği en büyük oran (%; `maxDelete`).
    public var maxDeletePercent: Int
    /// İki yönlü: taban çizgisi (`resync`) başarıyla kuruldu.
    public var hasBaseline: Bool
    /// Kullanıcı bir karşılaştırmayı gördü ve eşitlemeyi başlattı (kendiliğinden çalışmalar ancak bundan sonra).
    public var confirmed: Bool
    public var createdAt: Date
    public var lastRun: Date?
    public var lastSummary: SyncSummary?
    public var lastError: String?
    /// Yerel klasörün bulunduğu çıkarılabilen disk (madde 99): bağlama noktası, adı ve UUID'si. Başlangıç diskindeki
    /// klasörlerde ve madde 99'dan önceki kayıtlarda nil; disk takılıyken yapılan ilk çalışmada ya da düzenlemede yazılır.
    public var volume: DiskVolume?
    /// Disk takılınca bir kez eşitle (madde 99; kapalı varsayılan). Yalnızca Descarcator açıkken görülen bir takma sayılır.
    public var runWhenDiskConnected: Bool
    /// Madde 370: diski çalışırken giden çalışmaların zaman aralıkları (kaydın eklenmesinden diskin gidişine; en çok
    /// `RclonePartials.maxInterruptedRuns`). Bu aralıklarda oluşan rclone yarım dosyaları artıktır. Eski kayıtlarda boş.
    public var interruptedRuns: [DateInterval] = []
    /// Madde 478: yerel klasördeki yalnızca iCloud'da duran öğeler (madde 449) için hatırlanan yanıt. "Dışarıda Bırak"
    /// hatırlanır (sonraki çalışmalar sormadan dışarıda bırakır), "Önce iCloud'dan İndir" hatırlanmaz. Eski kayıtlarda ve
    /// bilinmeyen değerde `.ask`; çiftin ayarlarındaki "Yeniden Sor" sıfırlar.
    public var iCloudOnly: ICloudOnlyAnswer = .ask
    /// Madde 455: son başarılı çalışmanın zaman aralığı ve Mac'te oluşturduğu öğeler (Son Çalışmayı Geri Al). Yeni bir
    /// çalışma sıraya girince, geri alınınca ve yerel klasör ya da yön değişince silinir; eski kayıtlarda nil.
    public var lastRunUndo: SyncRunUndo?
    /// Madde 116: son başarılı çalışmanın bittiği an (`lastRun` sıraya girişin anıdır, başarısız çalışmada da yazılır).
    /// Eski kayıtlarda nil: `SyncReminder.lastSuccess` son çalışmadan ya da oluşturulmadan çıkarır.
    public var lastSuccess: Date?
    /// Madde 116: çiftin son "eşitlenmedi" hatırlatması (günde en çok bir kez); eski kayıtlarda nil.
    public var lastReminded: Date?
    /// Madde 211: "Bu disk takılınca eşitle" açıkken diskin görülen son takılma anı (DiskArbitration'ın görünme zamanı).
    /// Açılışta disk bundan ve son çalışmadan sonra takılmışsa çift bir kez çalışır. Eski kayıtlarda nil.
    public var diskMountedAt: Date?
    /// Madde 113: eşitlenen dosyaların en küçük ve en büyük boyutu (bayt; rclone `MinSize`, `MaxSize`). nil: sınır yok.
    public var minSizeBytes: Int64?
    public var maxSizeBytes: Int64?
    /// Madde 103: yerel sembolik bağlar (varsayılan atla; atlananlar özette sayılır).
    public var symlinks: SymlinkMode = .skip
    /// Madde 420: yerel klasördeki adlar Windows'a uygun benzerleriyle eşitlenir (`PortableEncoding`). Klasör FAT ya da
    /// exFAT diskteyken ve düz ya da benzer ad taşımadığı kanıtlanınca açılır (iki yönlüde yeni bir taban çizgisiyle); açıkken
    /// her çalışmadan önce düz ad aranır. Klasör değişince kapanır.
    public var portableNames = false
    /// Madde 113: iki yönlü çakışmalarda ne olacağı (varsayılan ve eski kayıtlarda ikisini de sakla).
    public var conflictPolicy: ConflictPolicy = .keepBoth
    /// Madde 113: yalnızca bu türlerdeki (`FileKind` ham değerleri; daha yeni bir sürümün bilinmeyen türü saklanır, hiçbir
    /// şeye uymaz) ya da bu uzantılardaki dosyalar eşitlenir. İkisi de boşsa (varsayılan, eski kayıtlar) her dosya.
    public var includeKinds: [String] = []
    public var includeExtensions: [String] = []
    /// Madde 231: çiftin kendi saklama kuralı; nil (varsayılan, eski kayıtlar ve okunamayan değer): Ayarlar'daki kural.
    /// Kendi kuralı yalnızca Çöp Sepeti'ne taşır (Mac'teki yedekler ve dosyaları bu Mac'te duran bağlantıdakiler); çiftin
    /// sunucudaki yedekleri o zaman kalıcı olarak kaldırılmaz.
    public var retentionRule: RetentionRule?
    /// Madde 410: çiftin bir çalışması sürerken rclone öldürüldü (`kill -9`, çöken uygulama): sunucuya yazdığı
    /// `<ad>.<8 onaltılık>.partial` orada kalır (ölçüldü). Bundan sonra çiftin indirmeleri, iki yönlü çalışmaları ve
    /// karşılaştırmaları rclone'un yarım dosya desenini dışarıda bırakır (`RclonePartials.patternRule`). Eski kayıtlarda false.
    public var excludesServerPartials = false
    /// Madde 501: son başarılı yükleme ya da iki yönlü çalışmanın sunucuda geri alınabilmesi için (Son Çalışmayı Sunucuda
    /// Geri Al): çalışmanın sunucudaki yedek klasörü ve yüklediği dosyalar. `lastRunUndo` ile aynı anlarda silinir, sunucu
    /// klasörü değişince de; eski kayıtlarda nil.
    public var lastRunServerUndo: SyncServerUndo?
    /// Madde 410: çiftin iki yönlü çalışması sürerken rclone öldürüldü; bisync'in kilidi (`maxLock` dolana kadar 2 dk) kalmış
    /// olabilir. Sonraki karşılaştırma ya da çalışmadan önce, çiftin süren bir rclone işi yoksa yalnızca çiftin kendi kilit
    /// dosyası kaldırılır (`FolderSync.removeStaleLock`) ve işaret düşer. Eski kayıtlarda nil.
    public var killedRunLock: Bool?

    public init(id: UUID = UUID(), localPath: String, remote: String, remotePath: String, mode: SyncMode, intervalMinutes: Int? = nil,
                maxDeletePercent: Int = FolderSync.defaultMaxDeletePercent, hasBaseline: Bool = false, confirmed: Bool = false,
                createdAt: Date = Date(), lastRun: Date? = nil, lastSummary: SyncSummary? = nil, lastError: String? = nil,
                volume: DiskVolume? = nil, runWhenDiskConnected: Bool = false) {
        self.id = id
        self.localPath = localPath
        self.remote = remote
        self.remotePath = RemotePath.normalized(remotePath)
        self.mode = mode
        self.intervalMinutes = intervalMinutes
        self.maxDeletePercent = FolderSync.clampedMaxDelete(maxDeletePercent)
        self.hasBaseline = hasBaseline
        self.confirmed = confirmed
        self.createdAt = createdAt
        self.lastRun = lastRun
        self.lastSummary = lastSummary
        self.lastError = lastError
        self.volume = volume
        self.runWhenDiskConnected = runWhenDiskConnected
    }

    private enum CodingKeys: String, CodingKey {
        case id, localPath, remote, remotePath, mode, intervalMinutes, maxDeletePercent, hasBaseline, confirmed, createdAt, lastRun
        case lastSummary, lastError, volume, runWhenDiskConnected, interruptedRuns, iCloudOnly, lastRunUndo, lastSuccess, lastReminded
        case diskMountedAt, minSizeBytes, maxSizeBytes, symlinks, portableNames, conflictPolicy, includeKinds, includeExtensions
        case retentionRule, excludesServerPartials, lastRunServerUndo, killedRunLock
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        localPath = try container.decode(String.self, forKey: .localPath)
        remote = try container.decode(String.self, forKey: .remote)
        remotePath = RemotePath.normalized((try? container.decodeIfPresent(String.self, forKey: .remotePath)) ?? "")
        let decodedMode = try? container.decodeIfPresent(String.self, forKey: .mode)
        mode = decodedMode.flatMap(SyncMode.init(rawValue:)) ?? .twoWay
        intervalMinutes = (try? container.decodeIfPresent(Int.self, forKey: .intervalMinutes)).flatMap { $0 > 0 ? $0 : nil }
        maxDeletePercent = FolderSync.clampedMaxDelete((try? container.decodeIfPresent(Int.self, forKey: .maxDeletePercent))
            ?? FolderSync.defaultMaxDeletePercent)
        // Bilinmeyen yön: yeniden karşılaştırılana kadar çalışmaz.
        let known = decodedMode.flatMap(SyncMode.init(rawValue:)) != nil
        hasBaseline = known && ((try? container.decodeIfPresent(Bool.self, forKey: .hasBaseline)) ?? false)
        confirmed = known && ((try? container.decodeIfPresent(Bool.self, forKey: .confirmed)) ?? false)
        createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        lastRun = try? container.decodeIfPresent(Date.self, forKey: .lastRun)
        lastSummary = try? container.decodeIfPresent(SyncSummary.self, forKey: .lastSummary)
        lastError = try? container.decodeIfPresent(String.self, forKey: .lastError)
        // Madde 99'dan önceki kayıtlar: disk bilinmez (sıradaki çalışmada ya da düzenlemede öğrenilir), seçenek kapalı.
        volume = try? container.decodeIfPresent(DiskVolume.self, forKey: .volume)
        runWhenDiskConnected = (try? container.decodeIfPresent(Bool.self, forKey: .runWhenDiskConnected)) ?? false
        interruptedRuns = (try? container.decodeIfPresent([DateInterval].self, forKey: .interruptedRuns)) ?? []
        iCloudOnly = (try? container.decodeIfPresent(String.self, forKey: .iCloudOnly)).flatMap(ICloudOnlyAnswer.init(rawValue:)) ?? .ask
        lastRunUndo = (try? container.decodeIfPresent(SyncRunUndo.self, forKey: .lastRunUndo)) ?? nil
        lastSuccess = (try? container.decodeIfPresent(Date.self, forKey: .lastSuccess)) ?? nil
        lastReminded = (try? container.decodeIfPresent(Date.self, forKey: .lastReminded)) ?? nil
        diskMountedAt = (try? container.decodeIfPresent(Date.self, forKey: .diskMountedAt)) ?? nil
        minSizeBytes = (try? container.decodeIfPresent(Int64.self, forKey: .minSizeBytes)).flatMap { $0 > 0 ? $0 : nil }
        maxSizeBytes = (try? container.decodeIfPresent(Int64.self, forKey: .maxSizeBytes)).flatMap { $0 > 0 ? $0 : nil }
        symlinks = (try? container.decodeIfPresent(SymlinkMode.self, forKey: .symlinks)) ?? .skip
        portableNames = (try? container.decodeIfPresent(Bool.self, forKey: .portableNames)) ?? false
        conflictPolicy = (try? container.decodeIfPresent(ConflictPolicy.self, forKey: .conflictPolicy)) ?? .keepBoth
        includeKinds = ((try? container.decodeIfPresent([String].self, forKey: .includeKinds)) ?? []).filter { !$0.isEmpty }
        includeExtensions = DownloadFolderRules.cleanedExtensions((try? container.decodeIfPresent([String].self, forKey: .includeExtensions)) ?? [])
        retentionRule = (try? container.decodeIfPresent(RetentionRule.self, forKey: .retentionRule)) ?? nil
        excludesServerPartials = (try? container.decodeIfPresent(Bool.self, forKey: .excludesServerPartials)) ?? false
        lastRunServerUndo = (try? container.decodeIfPresent(SyncServerUndo.self, forKey: .lastRunServerUndo)) ?? nil
        killedRunLock = (try? container.decodeIfPresent(Bool.self, forKey: .killedRunLock)).flatMap { $0 ? true : nil }
    }

    /// Madde 113: dahil kuralının rclone desenleri (`SyncIncludeRules`); boşsa her dosya eşitlenir.
    public var includePatterns: [String] { SyncIncludeRules.patterns(kinds: includeKinds, extensions: includeExtensions) }

    /// Madde 113: boyut sınırları tutarlı (en küçük en büyükten büyük değil).
    public var sizeRangeIsValid: Bool {
        guard let minSizeBytes, let maxSizeBytes else { return true }
        return minSizeBytes <= maxSizeBytes
    }

    /// Hangi dosyaların eşitlendiğini değiştiren seçenekler aynı mı (boyut sınırları, sembolik bağlar, dahil kuralı). İki
    /// yönlü çiftte değişirlerse yeni bir taban çizgisi gerekir: süzgeçten yeni çıkan bir dosyayı bisync bir tarafta
    /// silinmiş sayardı.
    public func sameSelection(as other: SyncPair) -> Bool {
        minSizeBytes == other.minSizeBytes && maxSizeBytes == other.maxSizeBytes && symlinks == other.symlinks
            && includePatterns == other.includePatterns
    }

    /// Madde 370: diski çalışırken giden bir çalışma. Sonuncuyla kesişen aralık (aynı çalışmanın yeniden kesilmesi) onunla
    /// birleşir; sınırın ötesindeki en eski aralıklar unutulur.
    public mutating func noteInterruptedRun(_ run: DateInterval) {
        if let last = interruptedRuns.last, last.intersects(run) {
            interruptedRuns[interruptedRuns.count - 1] = DateInterval(start: min(last.start, run.start), end: max(last.end, run.end))
        } else {
            interruptedRuns.append(run)
        }
        interruptedRuns = Array(interruptedRuns.suffix(RclonePartials.maxInterruptedRuns))
    }

    /// Klasörün diski bulundu (madde 99): disk aynı UUID'yle başka bir bağlama noktasında ("USB 1") takılıysa yerel yol
    /// oraya taşınır (diskteki göreli yol aynı kalır). - Returns: Yerel yol değişti mi.
    @discardableResult
    public mutating func adopt(_ found: DiskVolume) -> Bool {
        defer { volume = found }
        guard let old = volume else { return false }
        guard DiskVolumes.kernelPath(old.mountPath) != DiskVolumes.kernelPath(found.mountPath),
              let rebased = DiskVolumes.rebase(localPath, from: old.mountPath, to: found.mountPath) else { return false }
        localPath = rebased
        return true
    }

    /// Kayıtlı disk bu yerel klasörün diski mi (yol değiştirildiyse değildir).
    public var recordedVolume: DiskVolume? {
        guard let volume else { return nil }
        let point = DiskVolumes.kernelPath(volume.mountPath)
        let path = DiskVolumes.kernelPath(localPath)
        return path == point || path.hasPrefix(point + "/") ? volume : nil
    }

    public var localURL: URL { URL(fileURLWithPath: localPath, isDirectory: true) }
    /// rclone yolu ("bağlantı:klasör").
    public var remoteFs: String { remote + ":" + remotePath }
    /// İki yönlü eşitlemenin taban çizgisi yok: sıradaki çalışma `resync` olur ve önce denemesi gösterilmelidir.
    public var needsBaseline: Bool { mode == .twoWay && !hasBaseline }
    /// Kendiliğinden ve doğrudan ("Şimdi Eşitle") çalışabilir: karşılaştırma görüldü ve taban çizgisi kuruldu.
    public var isReady: Bool { confirmed && !needsBaseline }

    /// Aralık doldu mu (yalnızca hazır çiftlerde; son çalışma yoksa hemen).
    public func isDue(now: Date = Date()) -> Bool {
        guard isReady, let minutes = intervalMinutes else { return false }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= Double(minutes) * 60
    }
}

/// Çiftlerin JSON dosyası. Bozuk dosya silinmez: yanına ".corrupt-<zaman>" adıyla taşınır.
public struct SyncPairStore: Sendable {
    public let url: URL
    public static let currentVersion = 1

    struct Envelope: Codable {
        var version: Int
        var pairs: [SyncPair]
    }

    public init(url: URL) { self.url = url }

    public func load() -> [SyncPair] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            var seen = Set<UUID>()
            return envelope.pairs.filter { seen.insert($0.id).inserted }
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).corrupt-\(stamp)"))
        return []
    }

    public func save(_ pairs: [SyncPair]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(try encoder.encode(Envelope(version: Self.currentVersion, pairs: pairs)), to: url)
    }
}

/// Bir eşitleme çalışmasının rclone tanımı (`RcloneSpec.sync`; kayıtta saklanır, sürdürmede yeniden başlatılır).
public struct SyncRun: Codable, Equatable, Sendable {
    public var pairID: UUID
    public var mode: SyncMode
    /// Yerel klasör.
    public var localPath: String
    /// İki yönlü eşitlemede `path1`: yerel klasörü gösteren kısa bir sembolik bağ (rclone çalışma dosyalarını iki yolun
    /// adından adlandırır; uzun yollar 255 baytlık dosya adı sınırını aşar).
    public var linkPath: String?
    /// "bağlantı:klasör".
    public var remoteFs: String
    /// Yerel yedek klasörü (`<destek>/SyncBackups/<çift>/<zaman>`).
    public var localBackup: String
    /// Sunucudaki yedek klasörü ("bağlantı:klasör/.descarcator-sync-backups/<zaman>").
    public var remoteBackup: String
    /// bisync'in liste ve kilit dosyalarının klasörü (rclone'un kendi klasöründe).
    public var workdir: String
    public var maxDeletePercent: Int
    /// Taban çizgisi çalışması (`resync`).
    public var resync: Bool
    /// Yeniden denenen taban çizgisinde ilk denemenin kopyaladığı dosyalar (özete eklenir).
    public var carriedCopies: Int?
    /// rclone v1.75.2'de eşit içerikli ama zamanları farklı dosyalar ilk taban çizgisini "out of sync" ile bitirir (zamanlar
    /// düzeltilmiş olur); o zaman bir kez yeniden denenir.
    public var retried: Bool
    /// Değiştirilme zamanlarının karşılaştırma payı (`ModifyWindow`, madde 82): yerel klasör FAT ya da exFAT diskteyse "2s".
    /// FAT zamanları 2 saniyeye, exFAT 10 ms'ye yuvarlar; pay olmadan her çalışma dosyaları yeniden okuyup zamanlarını
    /// yeniden yazmaya çalışır (ortak özeti olmayan sunucularda yeniden kopyalar). Eski kayıtlarda nil.
    public var modifyWindow: String?
    /// rclone işi başlamışken yerel klasörün diski gitti (madde 210). rclone v1.75.2'de yarıda kalan bisync (uygulamanın
    /// `job/stop`'u da diskin zorla çıkarılması da) "Bisync critical error … Must run --resync to recover" ile biter ve
    /// liste dosyalarını `.lst-err` yapar; disk gelince aynı çalışma "cannot find prior Path1 or Path2 listings" ile hemen
    /// (hiçbir dosyaya dokunmadan) biter. Kilit kalmaz. O zaman çalışma kendiliğinden `--resync` yapmaz: çift kullanıcının
    /// karşılaştırmasını bekler ve hata bunu açıklar. Eski kayıtlarda nil.
    public var interruptedByDisk: Bool?
    /// Madde 410: diski yarıda giden iki yönlü taban çizgisi çalışması (`resync`; zorla çıkarılan diskte rclone v1.75.2
    /// "Must run --resync to recover" ile durur, ölçüldü) disk gelince kendiliğinden yeniden `--resync` yapmaz: yerel taraf
    /// kazanır ve sunucuda o arada değişen dosya yedeğe giderdi. Çift yeni bir karşılaştırma ve onay bekler.
    public var mustCompareBeforeResuming: Bool { mode == .twoWay && ((resync && interruptedByDisk == true) || killed == true) }
    /// Madde 410: rclone bu çalışma sürerken öldürüldü (motor beklenmedik biçimde kapandı ya da uygulama çöktü). İki yönlü
    /// çalışmanın kilidi (`.lck`) kalır ve sonraki bisync "prior lock file found" ile durur (ölçüldü): çalışma kendiliğinden
    /// yeniden başlamaz, çift karşılaştırma bekler. Eski kayıtlarda nil.
    public var killed: Bool?
    /// Madde 410: rclone'un yarım dosya deseni dışlanır (çiftin `excludesServerPartials`'ı; yalnızca sunucudan gelen yönlerde).
    public var excludesServerPartials: Bool?
    /// Madde 370: yerel klasördeki rclone artıkları (köke göre yollar, `RclonePartials`): her başlatmadan ve
    /// karşılaştırmadan önce yeniden bulunur, köke bağlı dışlama kurallarıyla eşitlemenin dışında tutulur. Eski kayıtlarda nil.
    public var leftoverPartials: [String]?
    /// Madde 113: boyut sınırları (bayt); eski kayıtlarda nil.
    public var minSizeBytes: Int64?
    public var maxSizeBytes: Int64?
    /// Madde 103: yerel sembolik bağlar; eski kayıtlarda nil (atla).
    public var symlinks: SymlinkMode?
    /// Madde 420: yerel taraf `PortableEncoding` ile (klasör, kısa bağ ve yerel yedek klasörü aynı bağlantı dizesiyle);
    /// eski kayıtlarda nil.
    public var portableNames: Bool?
    /// Madde 113: iki yönlü çakışma kuralı; eski kayıtlarda ve ikisini de saklarken nil.
    public var conflictPolicy: ConflictPolicy?
    /// Madde 113: dahil kuralının rclone desenleri (`SyncIncludeRules`); eski kayıtlarda ve her dosya eşitlenirken nil.
    public var includePatterns: [String]?
    /// Yerel klasörde adı `‛` (U+201B) içeren öğeler (2026-11-07, `RcloneQuoteName`): rclone onları bulamaz, iki yönlü
    /// taban çizgisi "Bisync critical error" ile durur. Her başlatmadan ve karşılaştırmadan önce yeniden bulunur ve köke
    /// bağlı kurallarla dışlanır (yalnızca Mac'ten sunucuya ve iki yönlü çalışmalarda). Eski kayıtlarda nil.
    public var quoteNames: [RcloneQuoteName.Found]?

    /// FAT ve exFAT disklerinde kullanılan pay (Copiator rsync'e `--modify-window=1` verir).
    public static let fatModifyWindow = "2s"

    public init(pairID: UUID, mode: SyncMode, localPath: String, linkPath: String?, remoteFs: String, localBackup: String,
                remoteBackup: String, workdir: String, maxDeletePercent: Int, resync: Bool, retried: Bool = false) {
        self.pairID = pairID
        self.mode = mode
        self.localPath = localPath
        self.linkPath = linkPath
        self.remoteFs = remoteFs
        self.localBackup = localBackup
        self.remoteBackup = remoteBackup
        self.workdir = workdir
        self.maxDeletePercent = maxDeletePercent
        self.resync = resync
        self.retried = retried
    }

    /// Çiftin bu ana ait çalışması. - Parameter backups: `<destek>/SyncBackups`. - Parameter links: kısa bağların klasörü.
    /// - Parameter localFileSystem: Yerel klasörün dosya sistemi (madde 82; FAT ve exFAT'te zaman payı verilir).
    public static func make(_ pair: SyncPair, backups: URL, links: URL, workdir: URL, date: Date = Date(),
                            localFileSystem: DestinationFileSystem = .other) -> SyncRun {
        let stamp = FolderSync.stamp(date)
        let backupFolder = RemotePath.join(pair.remotePath, FolderSync.backupFolderName + "/" + stamp)
        var run = SyncRun(
            pairID: pair.id, mode: pair.mode, localPath: pair.localPath,
            linkPath: pair.mode == .twoWay ? FolderSync.linkURL(for: pair.id, in: links).path : nil,
            remoteFs: pair.remoteFs,
            localBackup: backups.appendingPathComponent(pair.id.uuidString, isDirectory: true).appendingPathComponent(stamp, isDirectory: true).path,
            remoteBackup: pair.remote + ":" + backupFolder, workdir: workdir.path, maxDeletePercent: pair.maxDeletePercent,
            resync: pair.needsBaseline)
        if localFileSystem.restrictsNames { run.modifyWindow = fatModifyWindow }
        run.minSizeBytes = pair.minSizeBytes
        run.maxSizeBytes = pair.maxSizeBytes
        // Madde 103: yalnızca Mac'ten sunucuya; iki yönlüde `:local,links:` kökteki kısa bağı reddeder ("need .rclonelink
        // suffix", ölçüldü) ve izlemek Mac'e yazarken bağların gösterdiği yerlere yazardı. Orada bağlar atlanır.
        run.symlinks = pair.mode == .upload && pair.symlinks != .skip ? pair.symlinks : nil
        run.portableNames = pair.portableNames ? true : nil
        run.conflictPolicy = pair.mode == .twoWay && pair.conflictPolicy != .keepBoth ? pair.conflictPolicy : nil
        let includes = pair.includePatterns
        run.includePatterns = includes.isEmpty ? nil : includes
        run.excludesServerPartials = pair.excludesServerPartials && pair.mode != .upload ? true : nil
        return run
    }

    /// rc çağrısı ve parametreleri. Uzaktaki yedek klasörü her yönde eşitlemenin dışında tutulur (`_filter`); hedef
    /// klasörün içindeki yedek klasörüne rclone ancak süzgeçle izin verir. rclone'un yerelde kalmış yarım dosyaları
    /// (madde 370) yalnızca kendi tam yollarıyla dışlanır.
    /// - Parameter protectedRules: Yerel klasörün içindeki, kum havuzunun okumadığı yerler (madde 90–91).
    public func call(dryRun: Bool, exclusions: [String], protectedRules: [String] = []) -> (path: String, parameters: [String: JSONValue]) {
        // Madde 502: kodlamalı yerel tarafta süzgeç rclone'un adıyla eşleşir (`a：b.txt.….partial` için `/a:b.txt.….partial`;
        // ölçüldü: diskteki adla yazılan kural dosyayı dışlamaz). Çöp Sepeti'ne taşıma diskteki adla yapılır.
        let leftovers = (leftoverPartials ?? []).map { portableNames == true ? PortableEncoding.standardPath($0) : $0 }
        // Madde 410: öldürülen rclone'un sunucuda bıraktığı yarım dosyalar Mac'e gelmez (yalnızca rclone'un tam adı).
        let partialPattern = excludesServerPartials == true && mode != .upload ? [RclonePartials.patternRule] : []
        // rclone'un tırnağını taşıyan yerel adlar rclone'un okuduğu adla (`‛‛`) dışlanır; öbür dosyalar eşitlenir.
        let quoted = mode == .download ? [] : (quoteNames ?? []).map { RcloneQuoteName.excludeRule($0, standardNames: portableNames == true) }
        let extraRules = ["/" + FolderSync.backupFolderName + "/**"] + protectedRules + leftovers.map(RclonePartials.excludeRule)
            + partialPattern + quoted
        var filter: JSONValue = TransferExclusions.filter(exclusions, extraRules: extraRules) ?? [:]
        // Madde 113: dahil kuralı sıralı bir `FilterRule` listesiyle (rclone v1.75.2'de ölçüldü): önce dışlamalar, sonra
        // bisync'in denetim dosyası ve dahil desenleri, en sonda "- *". "- *" her derinlikteki dosyaları dışlar ama klasörleri
        // dışlamaz (alt klasörlerdeki uyan dosyalar eşitlenir); `IncludeRule` ile `ExcludeRule` birlikte verilince sıraları
        // belirsizdir.
        if let includes = includePatterns, !includes.isEmpty {
            let excludes = extraRules + TransferExclusions.rules(exclusions)
            let rules = excludes.map { "- " + $0 } + ["+ " + FolderSync.markerName] + includes.map { "+ " + $0 } + ["- *"]
            filter = .object(["FilterRule": .array(rules.map(JSONValue.string))])
        }
        // Madde 113: boyut sınırları (rclone v1.75.2'de ölçüldü: JSON sayısı bayttır).
        if case .object(var object) = filter, minSizeBytes != nil || maxSizeBytes != nil {
            if let minSizeBytes { object["MinSize"] = .number(Double(minSizeBytes)) }
            if let maxSizeBytes { object["MaxSize"] = .number(Double(maxSizeBytes)) }
            filter = .object(object)
        }
        // FAT ve exFAT'teki yerel klasörde zaman payı (madde 82; ölçüldü: "2s" ve 2000000000 ns aynı sonucu verir).
        var shared: [String: JSONValue] = ["SuffixKeepExtension": true]
        if let modifyWindow { shared["ModifyWindow"] = .string(modifyWindow) }
        // Madde 103: sembolik bağlar bağ olarak ya da izlenerek (yerel yolun bağlantı dizesiyle, `SymlinkMode.localFs`).
        let links = mode == .upload ? symlinks ?? .skip : .skip
        // Madde 420: yedek klasörü aynı bağlantı dizesinde olmalıdır (düz yol "has to be on the same remote" ile durur).
        let portable = portableNames == true
        let local = portable ? PortableEncoding.localFs(localPath, links: links) : links.localFs(localPath)
        let backup = portable ? PortableEncoding.localFs(localBackup) : localBackup
        let policy = conflictPolicy ?? .keepBoth
        switch mode {
        case .twoWay:
            var parameters: [String: JSONValue] = [
                "path1": .string(bisyncPath1), "path2": .string(remoteFs), "workdir": .string(workdir),
                "backupDir1": .string(backup), "backupDir2": .string(remoteBackup),
                "checkAccess": true, "checkFilename": .string(FolderSync.markerName),
                "maxDelete": .number(Double(maxDeletePercent)),
                "conflictResolve": .string(policy.resolve), "conflictLoser": .string(policy.loser),
                "conflictSuffix": .string(FolderSync.conflictSuffix),
                "resilient": true, "recover": true, "maxLock": .string(FolderSync.maxLock),
                "_config": .object(shared), "_filter": filter,
            ]
            if resync { parameters["resync"] = true }
            if dryRun { parameters["dryRun"] = true }
            return ("sync/bisync", parameters)
        case .upload, .download:
            var config = shared
            config["UpdateOlder"] = true
            config["BackupDir"] = .string(mode == .upload ? remoteBackup : backup)
            if dryRun { config["DryRun"] = true }
            return ("sync/copy", [
                "srcFs": .string(mode == .upload ? local : remoteFs), "dstFs": .string(mode == .upload ? remoteFs : local),
                "createEmptySrcDirs": true, "_config": .object(config), "_filter": filter,
            ])
        }
    }

    /// İki yönlü çalışmanın bisync'e verilen `path1`'i: kısa bağ (yoksa yerel klasör), kodlamalı adlarla bağlantı dizesi.
    public var bisyncPath1: String {
        let path1 = linkPath ?? localPath
        return portableNames == true ? PortableEncoding.localFs(path1) : path1
    }

    /// Çalışmayı arka planda başlatır. - Returns: İş kimliği.
    public func start(with client: RcloneClient, exclusions: [String], protectedRules: [String] = []) async throws -> Int {
        var (path, parameters) = call(dryRun: false, exclusions: exclusions, protectedRules: protectedRules)
        parameters["_async"] = true
        guard let id = try await client.call(path, .object(parameters), timeout: 60)["jobid"]?.int else { throw RPCError.invalidResponse }
        return id
    }
}

/// Bir karşılaştırmanın (deneme çalışması) sonucu: hangi dosyaya ne olacağı.
public struct SyncPlan: Equatable, Sendable {
    public enum Action: String, CaseIterable, Sendable {
        case copyToRemote
        case copyToLocal
        /// Sunucudaki dosya değişecek: önceki hâli sunucudaki yedek klasörüne taşınır.
        case replaceRemote
        case replaceLocal
        /// Bir tarafta silinen dosya öbür tarafta da kaldırılacak: yedek klasörüne taşınır.
        case removeRemote
        case removeLocal
        /// İki tarafta da değişti: iki sürüm de kalır.
        case conflict
    }

    public struct Item: Equatable, Hashable, Sendable {
        public let action: Action
        public let path: String
    }

    /// Gösterilen öğeler (`itemLimit` ile sınırlı).
    public var items: [Item]
    /// Her eylemin sayısı (bütün öğeler).
    public var counts: [Action: Int]

    public static let itemLimit = 1000

    public init(items: [Item] = [], counts: [Action: Int]? = nil) {
        self.items = Array(items.prefix(Self.itemLimit))
        self.counts = counts ?? Dictionary(grouping: items, by: \.action).mapValues(\.count)
    }

    public var total: Int { counts.values.reduce(0, +) }
    public var isEmpty: Bool { total == 0 }
    /// Listede gösterilmeyen öğeler var.
    public var isTruncated: Bool { items.count < total }

    public func count(_ action: Action) -> Int { counts[action] ?? 0 }

    /// İki yönlü denemenin günlüğünden (`sync/bisync` `output`, NOTICE düzeyi). rclone deneme modunda her dosya için
    /// "<ad>: Skipped copy|move|move into backup dir as --dry-run is set" yazar; yön, önündeki "Resync is copying files to"
    /// ya da "Do queued copies to" başlığından gelir. Çakışmalar "New or changed in both paths" satırlarıdır.
    public static func bisync(output: String) -> SyncPlan {
        var items: [Item] = []
        var towardLocal: Bool?
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = FolderSync.message(of: String(raw))
            if line.contains("Resync is copying files to") || line.contains("Do queued copies to") {
                // "- Path2 … to - Path1": hedef yerel (Path1).
                towardLocal = line.trimmingCharacters(in: .whitespaces).hasSuffix("Path1")
                continue
            }
            if line.contains("New or changed in both paths") {
                items.append(Item(action: .conflict, path: FolderSync.trailingPath(line)))
                continue
            }
            guard let towardLocal, let range = line.range(of: ": Skipped ") else { continue }
            let path = String(line[..<range.lowerBound])
            let rest = line[range.upperBound...]
            if rest.hasPrefix("copy as --dry-run") {
                items.append(Item(action: towardLocal ? .copyToLocal : .copyToRemote, path: path))
            } else if rest.hasPrefix("move into backup dir as --dry-run") {
                items.append(Item(action: towardLocal ? .removeLocal : .removeRemote, path: path))
            } else if rest.hasPrefix("move as --dry-run") {
                items.append(Item(action: towardLocal ? .replaceLocal : .replaceRemote, path: path))
            }
        }
        // Bir dosyanın değişmesi önce yedeğe taşıma, sonra kopyalamadır: ikisi bir "değişecek" öğesi sayılır.
        let replaced = Set(items.filter { $0.action == .replaceLocal || $0.action == .replaceRemote }.map { "\($0.action == .replaceLocal)|\($0.path)" })
        items.removeAll { item in
            (item.action == .copyToLocal && replaced.contains("true|\(item.path)")) || (item.action == .copyToRemote && replaced.contains("false|\(item.path)"))
        }
        return SyncPlan(items: items)
    }

    /// Tek yönlü denemenin `core/transferred` listesinden ve sayılarından: "transferring" kopyalanacak, aynı adlı "moving"
    /// ise önce yedeğe taşınacak (değişecek) dosyadır. rclone listede en çok 100 öğe tutar; sayılar `core/stats`'tan gelir.
    public static func oneWay(mode: SyncMode, transferred: [JSONValue], stats: RcloneClient.Stats) -> SyncPlan {
        let towardRemote = mode == .upload
        var moved = Set<String>()
        var copied: [String] = []
        for item in transferred {
            guard let name = item["name"]?.string, !name.isEmpty else { continue }
            switch item["what"]?.string {
            case "moving": moved.insert(name)
            case "transferring": copied.append(name)
            default: break
            }
        }
        let items = copied.map { name in
            Item(action: moved.contains(name) ? (towardRemote ? .replaceRemote : .replaceLocal) : (towardRemote ? .copyToRemote : .copyToLocal),
                 path: name)
        }
        let replacing = max(stats.renames, items.filter { $0.action == .replaceRemote || $0.action == .replaceLocal }.count)
        let copying = max(0, max(stats.transfers, items.count) - replacing)
        let counts: [Action: Int] = towardRemote ? [.copyToRemote: copying, .replaceRemote: replacing] : [.copyToLocal: copying, .replaceLocal: replacing]
        return SyncPlan(items: items, counts: counts.filter { $0.value > 0 })
    }
}

/// Eşitlemenin sabitleri ve rclone çıktısının okunması.
public enum FolderSync {
    /// Sunucudaki yedeklerin klasörü (eşitlenen klasörün kökünde, süzgeçle eşitlemenin dışında).
    public static let backupFolderName = ".descarcator-sync-backups"
    /// İki yönlü eşitlemenin işaret dosyası (`checkAccess`): iki tarafta da bulunmalıdır.
    public static let markerName = ".descarcator-sync"
    /// Çakışan iki sürümün ad ekleri ("rapor.local-conflict1.pdf", "rapor.remote-conflict1.pdf").
    public static let conflictSuffix = "local-conflict,remote-conflict"
    /// Bu süreden eski kilit bayat sayılır (rclone'un en küçüğü 2 dk); çalışan bisync kilidini yeniler.
    public static let maxLock = "2m"
    public static let defaultMaxDeletePercent = 50
    public static let maxDeleteRange = 1...100
    /// Kendiliğinden çalışma aralıkları (dakika).
    public static let intervalChoices = [15, 60, 360, 1440]
    /// rclone'un iki yolun adından ürettiği çalışma dosyası adının sınırı (dosya sistemi: 255 bayt).
    public static let maxSessionNameLength = 255
    /// Madde 512: bisync'in çalışma klasöründeki en uzun ek (karşılaştırmanın listesi; rclone v1.75.2'de ölçüldü: oturum adı
    /// 237 bayta kadar her şey çalışır, 238'de karşılaştırma, 242'de çalışma, 252'de kilit dosyası "file name too long" olur).
    public static let longestSessionSuffix = ".path1.lst-dry-new"
    /// Madde 512: karşılaştırma eski biçimli adın ("{…}" ekiyle) listesini de arar (`stat`); o ad sığmazsa durur (ölçüldü:
    /// iki tarafı `local{Qmlrs}` olan uygulamada bugünkü ad 231 baytı geçince).
    public static let legacySessionSuffix = ".path1.lst"

    static func clampedMaxDelete(_ value: Int) -> Int { min(max(value, maxDeleteRange.lowerBound), maxDeleteRange.upperBound) }

    /// İşaret dosyasının içeriği (kullanıcı ne olduğunu görsün diye).
    public static let markerContents = Data("""
    Descarcator folder sync marker.
    Two-way sync stops when this file is missing on either side, so an empty or wrong folder is never synced.

    """.utf8)

    /// Yedek klasörünün adı: yerel saatle "2026-10-26 17.33.00.123" (":" Finder'da "/" görünür; milisaniyeler, art arda iki
    /// çalışma ayrı klasörlere yazsın diye).
    public static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        return formatter.string(from: date)
    }

    /// Çiftin kısa bağı (`<bağlar>/<kimliğin ilk 8 karakteri>`).
    public static func linkURL(for id: UUID, in links: URL) -> URL {
        links.appendingPathComponent(String(id.uuidString.prefix(8)).lowercased())
    }

    /// Taslağın çalışma dosyası adı uzunluğu (bağlantıya sormadan): yerel kısa bağ ve "bağlantı:klasör" metni. Bir `alias`
    /// gösterdiği klasörün yoluna çözülür (daha uzun); kesin denetim `RcloneClient.sessionNameLength`'tir. Sınırı aşan iki
    /// yönlü çift kurulmaz.
    public static func sessionNameLength(path1: String, path2: String) -> Int {
        let colon = path2.firstIndex(of: ":")
        let name = colon.map { String(path2[..<$0]) } ?? "local"
        let root = colon.map { String(path2[path2.index(after: $0)...]) } ?? path2
        return sessionFileLength(sessionPartLength(name: "local", root: path1), sessionPartLength(name: name, root: root))
    }

    /// Madde 512: bir tarafın bisync oturum adındaki uzunluğu (rclone v1.75.2 `bilib.SessionName`, ölçüldü). `local` yalnızca
    /// kökünü verir ("/a/b" → "a_b"); öteki bağlantılar "ad:kök"tür ("nas:x" → "nas_x"; `--local-no-clone` ile uygulamanın
    /// yerel bağlantısı `local{Qmlrs}` → "local__a_b"). Bugünkü adda "{…}" eki atılır, eski biçimli adda kalır; baştaki ve
    /// sondaki "/" kırpılır, ":", "/" ve boşluklar "_" olur (uzunluk değişmez). rclone adı kısaltmaz ya da özetlemez; `alias`
    /// (adlı ya da `:alias,remote=…:`) gösterdiği klasöre çözülür ve `workdir` adın dışındadır.
    public static func sessionPartLength(name: String, root: String) -> (current: Int, legacy: Int) {
        // Yalnızca eksiz "local" kökünü verir (`local{Qmlrs}` "local:" ile başlar).
        func length(_ shown: String) -> Int {
            let path = name == "local" ? root : shown + ":" + root
            return path.trimmingCharacters(in: CharacterSet(charactersIn: "/\\")).utf8.count
        }
        return (length(name.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)), length(name))
    }

    /// Madde 410: bir tarafın bisync oturum adındaki bugünkü biçimi (rclone v1.75.2 `bilib.SessionName`; ölçüldü 2026-11-07,
    /// `alias` ve sınamanın klasörleri: kilit `<workdir>/<taraf1>..<taraf2>.lck`). `local` yalnızca kökünü, öbürleri "ad:kök"ü
    /// verir; baştaki ve sondaki "/" ve "\" kırpılır, boşluklar, "\", "/", ":", "?" ve "*" "_" olur ("a b?c*d" → "a_b_c_d"),
    /// sonra metindeki ilk "{" ile ilk "}" arası atılır (`local{Qmlrs}` → `local`; kökteki sonraki "{ef}" kalır).
    public static func sessionPart(name: String, root: String) -> String {
        let path = (name == "local" ? root : name + ":" + root).trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        // Go'nun `\s`'i yalnızca ASCII boşluklarıdır (`[\t\n\f\r ]`).
        let canonical = path.replacingOccurrences(of: "[\t\n\u{0C}\r \\\\/:?*]", with: "_", options: .regularExpression)
        guard let open = canonical.firstIndex(of: "{"), let close = canonical.firstIndex(of: "}"), close > open else { return canonical }
        return String(canonical[..<open]) + String(canonical[canonical.index(after: close)...])
    }

    /// Madde 410: bisync'in kilit dosyasının adı (iki tarafın `operations/fsinfo` `Name` ve `Root`'undan).
    public static func lockFileName(_ side1: (name: String, root: String), _ side2: (name: String, root: String)) -> String {
        sessionPart(name: side1.name, root: side1.root) + ".." + sessionPart(name: side2.name, root: side2.root) + ".lck"
    }

    /// Madde 410: öldürülen rclone'un bayat kilidi kaldırıldı mı.
    public enum StaleLockRemoval: Equatable, Sendable {
        case removed
        /// Dosya yok: kaldırılacak bir şey kalmadı.
        case absent
        /// Dokunulmadı: düzenli dosya değil, çalışma klasöründe değil ya da kilidi şu anki rclone tutuyor.
        case kept
    }

    /// Madde 410: yalnızca çalışma klasörünün hemen içindeki tam `.lck` yolu, yalnızca düzenli bir dosyaysa (`lstat`; bağ ya da
    /// klasör değil) ve kilidin `PID`'i şu anki rclone'un değilse (v1.75.2'nin kilidi JSON'dur: `Session`, `PID`, `TimeRenewed`,
    /// `TimeExpires`; ölçüldü) kaldırılır. Başka hiçbir dosyaya dokunulmaz.
    public static func removeStaleLock(_ lock: URL, workdir: URL, livePID: Int32?) -> StaleLockRemoval {
        let path = lock.standardizedFileURL.path
        guard lock.pathExtension == "lck", (path as NSString).deletingLastPathComponent == workdir.standardizedFileURL.path else { return .kept }
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? .absent : .kept }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= 64 * 1024 else { return .kept }
        if let livePID, let data = FileManager.default.contents(atPath: path),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (object["PID"] as? String).flatMap(Int32.init) == livePID || (object["PID"] as? Int).map(Int32.init) == livePID {
            return .kept
        }
        return unlink(path) == 0 ? .removed : (errno == ENOENT ? .absent : .kept)
    }

    /// Madde 512: iki tarafın oturum adı uzunluklarından bisync'in en uzun çalışma dosyası adı: bugünkü ad ".." ve en uzun ekle
    /// ya da eski biçimli ad ve listesinin ekiyle (hangisi uzunsa). `maxSessionNameLength`'i aşarsa karşılaştırma durur.
    public static func sessionFileLength(_ part1: (current: Int, legacy: Int), _ part2: (current: Int, legacy: Int)) -> Int {
        max(part1.current + 2 + part2.current + longestSessionSuffix.utf8.count,
            part1.legacy + 2 + part2.legacy + legacySessionSuffix.utf8.count)
    }

    /// Günlük satırının iletisi: ANSI renk kodları ve "2026/10/26 17:31:00 NOTICE: " öneki çıkarılır.
    static func message(of line: String) -> String {
        let plain = stripANSI(line)
        for level in ["NOTICE: ", "ERROR : ", "INFO  : ", "DEBUG : "] {
            if let range = plain.range(of: level) { return String(plain[range.upperBound...]) }
        }
        return plain
    }

    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
    }

    /// "- WARNING  New or changed in both paths  - sub/same.txt" → "sub/same.txt".
    static func trailingPath(_ line: String) -> String {
        guard let range = line.range(of: " - ", options: .backwards) else { return line }
        return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    /// Çakışan dosyaların sayısı (`output`'taki "New or changed in both paths" satırları).
    public static func conflicts(in output: String) -> Int {
        output.split(whereSeparator: \.isNewline).filter { stripANSI(String($0)).contains("New or changed in both paths") }.count
    }

    /// Günlüğün hata satırları (renksiz, öneksiz; en çok son `limit` satır).
    public static func errorLines(in output: String, limit: Int = 4) -> [String] {
        output.split(whereSeparator: \.isNewline).map(String.init).filter { stripANSI($0).contains("ERROR : ") }
            .map(message(of:)).suffix(limit).map { $0 }
    }

    /// Başarısız çalışmanın nedeni (rclone v1.75.2'nin iletileri).
    public enum Failure: Equatable, Sendable {
        /// `maxDelete` aşıldı ("Safety abort: too many deletes"); hiçbir şey değişmedi.
        case tooManyDeletes
        /// İşaret dosyası bir tarafta yok ("check file check failed", "Access test failed").
        case markerMissing
        /// Taban çizgisi yeniden kurulmalı ("Must run --resync to recover", önceki listeler yok).
        case needsBaseline
        /// Başka bir çalışmanın kilidi var ("prior lock file found").
        case locked
        /// Taban çizgisi kuruldu ama son karşılaştırma zamanları farklı buldu (bkz. `SyncRun.retried`).
        case outOfSyncAfterResync
        /// Madde 512: oturum adı 255 baytı aştı; çalışma klasöründeki kilit ya da liste dosyası "file name too long". rclone
        /// v1.75.2 bunu "prior lock file found" (`maxLock` olmadan), "cannot create lock file" ya da "Must run --resync to
        /// recover" ile bitirir (ölçüldü): taban çizgisi yeniden kurulmaz, yollar kısalmalıdır.
        case pathTooLong
    }

    /// Madde 512: bisync'in kilit (`.lck`) ya da liste (`.path1.lst…`) dosyasında ENAMETOOLONG.
    static let sessionFileTooLong = #"\.(lck|path[12]\.lst[a-z-]*): file name too long"#

    public static func failure(error: String?, output: String) -> Failure? {
        let text = stripANSI((error ?? "") + "\n" + output)
        // Önce: aynı çıktıda "prior lock file found" ve "Must run --resync" de bulunur.
        if text.range(of: sessionFileTooLong, options: .regularExpression) != nil { return .pathTooLong }
        if text.contains("too many deletes") { return .tooManyDeletes }
        if text.contains("check file check failed") || text.contains("Access test failed") { return .markerMissing }
        if text.contains("prior lock file found") { return .locked }
        if text.contains("path1 and path2 are out of sync") { return .outOfSyncAfterResync }
        if text.contains("Must run --resync") || text.contains("cannot find prior Path1 or Path2 listings") { return .needsBaseline }
        return nil
    }
}

extension RcloneClient {
    /// bisync'in çalışma dosyası adının gerçek uzunluğu: rclone adı iki yolun çözülmüş hâlinden (`operations/fsinfo`
    /// `Name` ve `Root`; bir `alias` bağlantısı gösterdiği yerel klasörün yolunu verir) ve en uzun uzantıdan kurar. Madde 512:
    /// rclone'un kuralıyla (`FolderSync.sessionPartLength`); `path1` çalışmanın vereceği biçimdir (kodlamalı yerel taraf uzundur).
    public func sessionNameLength(path1: String, path2: String) async throws -> Int {
        var parts: [(current: Int, legacy: Int)] = []
        for path in [path1, path2] {
            let info = try await call("operations/fsinfo", ["fs": .string(path)], timeout: 60)
            parts.append(FolderSync.sessionPartLength(name: info["Name"]?.string ?? "", root: info["Root"]?.string ?? path))
        }
        return FolderSync.sessionFileLength(parts[0], parts[1])
    }

    /// Madde 410: iki yönlü çalışmanın bisync kilit dosyası: `workdir` içinde, iki tarafın rclone'un çözdüğü hâlinden
    /// (`operations/fsinfo`; bir `alias` gösterdiği klasöre çözülür, uygulamanın yerel tarafı `local{…}`'dir).
    public func bisyncLockFile(of run: SyncRun) async throws -> URL {
        var sides: [(name: String, root: String)] = []
        for path in [run.bisyncPath1, run.remoteFs] {
            let info = try await call("operations/fsinfo", ["fs": .string(path)], timeout: 60)
            guard let name = info["Name"]?.string, let root = info["Root"]?.string else { throw RPCError.engine("fsinfo") }
            sides.append((name, root))
        }
        return URL(fileURLWithPath: run.workdir, isDirectory: true).appendingPathComponent(FolderSync.lockFileName(sides[0], sides[1]))
    }

    /// Çalışmanın sunucudaki yedek klasöründeki dosyalar (120 sn'ye kadar). Klasör yoksa 0 (rclone "directory not found");
    /// başka hatalar atılır (madde 380: sayılamayan yedekler sayılmış gibi gösterilmez).
    public func remoteBackupCount(of run: SyncRun) async throws -> Int {
        guard let colon = run.remoteBackup.firstIndex(of: ":") else { return 0 }
        let fs = String(run.remoteBackup[...colon])
        let path = String(run.remoteBackup[run.remoteBackup.index(after: colon)...])
        do {
            let result = try await call("operations/list", ["fs": .string(fs), "remote": .string(path),
                                                            "opt": ["recurse": true, "filesOnly": true]], timeout: 120)
            return result["list"]?.array?.count ?? 0
        } catch {
            if "\(error)".contains("directory not found") { return 0 }
            throw error
        }
    }

    /// Karşılaştırma: çalışmanın deneme hâli (hiçbir şey değişmez). İki yönlüde `sync/bisync` `dryRun` (taban çizgisi
    /// yoksa `resync` ile), tek yönlüde `sync/copy` `DryRun`. Görev iptal edilirse iş durur.
    public func previewSync(_ run: SyncRun, exclusions: [String], protectedRules: [String] = []) async throws -> SyncPlan {
        let (path, parameters) = run.call(dryRun: true, exclusions: exclusions, protectedRules: protectedRules)
        let (id, status) = try await runJobStatus(path, parameters, poll: .milliseconds(200))
        let output = status.output?["output"]?.string ?? ""
        guard status.success else { throw SyncRunError(message: status.error ?? "", output: output) }
        if run.mode == .twoWay { return SyncPlan.bisync(output: output) }
        let transferred = try await call("core/transferred", ["group": .string("job/\(id)")])["transferred"]?.array ?? []
        return SyncPlan.oneWay(mode: run.mode, transferred: transferred, stats: try await stats(job: id))
    }

    /// Bitmiş bir çalışmanın özeti. Yedeğe taşınan dosyalar yedek klasörlerinden sayılır (yerel klasör uygulama sayar);
    /// iki yönlüde her çakışma iki ad değişikliğidir ve rclone onları aktarım sayar.
    /// - Parameter listRemoteBackups: Çıkışta (madde 180) `false`: sunucudaki yedek klasörü listelenmez (120 sn'ye kadar),
    ///   özet `remoteBackupsListed: false` ile işaretlenir.
    public func summary(of run: SyncRun, output: String, stats: Stats, localBackupFiles: Int, listRemoteBackups: Bool = true) async -> SyncSummary {
        let conflicts = run.mode == .twoWay ? FolderSync.conflicts(in: output) : 0
        var remoteBackupFiles = 0
        let unlisted = run.mode != .download && !listRemoteBackups
        if run.mode != .download, listRemoteBackups, let count = try? await remoteBackupCount(of: run) { remoteBackupFiles = count }
        let backedUp = localBackupFiles + remoteBackupFiles
        // Madde 113: kuralla çözülen çakışma tek kopyalamadır (kazanan); kaybeden yedeğe taşınır ve yedeklerde sayılır.
        let perConflict = (run.conflictPolicy ?? .keepBoth) == .keepBoth ? 2 : 1
        let copied = run.mode == .twoWay ? stats.transfers - perConflict * conflicts : stats.transfers - stats.deletes
        return SyncSummary(copied: max(0, copied) + (run.carriedCopies ?? 0), backedUp: backedUp, conflicts: conflicts,
                           remoteBackupsListed: unlisted ? false : nil)
    }
}

/// Eşitleme denemesi ya da çalışması başarısız oldu; `message` rclone'un hatası, `output` günlüğü.
public struct SyncRunError: Error, Equatable, Sendable {
    public let message: String
    public let output: String

    public init(message: String, output: String) {
        self.message = message
        self.output = output
    }

    public var failure: FolderSync.Failure? { FolderSync.failure(error: message, output: output) }
}

/// Yerel klasörün dosyaları (göreli yol → boyut, değişiklik zamanı, inode). Eşitleme bir klasöre dosya yazmadan önce
/// alınır; çalışma bitince yeni ya da değişen dosyalar sunucudan gelmiştir ve karantinaya alınır (anayasa 7). Sembolik
/// bağlar izlenmez. Madde 505: çalışmanın önceki hâli olarak diske de yazılır (`RunBeforeStates`).
public struct LocalFolderSnapshot: Codable, Equatable, Sendable {
    public struct Stamp: Codable, Equatable, Sendable {
        public let size: Int64
        public let modified: Int64
        public let inode: UInt64
    }

    public let root: URL
    public let files: [String: Stamp]
    /// Yürünen alt klasörler (köke göre; madde 455: çalışmanın oluşturduğu klasörler için).
    public let folders: Set<String>
    /// Bu kadar dosyadan sonra okunmaz (karantina da aynı sınırı kullanır).
    public static let maxFiles = DownloadQuarantine.maxItems

    public init(root: URL, files: [String: Stamp], folders: Set<String> = []) {
        self.root = root
        self.files = files
        self.folders = folders
    }

    /// Klasör `readdir` ile yürünür (madde 85): FileManager'ın numaralandırıcısı "._" ile başlayan sıradan dosyaları
    /// göstermez, sunucudan gelen "._calis.command" karantinasız kalırdı.
    public static func take(_ root: URL) -> LocalFolderSnapshot {
        var files: [String: Stamp] = [:]
        let walk = DirectoryEntries.regularFilesAndFolders(under: root.standardizedFileURL.path, limit: maxFiles)
        for (relative, info) in walk.files {
            let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
            files[relative] = Stamp(size: Int64(info.st_size), modified: modified, inode: UInt64(info.st_ino))
        }
        return LocalFolderSnapshot(root: root, files: files, folders: Set(walk.folders))
    }

    /// Bu andan sonra yeni ya da değişmiş dosyalar. Yalnızca adı ya da yeri değişen dosya (aynı inode, boyut ve zaman;
    /// ör. çakışmada yerel kopyanın yeni adı) yeni sayılmaz.
    public func changedFiles(in later: LocalFolderSnapshot) -> [URL] {
        changedPaths(in: later).map { root.appendingPathComponent($0) }
    }

    /// `changedFiles`'ın köke göre yolları (sıralı).
    private func changedPaths(in later: LocalFolderSnapshot) -> [String] {
        let known = Set(files.values.map { "\($0.inode):\($0.size):\($0.modified)" })
        return later.files.compactMap { path, stamp in
            files[path] == stamp || known.contains("\(stamp.inode):\(stamp.size):\(stamp.modified)") ? nil : path
        }.sorted()
    }

    /// Madde 505: bu hâl bir sunucu klasör indirmesinin hedefinden önce alındıysa indirmenin getirdiği öğeler,
    /// `DownloadQuarantine.apply`'a verilecek en küçük liste. Klasör yoktu ya da boştu: kökün kendisi (içindeki her şey
    /// çalışmayla geldi, bugünkü bütün klasör işaretlemesi). Değilse yeni ya da değişen dosyalar ve en üstteki yeni
    /// klasörler (yeni bir klasörün içi o klasörle işaretlenir); önceden duran dosyalara dokunulmaz.
    public func receivedItems(in later: LocalFolderSnapshot) -> [URL] {
        if files.isEmpty && folders.isEmpty { return [root] }
        let newFolders = later.folders.subtracting(folders)
        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        let topFolders = newFolders.filter { !newFolders.contains(parent($0)) }
        let looseFiles = changedPaths(in: later).filter { !newFolders.contains(parent($0)) }
        return (topFolders + looseFiles).sorted().map { root.appendingPathComponent($0) }
    }
}

/// rclone'un yarım dosyaları (madde 370). rclone v1.75.2 bir dosyayı `<ad>.<8 küçük onaltılık>.partial` adıyla yazar ve
/// bitince adını değiştirir; iş durdurulunca (`job/stop`) yarım dosyayı siler, ama disk yazarken zorla çıkarılırsa dosya
/// kalır (madde 210'da ölçüldü: 4 dosya) ve iki yönlü eşitlemenin sonraki karşılaştırması onu sunucuya kopyalanacak yeni
/// bir dosya sayıyordu. Artık sayılan yalnızca tam bu biçimdeki dosyadır ve ya `<ad>` yanında durur ya da çiftin diskçe
/// kesilmiş bir çalışması sırasında oluşmuştur (`SyncPair.interruptedRuns`, dosyanın oluşturma zamanıyla). Kullanıcının
/// ".partial" ile biten öbür dosyaları ("rapor.partial", "a.txt.partial", büyük harfli ya da onaltılık olmayan ekler) ve
/// biçime uyan ama kesilmiş bir çalışmanın dışında oluşmuş, yanında `<ad>` olmayan dosyalar her zaman eşitlenir. Artıklar
/// silinmez: eşitlemenin dışında tutulur ve kullanıcı onaylarsa Çöp Sepeti'ne taşınır.
public enum RclonePartials {
    public static let suffix = ".partial"
    /// Oluşturma zamanının payı (HFS+ saniyeye yuvarlar; `sync-pairs.json`'daki tarihler de saniyedir).
    public static let tolerance: TimeInterval = 2
    /// Çiftin sakladığı en çok kesilmiş çalışma.
    public static let maxInterruptedRuns = 16

    /// `<ad>.<8 küçük onaltılık>.partial` → `<ad>` (boş olamaz); başka her ad nil. rclone eki `%08x` ile yazar.
    public static func baseName(of name: String) -> String? {
        let bytes = Array(name.utf8)
        let tail = Array(suffix.utf8)
        guard bytes.count > tail.count + 9, bytes.suffix(tail.count).elementsEqual(tail) else { return nil }
        let hashEnd = bytes.count - tail.count
        let hashStart = hashEnd - 8
        guard bytes[hashStart - 1] == UInt8(ascii: "."),
              bytes[hashStart..<hashEnd].allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        return String(decoding: bytes[..<(hashStart - 1)], as: UTF8.self)
    }

    /// Bir taramanın sonucu. `paths`: artıklar (köke göre, sıralı). `matchedRuns`: biçime uyan bir dosyanın oluştuğu
    /// kesilmiş çalışmalar (öbürleri artık bırakmamıştır). `complete`: klasör açıldı ve dosya sınırına varılmadı (eski
    /// aralıklar yalnızca o zaman unutulur).
    public struct Scan: Equatable, Sendable {
        public var paths: [String]
        public var matchedRuns: [DateInterval]
        public var complete: Bool
    }

    /// Dosyalardan (köke göre yol → oluşturma zamanı) artıklar.
    public static func leftovers(files: [String: Date], interruptedRuns: [DateInterval], complete: Bool = true) -> Scan {
        var paths: [String] = []
        var matched = Set<Int>()
        for (path, created) in files {
            let slash = path.lastIndex(of: "/")
            let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
            guard let base = baseName(of: name) else { continue }
            let basePath = slash.map { String(path[...$0]) + base } ?? base
            let runs = interruptedRuns.indices.filter {
                DateInterval(start: interruptedRuns[$0].start - tolerance, end: interruptedRuns[$0].end + tolerance).contains(created)
            }
            matched.formUnion(runs)
            if files[basePath] != nil || !runs.isEmpty { paths.append(path) }
        }
        return Scan(paths: paths.sorted(), matchedRuns: interruptedRuns.indices.filter(matched.contains).map { interruptedRuns[$0] },
                    complete: complete)
    }

    /// Klasörün taranması (`readdir`, bağlantılar izlenmez; madde 85).
    public static func scan(_ root: URL, interruptedRuns: [DateInterval]) -> Scan {
        let path = root.standardizedFileURL.path
        var info = stat()
        let opened = lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && DirectoryEntries.names(atPath: path) != nil
        let entries = DirectoryEntries.regularFiles(under: path, limit: LocalFolderSnapshot.maxFiles)
        var files: [String: Date] = [:]
        for (relative, info) in entries {
            let birth = info.st_birthtimespec
            files[relative] = Date(timeIntervalSince1970: TimeInterval(birth.tv_sec) + TimeInterval(birth.tv_nsec) / 1_000_000_000)
        }
        return leftovers(files: files, interruptedRuns: interruptedRuns, complete: opened && entries.count < LocalFolderSnapshot.maxFiles)
    }

    /// Madde 410: her derinlikte yalnızca rclone'un adıyla (`<ad>.<8 küçük onaltılık>.partial`) uyan dosyaları dışlayan kural.
    /// rclone v1.75.2 ile ölçüldü (yerel `rclone serve sftp`): `bisync --resync --dry-run` ve `copy` öldürülmüş çalışmanın
    /// `big.bin.57ef4182.partial`'ını bununla planlamaz, öbür dosyalar eskisi gibi gelir.
    public static let patternRule = "*." + String(repeating: "[0-9a-f]", count: 8) + suffix

    /// Madde 410: öldürülen düz (eşitleme dışı) tek dosya yüklemesinin hedef klasörünün tek bir listesinden, yalnızca
    /// yüklemenin kendisinin yazabileceği yarım dosyalar: tam `<yüklenen ad>.<8 küçük onaltılık>.partial` adlı dosyalar
    /// (klasörler, büyük harfli ya da kısa ekler, başka adların yarım dosyaları sayılmaz). rclone v1.75.2 eki kaynağın
    /// parmak izinden türetir (yerel `rclone serve sftp` ile ölçüldü): aynı dosyanın sürdürülen yüklemesi aynı yarım
    /// dosyaya yazıp adını değiştirir, kaynak arada değiştiyse öldürülen çalışmanınki sunucuda kalır. Sıralı adlar.
    public static func uploadLeftovers(of name: String, in entries: [RemoteEntry]) -> [String] {
        guard !name.isEmpty else { return [] }
        return entries.filter { !$0.isDirectory && !$0.name.contains("/") && baseName(of: $0.name) == name }.map(\.name).sorted()
    }

    /// `alt/<ad>.<8 küçük onaltılık>.partial` → `alt/<ad>` (klasörüyle); başka her yol nil.
    public static func basePath(of path: String) -> String? {
        let slash = path.lastIndex(of: "/")
        let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
        guard let base = baseName(of: name) else { return nil }
        return slash.map { String(path[...$0]) + base } ?? base
    }

    /// Madde 410: öldürülen klasör yüklemesinin hedef klasörünün tek bir özyinelemeli listesinden (`entries`, yollar
    /// bağlantının köküne göre), yalnızca yüklemenin gönderdiği bir dosyanın (`sent`: yerel kaynak ağacında köke göre
    /// yollar) kendi klasöründeki `<ad>.<8 küçük onaltılık>.partial` dosyaları. rclone v1.75.2 yarım dosyayı hedef dosyanın
    /// klasörüne yazar (yerel `rclone serve sftp` ile ölçüldü). Döner: `root`'a göre yollar, sıralı.
    public static func folderUploadLeftovers(sent: Set<String>, root: String, in entries: [RemoteEntry]) -> [String] {
        let root = RemotePath.normalized(root)
        let prefix = root.isEmpty ? "" : root + "/"
        return entries.compactMap { entry -> String? in
            let path = RemotePath.normalized(entry.path)
            guard !entry.isDirectory, path.hasPrefix(prefix), path.count > prefix.count else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            guard let base = basePath(of: relative), sent.contains(base) else { return nil }
            return relative
        }.sorted()
    }

    /// rclone dışlama kuralı: eşitlenen klasörün köküne bağlı ("/alt/a.txt.1a2b3c4d.partial"), glob karakterleri kaçışlı
    /// (rclone v1.75.2 ile denendi: yalnızca o dosya dışlanır).
    public static func excludeRule(_ path: String) -> String {
        var rule = "/"
        for character in path {
            if "\\*?[]{}".contains(character) { rule.append("\\") }
            rule.append(character)
        }
        return rule
    }
}
