// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

/// Ekleme penceresindeki bir torrent: hedef klasörü, dosya seçimi ve öncelikleri, hemen başlayıp başlamayacağı.
struct PendingTorrent: Identifiable, Equatable {
    enum Source: Equatable {
        /// .torrent dosyası: içeriği ve eklemeden önce okunan bilgisi.
        case file(URL, Data, TorrentMetainfo)
        /// Magnet bağlantısı: dosya listesi eklendikten sonra eşlerden gelir.
        case magnet(String, MagnetInfo)
    }

    let id = UUID()
    var source: Source
    var destination: URL
    var startNow: Bool
    /// .torrent dosyasındaki sırayla (magnet bağlantısında boş).
    var wanted: [Bool]
    var priorities: [TorrentPriority]
    /// Ad klasörde kullanılıyorsa ne yapılacağı (varsayılan: ikisini de tut).
    var nameChoice: TorrentNameChoice = .keepBoth
    /// .torrent dosyasının adını klasörde kullanan öğe (pencere açılınca ve klasör değişince denetlenir; magnette dosya
    /// listesi gelince denetlenir).
    var conflict: TorrentNameConflict?
    /// "İkisini de tut"un vereceği ad.
    var keptBothName: String?
    /// Yarım indirme klasörü (madde 22; ayar kapalıysa nil): torrent orada iner, adı orada da denetlenir.
    var incompleteDirectory: URL?
    /// Torrentin etiketi (madde 21); grubun klasörü varsa seçilince hedef o olur.
    var label: String?
    /// Hedef varsayılan indirme klasörü: indirme klasörü kuralları (madde 71) onun yerine geçebilir (.torrent dosyasında
    /// hemen, magnette dosya listesi gelince). Klasör seçilince ya da etiketin klasörü verilince nil.
    var automaticFolder: URL?
    /// Hedefi seçen kural (.torrent dosyasında; sayfa klasör satırında gösterir).
    var folderRule: DownloadFolderRule?
    /// Hedefteki bir dosyanın en büyük boyutu (madde 82: FAT32'de 4 GiB − 1 bayt); sınır yoksa nil. Hedef değişince yeniden
    /// okunur (`AppModel.updateFileSizeLimit`).
    var fileSizeLimit: Int64?

    init(source: Source, destination: URL, startNow: Bool, incompleteDirectory: URL? = nil, label: String? = nil) {
        self.source = source
        self.destination = destination
        self.startNow = startNow
        self.incompleteDirectory = incompleteDirectory
        self.label = label
        let count = if case .file(_, _, let info) = source { info.files.count } else { 0 }
        wanted = Array(repeating: true, count: count)
        priorities = Array(repeating: .normal, count: count)
        checkNames()
    }

    /// Adları hedef klasörde yeniden denetler. Eklerken Transmission'ın kendi yollarıyla yeniden denetlenir.
    mutating func checkNames() {
        guard case .file(_, _, let info) = source else {
            conflict = nil
            keptBothName = nil
            return
        }
        let paths = info.files.map(\.path)
        // Yarım klasör hedefin kendisi değilse ad orada da kullanılmamalıdır (madde 22).
        let incomplete = incompleteDirectory.flatMap { $0.standardizedFileURL.path == destination.standardizedFileURL.path ? nil : $0 }
        let folders = [destination] + (incomplete.map { [$0] } ?? [])
        conflict = TorrentNames.conflict(paths: paths, in: destination) ?? incomplete.flatMap { TorrentNames.conflict(paths: paths, in: $0) }
        keptBothName = conflict.map { TorrentNames.freeName(for: $0.name, isFile: $0.isFile, in: folders) }
        // Magnetlerde sunulmayan "yerine koy" seçiliyken çakışma kalkarsa seçim varsayılana döner.
        if conflict == nil { nameChoice = .keepBoth }
    }

    /// Penceredeki seçenekler: magnette yerine koyma yoktur (neyin yerine konacağı eklemeden önce bilinmez).
    var nameChoices: [TorrentNameChoice] { isMagnet ? [.keepBoth, .skip, .useExisting] : TorrentNameChoice.allCases }

    var files: [TorrentMetainfo.File] { if case .file(_, _, let info) = source { info.files } else { [] } }
    var isMagnet: Bool { if case .magnet = source { true } else { false } }

    /// Gösterilen ad: torrentin adı, magnette `dn` ya da bilgi özeti.
    var displayName: String {
        switch source {
        case .file(let url, _, let info): info.name.isEmpty ? url.deletingPathExtension().lastPathComponent : info.name
        case .magnet(let link, let info): info.name ?? info.infoHash ?? link
        }
    }

    /// Hedefe sığmayan dosyaların sırası (madde 82; FAT32'de 4 GiB'tan büyükler). Bunlar indirilmez.
    var tooLargeFiles: [Int] {
        guard let fileSizeLimit else { return [] }
        return files.indices.filter { files[$0].length > fileSizeLimit }
    }

    /// İndirilecek dosyalar: seçili olanlardan hedefe sığanlar.
    var effectiveWanted: [Bool] {
        let tooLarge = Set(tooLargeFiles)
        return wanted.indices.map { wanted[$0] && !tooLarge.contains($0) }
    }

    /// En az bir dosya seçili ve hedefe sığıyor (magnette her zaman).
    var canAdd: Bool { isMagnet || effectiveWanted.contains(true) }

    var selectedSize: Int64 { zip(files, effectiveWanted).filter(\.1).map(\.0.length).saturatingSum() }
}

/// Ekleme penceresinin sırası; pencere ilk torrenti gösterir, eklenen ya da atlanan torrent sıradan çıkar.
struct AddTorrentRequest: Identifiable, Equatable {
    let id = UUID()
    var items: [PendingTorrent]
}

// MARK: - Torrent ekleme penceresi (madde 23)

/// Magnet bağlantılarında dosya listesi ancak torrent eklenip eşlerden bilgisi (metadata) geldikten sonra bilinir: pencere
/// yalnızca klasörü ve "Hemen başlat"ı sorar; dosyalar sonra Ayrıntılar › Dosyalar'da seçilir. Transmission duraklatılmış
/// bir magnetin bilgisini almaz, bu yüzden başlatılmayan magnet sürdürülene kadar adsız ve dosyasız kalır (pencere bunu
/// söyler). Bilgi gelince torrent durdurulur ve adları klasörde denetlenir (`AppModel+TorrentNames.swift`): o ana kadar
/// veri yalnızca uygulamanın hazırlık klasörüne iner. Hız sınırıyla bekletmek işe yaramazdı: torrentin bütün okumaları aynı
/// sınırdan geçer (bilgi dahil), "0 KB/sn" onu da durdurur.
extension AppModel {
    /// Açılan .torrent dosyalarını ve magnet bağlantılarını pencerenin sırasına ekler.
    /// - Returns: Okunamayan .torrent dosyaları; doğrudan eklenir (daemon kendisi denetler ve hatasını söyler).
    /// - Parameter usesSidebarLabel: İzleme klasöründen gelenler (madde 19) kenar çubuğunun etiketini almaz.
    /// - Parameter folder: Kestirmenin verdiği klasör (madde 6); verilmezse etiketin ya da varsayılan klasör.
    @discardableResult
    func beginAddTorrents(_ links: [ClassifiedLink], usesSidebarLabel: Bool = true, folder: URL? = nil) -> [ClassifiedLink] {
        var items: [PendingTorrent] = []
        var unreadable: [ClassifiedLink] = []
        // Kenar çubuğunda bir etiket seçiliyse torrentler o etiketi ve grubun klasörünü alır (madde 21).
        let label = usesSidebarLabel ? currentSidebarLabel : nil
        let chosen = folder ?? downloadFolder(forLabel: label)
        let destination = chosen ?? settings.downloadDirectory
        for link in links {
            switch link.kind {
            case .torrentFile:
                let url = URL(fileURLWithPath: link.text)
                guard let data = try? Self.readSmallFile(url), let info = try? TorrentMetainfo.parse(data) else {
                    unreadable.append(link)
                    continue
                }
                items.append(PendingTorrent(source: .file(url, data, info), destination: destination,
                                            startNow: settings.startAddedTorrents, incompleteDirectory: settings.incompleteDirectory,
                                            label: label))
            case .magnet:
                items.append(PendingTorrent(source: .magnet(link.text, MagnetInfo(link.text)), destination: destination,
                                            startNow: settings.startAddedTorrents, incompleteDirectory: settings.incompleteDirectory,
                                            label: label))
            default:
                unreadable.append(link)
            }
        }
        // Klasör seçilmediyse indirme klasörü kuralları (madde 71) .torrent dosyasının dosyalarıyla klasörü seçer.
        if chosen == nil {
            for index in items.indices {
                items[index].automaticFolder = destination
                applyFolderRules(to: &items[index])
                if items[index].destination != destination { items[index].checkNames() }
            }
        }
        for index in items.indices { items[index].fileSizeLimit = fileSizeLimit(for: items[index].destination) }
        if !items.isEmpty {
            if addTorrentRequest != nil { addTorrentRequest?.items += items } else { addTorrentRequest = AddTorrentRequest(items: items) }
        }
        return unreadable
    }

    /// Penceredeki ilk torrent (değişiklikler sıraya yazılır).
    var currentPendingTorrent: PendingTorrent? { addTorrentRequest?.items.first }

    func updateCurrentPendingTorrent(_ change: (inout PendingTorrent) -> Void) {
        guard var request = addTorrentRequest, !request.items.isEmpty else { return }
        let destination = request.items[0].destination
        change(&request.items[0])
        // Hedefi değiştiren her değişiklik (Seç…, etiketin klasörü, kestirme) kullanıcının seçimidir: kurallar bu torrent için
        // kapanır. Yoksa dosya seçimi değişince kural yeniden seçilir (seçili dosyaların çoğunu tutan kural; madde 71).
        if request.items[0].destination != destination { request.items[0].automaticFolder = nil }
        applyFolderRules(to: &request.items[0])
        if request.items[0].destination != destination { request.items[0].checkNames() }
        request.items[0].fileSizeLimit = fileSizeLimit(for: request.items[0].destination)
        addTorrentRequest = request
    }

    /// İlk torrent eklenmeden sıradan çıkar; sıra boşalınca pencere kapanır.
    func skipCurrentPendingTorrent() {
        guard var request = addTorrentRequest, !request.items.isEmpty else { return }
        request.items.removeFirst()
        addTorrentRequest = request.items.isEmpty ? nil : request
    }

    func cancelAddTorrents() { addTorrentRequest = nil }

    /// İlk torrenti ekler ve sıradan çıkarır (eklenemezse pencerede kalır, hata gösterilir). Ad klasörde kullanılıyorsa
    /// seçim uygulanır: "atla" torrenti eklemeden sıradan çıkarır; "yerine koy" yalnızca ikinci onaydan sonra
    /// (`replaceConfirmed`) yapılır.
    func addCurrentPendingTorrent(replaceConfirmed: Bool = false) async {
        guard var item = currentPendingTorrent, item.canAdd else { return }
        item.checkNames()
        if item.conflict != nil, item.nameChoice == .skip {
            skipCurrentPendingTorrent()
            showToast(settings.t(.toastSkipped, 1), systemImage: "forward")
            return
        }
        guard item.nameChoice != .replace || replaceConfirmed else { return }
        guard await addPendingTorrent(item) else { return }
        if addTorrentRequest?.items.first?.id == item.id { skipCurrentPendingTorrent() }
    }

    /// Torrenti Transmission'a hazırlık klasörüyle duraklatılmış ekler, dosya seçimini ve önceliklerini yazar, adları klasörde
    /// denetler (`addTorrentChecked`), sonra hedefe alır ve (istenirse ve klasöre yazılabiliyorsa) başlatır. Klasör kum
    /// havuzunun dışındaysa olağan izin akışı işler: motor boşalınca izinle yeniden başlatılır ve torrent ancak "Hemen
    /// başlat" seçiliyse başlar.
    /// - Returns: Eklendi, zaten listedeydi ya da ad kullanıldığı için atlandı.
    @discardableResult
    func addPendingTorrent(_ item: PendingTorrent) async -> Bool {
        do {
            let source: TorrentAddSource
            var selection: TorrentFileSelection?
            switch item.source {
            case .file(_, let data, let info):
                source = .metainfo(data)
                // FAT32'ye sığmayan dosyalar (madde 82) seçilmemiş eklenir: sayfa bunu eklemeden önce söyler.
                selection = TorrentFileSelection(paths: info.files.map(\.path), wanted: item.effectiveWanted, priorities: item.priorities)
            case .magnet(let link, _):
                source = .magnet(link)
            }
            // Magnetin dosya listesi eklendikten sonra gelir: klasörünü kurallar o zaman seçer (madde 71).
            let followsRules = item.isMagnet && item.automaticFolder != nil && settings.folderRulesEnabled
            switch try await addTorrentChecked(source, to: item.destination, starts: item.startNow, choice: item.nameChoice,
                                               files: selection, labels: item.label.map { [$0] } ?? [], followsFolderRules: followsRules) {
            case .duplicate:
                showToast(settings.t(.toastDuplicate, 1), systemImage: "doc.on.doc")
            case .added(_, .failed):
                await refresh()
                return false
            case .added(_, .skipped):
                showToast(settings.t(.toastSkipped, 1), systemImage: "forward")
            case .added(_, .stoppedTooLarge(let name)):
                // Seçili dosyaların hiçbiri FAT32 diskine sığmıyor (madde 202): torrent notuyla durduruldu.
                announceTooLargeStopped(name)
            case .added(_, .placed(let renamed, let inner, let tooLarge)) where renamed != nil || !inner.isEmpty || !tooLarge.isEmpty:
                if let renamed, !renamed.forDisk {
                    showToast(settings.t(.toastTorrentKeptBoth, OpenSafety.visibleName(renamed.old), OpenSafety.visibleName(renamed.new)),
                              systemImage: "doc.on.doc")
                } else {
                    // Diske uygun adlar (madde 82, 200): üst öğe ve içindeki dosyalar ve klasörler.
                    announceDiskRenamed((renamed.map { [$0] } ?? []) + inner)
                }
                announceTooLargeDeselected(tooLarge)
                trashAddedSource(item)
            case .added:
                showToast(settings.t(.toastAdded, 1), systemImage: "arrow.down.circle.fill")
                trashAddedSource(item)
            }
            await refresh()
            return true
        } catch {
            alert = AlertItem(title: settings.t(.errorAddTitle), message: settings.engineError(error))
            await refresh()
            return false
        }
    }

    /// Eklenen .torrent dosyası istenirse Çöp Sepeti'ne (madde 27; atlanan, yinelenen ve eklenemeyenler kalır).
    private func trashAddedSource(_ item: PendingTorrent) {
        if case .file(let url, let data, _) = item.source { trashAddedTorrentFile(url, added: data) }
    }
}
