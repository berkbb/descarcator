// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Uygulamanın her aktarım için sakladığı kayıt (transfers.json).
///
/// - aria2 bitmiş indirmeleri oturum dosyasına yazmaz; kayıt, uygulama yeniden açılınca da listede kalmalarını sağlar.
/// - rclone işleri motor kapanınca kaybolur; kayıt, aktarımın tanımını (`RcloneSpec`) saklar ve sürdürmeyi sağlar.
/// - Torrentlerin durumunu Transmission saklar; kayıt yalnızca karantina ve bildirim gibi uygulama bilgilerini tutar.
public struct TransferRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: TransferID
    public var name: String
    /// Her durum değişikliği zaman çizelgesine yazılır (madde 107; başlatıcılarda yazılmaz).
    public var status: TransferStatus {
        didSet { if let kind = TransferEvent.kind(from: oldValue, to: status) { noteEvent(kind) } }
    }
    public var direction: TransferDirection
    public var source: String?
    public var directory: String?
    public var localPath: String?
    public var totalBytes: Int64?
    public var completedBytes: Int64
    public var addedAt: Date
    public var finishedAt: Date?
    public var errorMessage: String?
    /// Uygulama kapanırken ya da rclone dururken yarıda kalan aktarım zaman çizelgesine yazılır (madde 107).
    public var note: TransferNote? {
        didSet { if note == .interrupted, oldValue != .interrupted { noteEvent(.interrupted) } }
    }
    /// Biten indirmenin dosyaları karantina ile işaretlendi.
    public var quarantined: Bool
    /// "İndirme bitti" bildirimi gönderildi.
    public var notified: Bool
    /// Aktarım bitmemiş hâlde görüldü (zaten diskte olan bir torrentin verisi "indirilmiş" sayılmaz, işaretlenmez).
    public var sawIncomplete: Bool
    public var rclone: RcloneSpec?
    /// İndirme bitince (karantinadan sonra) açılır ("İndirince aç").
    public var openWhenDone: Bool
    /// Klasör izni beklerken eklenen ve hemen başlatılması istenmeyen torrent (madde 23): izin gelince duraklatılmış kalır.
    public var staysPausedAfterFolderAccess: Bool
    /// Torrent hazırlık klasöründe, adlarının hedefte denetlenmesini bekliyor (nil: denetlendi ya da torrent değil).
    public var nameCheck: TorrentNameCheck?
    /// Listedeki yeri (madde 18; küçük önce). nil: eklenme zamanına göre (taşınmamış aktarımlar ve eski kayıtlar).
    public var queueOrder: Double?
    /// Torrent yarım indirme klasöründe iniyor; bitince bu klasöre taşınacak (madde 22). nil: torrent hedefinde.
    public var finalDirectory: String? {
        // Madde 523: kaydedilen disk o klasörün diskidir; klasör değişince yeniden öğrenilir.
        didSet { if finalDirectory != oldValue { finalVolume = nil } }
    }
    /// `finalDirectory`'nin bulunduğu çıkarılabilen disk (madde 523; klasör ilk görüldüğünde yazılır, UUID'siyle): bitince
    /// aynı adla takılı başka bir diske taşınmaz. nil: başlangıç diski, henüz görülmedi ya da eski kayıt.
    public var finalVolume: DiskVolume?
    /// Torrentin verisinin taşınmakta olduğu ya da taşınması yarıda kalan klasör (madde 523; istek gönderilmeden önce
    /// yazılır, taşıma bitince silinir): verinin bir bölümü burada olabilir. Yer beklemesi bu klasörün diskine bakar ve
    /// aynı klasöre yeniden taşıma torrentin kendi taşınmış yarısını tanır. nil: taşıma yok (eski kayıtlar da).
    public var moveTarget: String?
    /// Klasör eşitlemesi çalışmasının özeti (madde 31; bitince).
    public var syncSummary: SyncSummary?
    /// Klasör yüklemesinin ya da eşitlemesinin son başlatılışında dışarıda bırakılan, kum havuzunun korduğu öğeler (madde
    /// 90–91; klasöre göre yollar): içindeki kişisel veri klasörleri ve kişisel dosyaların ikinci adları. nil: yok.
    public var leftOut: [String]?
    /// Etiketler (madde 21). aria2 ve rclone aktarımlarında tek kaynak budur; torrentlerde Transmission'ın sakladığının
    /// kopyasıdır (motor çalışmıyorken de gösterilir).
    public var labels: [String]
    /// Bitince yapılan doğrulamanın sonucu (madde 24; nil: yapılmadı) ve kaç kez yapıldığı (bozuk bulunan torrent onarılınca
    /// bir kez daha doğrulanır, sonra durur).
    public var verification: TransferVerification? {
        didSet {
            if verification != oldValue, let kind = verification.flatMap(TransferEvent.kind(for:)) { noteEvent(kind) }
        }
    }
    public var verificationAttempts: Int
    /// İndirme klasörünün bulunduğu çıkarılabilen disk (madde 67; klasör ilk görüldüğünde yazılır, başlangıç diskinde nil):
    /// disk çıkarılınca aktarımın beklediği birim, adı aynı başka bir diskle karışmasın diye UUID'siyle.
    public var volume: DiskVolume?
    /// Diski bekliyor (madde 67; `status == .waitingForDisk`): nedeni, birimi, gereken ve boş alan.
    public var diskWait: DiskWait?
    /// Kullanıcının eklerken verdiği özet (madde 69; yalnızca aria2 bağlantıları). aria2'nin oturum dosyası da saklar;
    /// kayıttaki kopya yeniden denemeyi, başka klasöre indirmeyi ve oturumu kaybolan indirmeyi de denetletir.
    public var expectedChecksum: ExpectedChecksum?
    /// Kullanıcının eklerken verdiği kaynak sayfa (madde 518; yalnızca aria2 bağlantıları, `Referer` başlığı). Özet gibi:
    /// yeniden denemede ve başka klasöre indirmede yeniden verilir. nil: yok (eski kayıtlar da).
    public var referer: String?
    /// "Arşivleri indirme bitince çıkar" (madde 70) bu indirme için bir kez kararlaştırıldı (çıkarıldı ya da atlandı):
    /// yeniden açılışta ve sonraki yenilemelerde bir daha çıkarılmaz.
    public var archiveHandled: Bool
    /// Uygulamanın gördüğü veri taşıma süresi (madde 72; saniye): indirirken, gönderirken ya da magnet bilgisi alınırken
    /// geçen yenileme aralıkları. Geçmişin süresi ve ortalama hızı buna göre hesaplanır; eski kayıtlarda 0.
    public var activeSeconds: Double
    /// Pil kritik seviyedeyken uygulama duraklattı (madde 476; `AppModel.pausedForBattery`'nin kopyası, kaydedilirken
    /// yazılır): bekleme sürerken çıkılırsa açılışta bekleme yeniden kurulur, güç gelince yalnızca bunlar sürer. Eski
    /// kayıtlarda false.
    public var pausedForBattery: Bool
    /// Kuyruk bekletilirken uygulama duraklattı (madde 105; `AppModel.pausedForQueueHold`'un kopyası, kaydedilirken
    /// yazılır): kuyruk sürdürülünce yalnızca bunlar sürer. Eski kayıtlarda false.
    public var pausedForQueueHold: Bool
    /// Bu aktarımın kendi hız sınırı (madde 112; KB/sn, 1000 bayt): aria2'de `max-download-limit`, rclone'da işin
    /// `BwLimitFile`'ı. nil sınırsız; eski kayıtlarda nil.
    public var speedLimitKB: Int?
    /// Torrent bitince en üstteki öğenin inode'u (madde 480; yalnızca kalıcı kimlikli birimlerde, FAT'ta nil): Çöp
    /// Sepeti'nde aynı adlı başka bir öğe verisi sayılmaz, yeniden adlandırılan öğe de bulunur. Yol değişince (Veriyi
    /// Taşı…) silinir; eski kayıtlarda nil (yalnızca ad ve boyut).
    public var topItemInode: UInt64?
    /// Verisi Çöp Sepeti'nde bulunup durdurulan torrentin oradaki adı (madde 481; "film 2.mkv" gibi yeniden adlandırılmış
    /// olabilir): Çöp Sepeti'nde Göster bu adla bakar.
    public var trashedName: String?
    /// Bir Metalink belgesinin dosyası (madde 483; yerel ya da bağlantıdan gelen belge, aria2'nin bir bağlantıdan açtığı
    /// belge de, madde 482): Yeniden Dene bağlantıyı yeniden eklemez, nedenini söyler. Yalnızca true yazılır; eski kayıtlarda nil.
    public var fromMetalink: Bool?
    /// Madde 82: FAT ya da exFAT klasörüne aria2'nin uygun olmayan adla başlattığı indirme bu kayıtla bir kez uygun adla
    /// yeniden eklendi (ya da eklenemedi): bir daha yeniden başlatılmaz. Yalnızca true yazılır; eski kayıtlarda nil.
    public var portableRestart: Bool?
    /// Madde 114: "Yüklenen dosyaları doğrulanınca Çöp Sepeti'ne taşı" açıkken başlatılan dosya ya da klasör yüklemesi: bitince
    /// sunucudaki kopya özetle doğrulanır, aynıysa kaynak Çöp Sepeti'ne taşınır; sonuç ne olursa olsun bir kez (sonra nil).
    /// Yalnızca true yazılır; eski kayıtlarda nil.
    public var trashSourceAfterUpload: Bool?
    /// Düz tek dosya yüklemesinin kaynağı, rclone işi son başladığında (madde 67, yükleme kaynağı): kaynağın diski
    /// çıkarılıp geri gelince yükleme yalnızca dosya aynıysa sürer. Eski kayıtlarda nil (karşılaştırılmadan sürer).
    public var uploadSource: UploadSourceStamp?
    /// Zaman çizelgesi (madde 107): ne zaman başladığı, duraklatıldığı, diski beklediği, doğrulandığı, hata verdiği ya da
    /// motoruna yeniden eklendiği. Eklenme zamanı `addedAt`'tir. Yol, ad ya da ileti tutmaz; en çok `TransferEvent.limit`
    /// olay. nil: henüz olay yok (eski kayıtlar da).
    public var timeline: [TransferEvent]?

    public init(id: TransferID, name: String, status: TransferStatus, direction: TransferDirection = .download,
                source: String? = nil, directory: String? = nil, localPath: String? = nil, totalBytes: Int64? = nil,
                completedBytes: Int64 = 0, addedAt: Date = Date(), finishedAt: Date? = nil, errorMessage: String? = nil,
                note: TransferNote? = nil, quarantined: Bool = false, notified: Bool = false, sawIncomplete: Bool = false,
                rclone: RcloneSpec? = nil, openWhenDone: Bool = false, staysPausedAfterFolderAccess: Bool = false,
                nameCheck: TorrentNameCheck? = nil, queueOrder: Double? = nil, finalDirectory: String? = nil,
                syncSummary: SyncSummary? = nil, labels: [String] = [], expectedChecksum: ExpectedChecksum? = nil,
                referer: String? = nil) {
        self.labels = TransferLabels.normalized(labels)
        self.expectedChecksum = expectedChecksum
        self.referer = referer.flatMap(LinkReferer.validated)
        archiveHandled = false
        activeSeconds = 0
        pausedForBattery = false
        pausedForQueueHold = false
        verification = nil
        verificationAttempts = 0
        volume = nil
        diskWait = nil
        self.id = id
        self.name = name
        self.status = status
        self.direction = direction
        self.source = source
        self.directory = directory
        self.localPath = localPath
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
        self.addedAt = addedAt
        self.finishedAt = finishedAt
        self.errorMessage = errorMessage
        self.note = note
        self.quarantined = quarantined
        self.notified = notified
        self.sawIncomplete = sawIncomplete
        self.rclone = rclone
        self.openWhenDone = openWhenDone
        self.staysPausedAfterFolderAccess = staysPausedAfterFolderAccess
        self.nameCheck = nameCheck
        self.queueOrder = queueOrder
        self.finalDirectory = finalDirectory
        self.syncSummary = syncSummary
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, status, direction, source, directory, localPath, totalBytes, completedBytes, addedAt, finishedAt
        case errorMessage, note, quarantined, notified, sawIncomplete, rclone, openWhenDone, staysPausedAfterFolderAccess, nameCheck
        case queueOrder, finalDirectory, syncSummary, labels, verification, verificationAttempts, volume, diskWait, expectedChecksum
        case archiveHandled, activeSeconds, leftOut, pausedForBattery, topItemInode, trashedName, fromMetalink, pausedForQueueHold, speedLimitKB, timeline
        case trashSourceAfterUpload, uploadSource, portableRestart, referer, finalVolume, moveTarget
    }

    /// Eksik ya da bilinmeyen alanlar varsayılanlarla okunur (geriye dönük uyumluluk).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(TransferID.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? id.native
        status = (try? container.decodeIfPresent(TransferStatus.self, forKey: .status)) ?? .paused
        direction = (try? container.decodeIfPresent(TransferDirection.self, forKey: .direction)) ?? .download
        source = try? container.decodeIfPresent(String.self, forKey: .source)
        directory = try? container.decodeIfPresent(String.self, forKey: .directory)
        localPath = try? container.decodeIfPresent(String.self, forKey: .localPath)
        totalBytes = try? container.decodeIfPresent(Int64.self, forKey: .totalBytes)
        completedBytes = (try? container.decodeIfPresent(Int64.self, forKey: .completedBytes)) ?? 0
        addedAt = (try? container.decodeIfPresent(Date.self, forKey: .addedAt)) ?? Date(timeIntervalSince1970: 0)
        finishedAt = try? container.decodeIfPresent(Date.self, forKey: .finishedAt)
        errorMessage = try? container.decodeIfPresent(String.self, forKey: .errorMessage)
        note = try? container.decodeIfPresent(TransferNote.self, forKey: .note)
        quarantined = (try? container.decodeIfPresent(Bool.self, forKey: .quarantined)) ?? false
        notified = (try? container.decodeIfPresent(Bool.self, forKey: .notified)) ?? false
        sawIncomplete = (try? container.decodeIfPresent(Bool.self, forKey: .sawIncomplete)) ?? false
        rclone = try? container.decodeIfPresent(RcloneSpec.self, forKey: .rclone)
        openWhenDone = (try? container.decodeIfPresent(Bool.self, forKey: .openWhenDone)) ?? false
        staysPausedAfterFolderAccess = (try? container.decodeIfPresent(Bool.self, forKey: .staysPausedAfterFolderAccess)) ?? false
        nameCheck = try? container.decodeIfPresent(TorrentNameCheck.self, forKey: .nameCheck)
        queueOrder = (try? container.decodeIfPresent(Double.self, forKey: .queueOrder)).flatMap { $0.isFinite ? $0 : nil }
        finalDirectory = (try? container.decodeIfPresent(String.self, forKey: .finalDirectory)).flatMap { $0.isEmpty ? nil : $0 }
        finalVolume = finalDirectory == nil ? nil : ((try? container.decodeIfPresent(DiskVolume.self, forKey: .finalVolume)) ?? nil)
        moveTarget = (try? container.decodeIfPresent(String.self, forKey: .moveTarget)).flatMap { $0.isEmpty ? nil : $0 }
        syncSummary = try? container.decodeIfPresent(SyncSummary.self, forKey: .syncSummary)
        labels = TransferLabels.normalized((try? container.decodeIfPresent([String].self, forKey: .labels)) ?? [])
        // Uygulama kapanırken süren doğrulama yarıda kalmıştır: yapılmamış sayılır (bilinmeyen değerler de).
        verification = (try? container.decodeIfPresent(TransferVerification.self, forKey: .verification)).flatMap { $0 == .running ? nil : $0 }
        verificationAttempts = max(0, (try? container.decodeIfPresent(Int.self, forKey: .verificationAttempts)) ?? 0)
        volume = (try? container.decodeIfPresent(DiskVolume.self, forKey: .volume)) ?? nil
        diskWait = (try? container.decodeIfPresent(DiskWait.self, forKey: .diskWait)) ?? nil
        // Bilinmeyen tür ya da bozuk özet (daha yeni bir sürüm): yok sayılır.
        expectedChecksum = (try? container.decodeIfPresent(ExpectedChecksum.self, forKey: .expectedChecksum)) ?? nil
        // Geçersiz ya da başka türden değer yok sayılır.
        referer = ((try? container.decodeIfPresent(String.self, forKey: .referer)) ?? nil).flatMap(LinkReferer.validated)
        archiveHandled = (try? container.decodeIfPresent(Bool.self, forKey: .archiveHandled)) ?? false
        leftOut = (try? container.decodeIfPresent([String].self, forKey: .leftOut)).flatMap { $0.isEmpty ? nil : $0 }
        activeSeconds = (try? container.decodeIfPresent(Double.self, forKey: .activeSeconds)).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        pausedForBattery = (try? container.decodeIfPresent(Bool.self, forKey: .pausedForBattery)) ?? false
        pausedForQueueHold = (try? container.decodeIfPresent(Bool.self, forKey: .pausedForQueueHold)) ?? false
        speedLimitKB = (try? container.decodeIfPresent(Int.self, forKey: .speedLimitKB)).flatMap { $0 > 0 ? $0 : nil }
        topItemInode = (try? container.decodeIfPresent(UInt64.self, forKey: .topItemInode)) ?? nil
        trashedName = (try? container.decodeIfPresent(String.self, forKey: .trashedName)).flatMap { $0.isEmpty ? nil : $0 }
        fromMetalink = (try? container.decodeIfPresent(Bool.self, forKey: .fromMetalink)) == true ? true : nil
        portableRestart = (try? container.decodeIfPresent(Bool.self, forKey: .portableRestart)) == true ? true : nil
        trashSourceAfterUpload = (try? container.decodeIfPresent(Bool.self, forKey: .trashSourceAfterUpload)) == true ? true : nil
        uploadSource = (try? container.decodeIfPresent(UploadSourceStamp.self, forKey: .uploadSource)) ?? nil
        timeline = (try? container.decodeIfPresent(TransferEventList.self, forKey: .timeline)).flatMap { $0.events.isEmpty ? nil : $0.events }
        // Bekleme durumu ile nedeni birlikte tutarlıdır: nedeni okunamayan bekleme duraklatılmış sayılır (hiçbir şey
        // kendiliğinden başlamaz), bekleme durumu olmayan kaydın nedeni atılır.
        if status == .waitingForDisk, diskWait == nil { status = .paused }
        if status != .waitingForDisk { diskWait = nil }
        // Madde 520 (e): eski bir sürümün motordan alıp yazdığı, kaydın klasörünün dışını gösteren aria2 ya da rclone indirme
        // yolu okunmaz: o yolla hiçbir eylem (Çöp Sepeti, açma, çıkarma) yapılmaz.
        if let path = localPath, !keepsLocalPath(path) {
            localPath = nil
            topItemInode = nil
        }
    }

    /// Zaman çizelgesine bir olay ekler (madde 107; `TransferEvent.append`'in kuralları).
    public mutating func noteEvent(_ kind: TransferEvent.Kind, at date: Date = Date()) {
        var events = timeline ?? []
        TransferEvent.append(TransferEvent(kind, at: date), to: &events)
        timeline = events
    }

    /// Zaman çizelgesinin "Eklendi" satırı (madde 500): motorun eklenme zamanı, yoksa kaydınki. Eklenme zamanı olmayan
    /// eski bir kayıt 1970'e çözülür; o zaman nil (satır gösterilmez). Olayı olmayan eski kayıtta da çizelge bununla başlar.
    public func timelineAdded(engine: Date?) -> Date? {
        [engine, addedAt].compactMap { $0 }.first { $0.timeIntervalSince1970 > 0 }
    }

    /// Listedeki sıranın anahtarı: taşınmış aktarımda yeri, öbürlerinde eklenme zamanı (taşınanların yerleri 0, 1, 2…
    /// olduğundan sonradan eklenenler en alta gelir).
    public var queueKey: Double { queueOrder ?? addedAt.timeIntervalSince1970 }

    /// Kaydın gösterilecek aktarımı (motor bu aktarımı bildirmediğinde).
    public var transfer: Transfer {
        var transfer = Transfer(
            id: id, name: name, status: status, direction: direction, totalBytes: totalBytes, completedBytes: completedBytes,
            directory: directory.map { URL(fileURLWithPath: $0, isDirectory: true) },
            localPath: localPath.map { URL(fileURLWithPath: $0) }, source: source, errorMessage: errorMessage,
            noteKey: note, addedAt: addedAt, finishedAt: finishedAt, syncSummary: syncSummary, labels: labels,
            verification: verification, diskWait: diskWait
        )
        transfer.leftOut = leftOut ?? []
        transfer.leftOutICloud = rclone?.leftOutDataless ?? []
        transfer.skippedLinks = rclone?.skippedLinks ?? 0
        transfer.serverPartials = rclone?.serverPartials?.count ?? 0
        return transfer
    }

    /// Madde 520 (e): kayıt bu yolu tutabilir mi. aria2 ve rclone indirmelerinin yolu kaydın klasörünün (uygulamanın ya da
    /// kullanıcının verdiği) içinde olmalıdır (`ReportedPath.isInside`; dosya sistemine sorulmaz). Torrentlerin adını
    /// `TransmissionMapper.staysInsideFolder` denetler; yüklemelerin yolu kullanıcının seçtiği kaynaktır, sınırlanmaz.
    /// Klasörü olmayan eski kayıtlar burada denetlenmez (uygulama onları `AppModel.confineReportedPath` ile sınırlar).
    public func keepsLocalPath(_ path: String) -> Bool {
        guard id.engine != .transmission, direction == .download, let directory, !directory.isEmpty else { return true }
        return ReportedPath.isInside(path, folder: directory)
    }

    /// Disk beklenirken motorun bildirdiği (duraklatılmış, durdurulmuş ya da disk hatalı) aktarım: durum, not ve hata
    /// değişmez, yalnızca ad, boyut ve etiketler işlenir. Hatalı aria2 indirmesinin tamamlanan baytı 0 görünür (doğrulandı:
    /// disk zorla çıkarılınca `completedLength` "0"): kayıttaki ilerleme korunur.
    public mutating func updateWhileWaiting(from transfer: Transfer) {
        name = transfer.name
        if let total = transfer.totalBytes { totalBytes = total }
        if transfer.status != .failed { completedBytes = transfer.completedBytes }
        if id.engine == .transmission { labels = TransferLabels.normalized(transfer.labels) }
        if transfer.source != nil, source == nil { source = transfer.source }
    }

    /// Motordan gelen güncel durumu kayda işler.
    public mutating func update(from transfer: Transfer) {
        // Disk beklenirken kullanıcı duraklattı (madde 67): motorun disk hatası (Transmission'ın "No data found!" yerel
        // hatası) aktarımı "hatalı" yapmaz; motor başka bir durum bildirince not kalkar.
        if diskWait != nil || (note == .pausedWhileWaitingForDisk && status == .paused
                                   && (transfer.status == .failed || transfer.status == .paused)) {
            updateWhileWaiting(from: transfer)
            return
        }
        name = transfer.name
        if transfer.status != .completed || status != .completed { status = transfer.status }
        // Ad denetimi bekleyen torrent motorda hazırlık klasöründedir: kayıt hedef klasörü tutar.
        // Madde 520: kaydın klasörü (`directory`) uygulamanındır: eklerken seçilen ya da uygulamanın taşıdığı klasör. Motorun
        // bildirdiği klasör (aria2 `dir`, Transmission `downloadDir`) kayda yazılmaz: kum havuzunun yazma izni kayıttan doğar
        // ve ele geçirilmiş bir motor böylece kendi kum havuzunu genişletirdi. Gösterilen klasör motorunkidir (canlı aktarım).
        if nameCheck == nil {
            if let path = transfer.localPath?.path, keepsLocalPath(path) {
                // Bitişte kaydedilen inode o yoldaki öğenindir (madde 480).
                if path != localPath { topItemInode = nil }
                localPath = path
            } else if transfer.id.engine == .transmission, transfer.directory != nil, localPath != nil,
                      !TransmissionMapper.staysInsideFolder(transfer.name) {
                // Eski bir sürümün yazdığı, klasörün dışını gösteren yol kayıtta kalmaz (bitiş işleri kayda da bakar).
                localPath = nil
                topItemInode = nil
            } else if let current = localPath, !keepsLocalPath(current) {
                // Madde 520 (e): aria2'nin klasörün dışını gösteren yolu (eski bir sürümün yazdığı) da kayıtta kalmaz.
                localPath = nil
                topItemInode = nil
            }
        }
        if let total = transfer.totalBytes { totalBytes = total }
        completedBytes = transfer.completedBytes
        // Torrentlerin etiketlerini Transmission saklar; öbür motorlar etiket bildirmez (kayıttakiler kalır).
        if id.engine == .transmission { labels = TransferLabels.normalized(transfer.labels) }
        if transfer.source != nil, source == nil { source = transfer.source }
        errorMessage = transfer.status == .failed ? transfer.errorMessage : nil
        // Eksik veri görülen (ya da eşlerden veri alan) indirme bitince karantinaya alınır. Doğrulama (checking) eksik veri
        // göstermez: diskte tam olan, yeni eklenmiş bir torrent önce doğrulanır ve hemen bakılırsa bu sırada görülür
        // (reflexion 39); eşlerden gelen her bayt (`receivedBytes`) ise indirmedir, iki yenileme arasında biten indirme de.
        // Ad denetimi bekleyen torrent henüz hedefte değildir (hazırlık klasöründe, verisi orada denetlenmedi): hedefteki
        // veriyi "indirilmiş" saymaz (reflexion 46).
        if nameCheck == nil, (!transfer.status.isDone && transfer.status != .checking) || transfer.receivedBytes > 0 { sawIncomplete = true }
        // Motorun bilmediği notlar korunur: duraklatılınca baştan aktarılacak dosya (duraklatılmışken) ve klasör izni bekleyen
        // aktarım (uygulama izni verip aktarımı başlatana kadar; durdurulmuş bir torrent "bitmiş" de görünebilir).
        if note == .waitingForFolderAccess { return }
        // Sunucusunu bekleyen indirme (madde 532) duraklatılmış kaldıkça; sürdürülünce not kendiliğinden kalkar.
        if note == .waitingForServer, transfer.status == .paused { return }
        // Yer bildiren birimde yine "yer yok" (madde 137): not, aktarım hatalı kaldıkça kalır.
        if note == .noSpaceDespiteFreeSpace, transfer.status == .failed, transfer.noteKey == nil { return }
        // macOS klasöre yazdırmadı (madde 447): not da aktarım hatalı kaldıkça kalır.
        // Hata 18'de (madde 474) motorun notu "klasör oluşturulamadı", hata 16'da (madde 485) "klasöre yazılamıyor"dur;
        // uygulamanın kararı kalır.
        if note == .blockedByMacOS, transfer.status == .failed, transfer.noteKey == nil || transfer.noteKey?.isAria2FolderFailure == true {
            return
        }
        if transfer.status != .paused || note != .restartsCurrentFile { note = transfer.noteKey }
    }
}

/// Kayıtların JSON dosyası. Bozuk bir dosya sessizce silinmez: yanına ".corrupt-<zaman>" adıyla taşınır.
public struct TransferRecordStore: Sendable {
    public let url: URL
    public static let currentVersion = 1

    struct Envelope: Codable {
        var version: Int
        var records: [TransferRecord]
    }

    public init(url: URL) { self.url = url }

    public enum LoadResult: Equatable, Sendable {
        case loaded([TransferRecord])
        /// Dosya okunamadı; kenara alındı (yeni yol).
        case setAside(URL)
    }

    public func load() -> LoadResult {
        // Dosya yoksa kayıt yoktur. Var ama okunamıyorsa (izin, disk hatası) ya da boşsa "kayıt yok" sayılmaz: ilk kayıt
        // onun üzerine yazardı; çözülemeyen dosya gibi kenara alınır.
        guard FileManager.default.fileExists(atPath: url.path) else { return .loaded([]) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url), let envelope = try? decoder.decode(Envelope.self, from: data) {
            var seen = Set<TransferID>()
            return .loaded(envelope.records.filter { seen.insert($0.id).inserted })
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var aside = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).corrupt-\(stamp)")
        // Aynı saniyede ikinci kez: ad alınmışsa taşıma reddedilir ve dosya yerinde kalıp üzerine yazılırdı.
        if FileManager.default.fileExists(atPath: aside.path) {
            aside = aside.deletingLastPathComponent().appendingPathComponent("\(aside.lastPathComponent)-\(UUID().uuidString.prefix(8))")
        }
        try? FileManager.default.moveItem(at: url, to: aside)
        return .setAside(aside)
    }

    public func save(_ records: [TransferRecord]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Envelope(version: Self.currentVersion, records: records))
        try PrivateFiles.directory(url.deletingLastPathComponent())
        try PrivateFiles.write(data, to: url)
    }
}
