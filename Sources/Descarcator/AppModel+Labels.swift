// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

/// Yeni etiket penceresi: adı yazılan etiket bu aktarımlara eklenir (boşsa yalnızca grup olarak oluşturulur).
struct LabelPrompt: Identifiable, Equatable {
    let id = UUID()
    var ids: Set<TransferID>
}

// MARK: - Etiketler ve gruplar (madde 21)

/// Torrentlerin etiketleri Transmission'dadır (`torrent-set` `labels`; daemon kalıcı olarak saklar ve `torrent-get` ile
/// bildirir), aria2 ve rclone aktarımlarınınki `TransferRecord.labels`'da. Kenar çubuğu kullanılan etiketleri ve tanımlı
/// grupları gösterir; bir grup etiketle eklenen aktarımlara kendi indirme klasörünü verir.
extension AppModel {
    /// Kenar çubuğunda gösterilen etiketler: aktarımların etiketleri ve tanımlı gruplar (doğal sırayla).
    var allLabels: [String] {
        TransferLabels.sorted(transfers.flatMap(\.labels) + settings.labelGroups.map(\.name))
    }

    func count(forLabel label: String) -> Int { transfers.lazy.filter { $0.labels.contains(label) }.count }

    /// Kenar çubuğunda seçili etiket (eklemeler onu alır).
    var currentSidebarLabel: String? { if case .label(let label) = sidebarSelection { label } else { nil } }

    /// Ekleme penceresinde etiket seçildi: grubun klasörü varsa hedef o olur (yoksa hedef değişmez).
    func choosePendingLabel(_ label: String?) {
        updateCurrentPendingTorrent { item in
            item.label = label
            if let folder = downloadFolder(forLabel: label) {
                // Etiketin klasörü indirme klasörü kurallarından önce gelir (madde 71).
                item.destination = folder
                item.automaticFolder = nil
            }
        }
    }

    func labelGroup(_ label: String) -> LabelGroup? { settings.labelGroups.first { $0.name == label } }

    /// Etiketle eklenen aktarımın klasörü (grubun klasörü; yoksa nil, çağıran varsayılanı kullanır).
    func downloadFolder(forLabel label: String?) -> URL? {
        label.flatMap(labelGroup)?.folderURL
    }

    /// Etiketi aktarımlara ekler ya da onlardan kaldırır. Torrentlerde Transmission'a yazılır; öbürlerinde kayda.
    func setLabel(_ label: String, applied: Bool, on ids: Set<TransferID>) {
        guard TransferLabels.isValid(label) else { return }
        let changes = transfers.filter { ids.contains($0.id) }.compactMap { transfer -> (TransferID, [String])? in
            let labels = TransferLabels.setting(label, applied, in: transfer.labels)
            return labels == transfer.labels ? nil : (transfer.id, labels)
        }
        guard !changes.isEmpty else { return }
        Task { await applyLabels(changes) }
    }

    /// Etiketleri yazar ve listeyi hemen günceller. - Returns: Bütün değişiklikler yazıldı.
    @discardableResult
    func applyLabels(_ changes: [(TransferID, [String])]) async -> Bool {
        var failure: Error?
        var written: [(TransferID, [String])] = []
        for (id, labels) in changes {
            if id.engine == .transmission {
                do {
                    guard let client = await transmission.client else { throw EngineError.notFound(.transmission) }
                    try await client.setLabels(id.native, labels)
                } catch {
                    failure = error
                    continue
                }
            }
            written.append((id, labels))
        }
        var shown = Dictionary(uniqueKeysWithValues: transfers.map { ($0.id, $0) })
        for (id, labels) in written {
            records[id]?.labels = labels
            shown[id]?.labels = labels
        }
        recordsDirty = true
        rebuildTransfers(live: shown)
        saveRecords(force: true)
        if let failure { alert = AlertItem(title: settings.t(.errorTitle), message: settings.engineError(failure)) }
        return failure == nil
    }

    /// Etiketi bütün aktarımlardan ve gruplardan kaldırır (aktarımlara ve verilerine başka hiçbir şey olmaz).
    func removeLabelEverywhere(_ label: String) async {
        let changes = transfers.filter { $0.labels.contains(label) }.map { ($0.id, $0.labels.filter { $0 != label }) }
        settings.labelGroups.removeAll { $0.name == label }
        if sidebarSelection == .label(label) { sidebarSelection = .filter(.all) }
        if !changes.isEmpty { await applyLabels(changes) }
    }

    func requestRemoveLabel(_ label: String) {
        alert = AlertItem(title: settings.t(.labelRemoveTitle, OpenSafety.visibleName(label)),
                          message: settings.t(.labelRemoveMessage, count(forLabel: label)),
                          actionTitle: settings.t(.labelRemoveButton), action: { [weak self] in
                              Task { await self?.removeLabelEverywhere(label) }
                          })
    }

    /// Grubu ekler (zaten varsa dokunmaz). - Returns: Saklanan ad; geçersizse nil.
    @discardableResult
    func addLabelGroup(_ name: String) -> String? {
        guard case .success(let label) = TransferLabels.validate(name) else { return nil }
        if labelGroup(label) == nil { settings.labelGroups.append(LabelGroup(name: label)) }
        return label
    }

    /// Grubun indirme klasörü (nil: varsayılan klasör). Grup yoksa oluşturulur.
    func setDownloadFolder(_ folder: URL?, forLabel label: String) {
        guard let name = addLabelGroup(label) else { return }
        if let index = settings.labelGroups.firstIndex(where: { $0.name == name }) {
            settings.labelGroups[index].downloadFolder = folder?.standardizedFileURL.path
        }
    }

    /// Yeni etiket penceresinden: grup oluşturulur ve aktarımlara eklenir.
    func createLabel(_ name: String, for ids: Set<TransferID>) {
        guard let label = addLabelGroup(name) else { return }
        setLabel(label, applied: true, on: ids)
    }
}
