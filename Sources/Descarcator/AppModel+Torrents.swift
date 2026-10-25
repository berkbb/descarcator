// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Ayrıntılar'ın sekmeleri. Dosyalar çok dosyalı her aktarımda vardır; eşler, izleyiciler ve ayarlar yalnızca torrentlerde
/// (`TransferDetailView.tabs`).
enum InspectorTab: String, CaseIterable, Identifiable, Codable, Sendable {
    case info
    case files
    case peers
    case trackers
    /// Torrentin kendi ayarları (madde 13).
    case options

    var id: String { rawValue }

    var titleKey: LKey {
        switch self {
        case .info: .inspectorTabInfo
        case .files: .inspectorTabFiles
        case .peers: .inspectorTabPeers
        case .trackers: .inspectorTabTrackers
        case .options: .inspectorTabOptions
        }
    }

    var systemImage: String {
        switch self {
        case .info: "info.circle"
        case .files: "doc.on.doc"
        case .peers: "person.2"
        case .trackers: "antenna.radiowaves.left.and.right"
        case .options: "slider.horizontal.3"
        }
    }
}

// MARK: - Torrent ayrıntıları ve dosya seçimi (madde 4)

extension AppModel {
    /// Seçili torrentin ayrıntılarını okur (dosyalar, seçimler, öncelikler, eşler, izleyiciler).
    func refreshTorrentDetail(_ id: TransferID, client: TransmissionClient) async {
        guard let torrent = try? await client.torrents(fields: TransmissionClient.detailFields, hashes: [id.native]).first else { return }
        let detail = TransmissionMapper.detail(from: torrent)
        // Beklerken seçim değişmiş olabilir; yalnızca hâlâ seçili olanın ayrıntısı tutulur.
        guard selection == [id] else { return }
        if torrentDetails[id] != detail { torrentDetails = [id: detail] }
        if detailFiles[id] != detail.files { detailFiles = [id: detail.files] }
    }

    /// Torrentin dosyalarını seçer ya da seçimini kaldırır (indirme sürerken de). Son seçili dosyanın seçimi
    /// kaldırılamaz: hiçbir dosyası istenmeyen torrent indirmeyi bitirmiş sayılırdı.
    func setFiles(_ indices: [Int], wanted: Bool, of id: TransferID) {
        guard id.engine == .transmission, var detail = torrentDetails[id] else { return }
        let valid = indices.filter { detail.files.indices.contains($0) && detail.files[$0].isWanted != wanted }
        guard !valid.isEmpty else { return }
        if !wanted, !detail.files.indices.contains(where: { detail.files[$0].isWanted && !valid.contains($0) }) { return }
        for index in valid { detail.files[index].isWanted = wanted }
        torrentDetails[id] = detail
        detailFiles[id] = detail.files
        Task {
            do {
                guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
                try await client.setFiles(id.native, indices: valid, wanted: wanted)
                await refreshTorrentDetail(id, client: client)
            } catch {
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            }
        }
    }

    /// Dosyaların indirme önceliği.
    func setPriority(_ priority: TorrentPriority, of indices: [Int], in id: TransferID) {
        guard id.engine == .transmission, var detail = torrentDetails[id] else { return }
        let valid = indices.filter { detail.files.indices.contains($0) && detail.files[$0].priority != priority }
        guard !valid.isEmpty else { return }
        for index in valid { detail.files[index].priority = priority }
        torrentDetails[id] = detail
        detailFiles[id] = detail.files
        Task {
            do {
                guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
                try await client.setPriority(id.native, indices: valid, priority: priority)
                await refreshTorrentDetail(id, client: client)
            } catch {
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            }
        }
    }

    /// Torrentin kendi ayarlarını değiştirir (`torrent-set`); ayarlar hemen gösterilir, sonra daemon'dan yeniden okunur.
    func setTorrentOptions(_ options: TorrentOptions, for id: TransferID) {
        guard id.engine == .transmission, var detail = torrentDetails[id] else { return }
        let value = options.clamped
        guard detail.options != value else { return }
        detail.options = value
        torrentDetails[id] = detail
        Task {
            do {
                guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
                try await client.setOptions(id.native, value)
                await refreshTorrentDetail(id, client: client)
            } catch {
                showToast(settings.engineError(error), systemImage: "exclamationmark.triangle")
            }
        }
    }

    /// Ekran dışı çizim ve düzen testleri: torrent ayrıntıları motorsuz verilir.
    func torrentDetailForPreview(_ id: TransferID, _ detail: TorrentDetail) {
        torrentDetails = [id: detail]
        detailFiles = [id: detail.files]
    }
}
