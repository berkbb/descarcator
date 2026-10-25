// SPDX-License-Identifier: GPL-3.0-or-later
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

    init(source: Source, destination: URL, startNow: Bool) {
        self.source = source
        self.destination = destination
        self.startNow = startNow
        let count = if case .file(_, _, let info) = source { info.files.count } else { 0 }
        wanted = Array(repeating: true, count: count)
        priorities = Array(repeating: .normal, count: count)
    }

    var files: [TorrentMetainfo.File] { if case .file(_, _, let info) = source { info.files } else { [] } }
    var isMagnet: Bool { if case .magnet = source { true } else { false } }

    /// Gösterilen ad: torrentin adı, magnette `dn` ya da bilgi özeti.
    var displayName: String {
        switch source {
        case .file(let url, _, let info): info.name.isEmpty ? url.deletingPathExtension().lastPathComponent : info.name
        case .magnet(let link, let info): info.name ?? info.infoHash ?? link
        }
    }

    /// En az bir dosya seçili (magnette her zaman).
    var canAdd: Bool { isMagnet || wanted.contains(true) }

    var selectedSize: Int64 { zip(files, wanted).filter(\.1).map(\.0.length).saturatingSum() }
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
/// söyler). Bilgi gelince torrenti durdurmak da düşünüldü: torrentin bütün okumaları aynı hız sınırından geçer (bilgi dahil),
/// "0 KB/sn" onu da durdurur ve iki yenileme arasındaki veri yine inerdi.
extension AppModel {
    /// Açılan .torrent dosyalarını ve magnet bağlantılarını pencerenin sırasına ekler.
    /// - Returns: Okunamayan .torrent dosyaları; doğrudan eklenir (daemon kendisi denetler ve hatasını söyler).
    @discardableResult
    func beginAddTorrents(_ links: [ClassifiedLink]) -> [ClassifiedLink] {
        var items: [PendingTorrent] = []
        var unreadable: [ClassifiedLink] = []
        for link in links {
            switch link.kind {
            case .torrentFile:
                let url = URL(fileURLWithPath: link.text)
                guard let data = try? Self.readSmallFile(url), let info = try? TorrentMetainfo.parse(data) else {
                    unreadable.append(link)
                    continue
                }
                items.append(PendingTorrent(source: .file(url, data, info), destination: settings.downloadDirectory,
                                            startNow: settings.startAddedTorrents))
            case .magnet:
                items.append(PendingTorrent(source: .magnet(link.text, MagnetInfo(link.text)), destination: settings.downloadDirectory,
                                            startNow: settings.startAddedTorrents))
            default:
                unreadable.append(link)
            }
        }
        if !items.isEmpty {
            if addTorrentRequest != nil { addTorrentRequest?.items += items } else { addTorrentRequest = AddTorrentRequest(items: items) }
        }
        return unreadable
    }

    /// Penceredeki ilk torrent (değişiklikler sıraya yazılır).
    var currentPendingTorrent: PendingTorrent? { addTorrentRequest?.items.first }

    func updateCurrentPendingTorrent(_ change: (inout PendingTorrent) -> Void) {
        guard var request = addTorrentRequest, !request.items.isEmpty else { return }
        change(&request.items[0])
        addTorrentRequest = request
    }

    /// İlk torrent eklenmeden sıradan çıkar; sıra boşalınca pencere kapanır.
    func skipCurrentPendingTorrent() {
        guard var request = addTorrentRequest, !request.items.isEmpty else { return }
        request.items.removeFirst()
        addTorrentRequest = request.items.isEmpty ? nil : request
    }

    func cancelAddTorrents() { addTorrentRequest = nil }

    /// İlk torrenti ekler ve sıradan çıkarır (eklenemezse pencerede kalır, hata gösterilir).
    func addCurrentPendingTorrent() async {
        guard let item = currentPendingTorrent, item.canAdd else { return }
        guard await addPendingTorrent(item) else { return }
        if addTorrentRequest?.items.first?.id == item.id { skipCurrentPendingTorrent() }
    }

    /// Torrenti Transmission'a duraklatılmış ekler, dosya seçimini ve önceliklerini yazar, sonra (istenirse ve klasöre
    /// yazılabiliyorsa) başlatır. Klasör kum havuzunun dışındaysa olağan izin akışı işler: motor boşalınca izinle yeniden
    /// başlatılır ve torrent ancak "Hemen başlat" seçiliyse başlar.
    /// - Returns: Eklendi ya da zaten listedeydi.
    @discardableResult
    func addPendingTorrent(_ item: PendingTorrent) async -> Bool {
        let access = await prepareFolderAccess(item.destination, for: .transmission)
        do {
            guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
            let added: TransmissionClient.Added
            switch item.source {
            case .file(_, let data, _): added = try await client.add(metainfo: data, directory: item.destination, paused: true)
            case .magnet(let link, _): added = try await client.add(link: link, directory: item.destination, paused: true)
            }
            if added.isDuplicate {
                showToast(settings.t(.toastDuplicate, 1), systemImage: "doc.on.doc")
                return true
            }
            let id = TransferID(engine: .transmission, native: added.hash)
            var source: String?
            if case .magnet(let link, _) = item.source { source = link }
            insertRecord(TransferRecord(id: id, name: added.name, status: .paused, source: source, directory: item.destination.path,
                                        note: access ? nil : .waitingForFolderAccess,
                                        staysPausedAfterFolderAccess: !access && !item.startNow))
            saveRecords(force: true)
            if case .file(_, _, let info) = item.source, item.wanted.contains(false) || item.priorities.contains(where: { $0 != .normal }) {
                let daemonFiles = try await client.torrents(fields: ["hashString", "files"], hashes: [added.hash]).first
                    .map { TransmissionMapper.detail(from: $0).files.map(\.path) } ?? []
                let choice = TorrentFileChoice.mapped(paths: info.files.map(\.path), wanted: item.wanted, priorities: item.priorities,
                                                      onto: daemonFiles)
                try await client.set([added.hash], TorrentFileChoice.arguments(wanted: choice.wanted, priorities: choice.priorities))
            }
            if item.startNow, access { try await client.start([added.hash]) }
            showToast(settings.t(.toastAdded, 1), systemImage: "arrow.down.circle.fill")
            await refresh()
            return true
        } catch {
            alert = AlertItem(title: settings.t(.errorAddTitle), message: settings.engineError(error))
            await refresh()
            return false
        }
    }
}
