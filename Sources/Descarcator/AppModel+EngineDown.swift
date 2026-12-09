// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation

// MARK: - Çalışmayan motor (madde 524, 525)

/// Motor çökünce ya da başlayamayınca (`EngineState.failed`) aria2 ve Transmission kayıtlarının son durumu artık doğru
/// değildir: satırlar veri taşıyor görünmez (madde 525). Bu arada kaldırılan ya da durdurulan aktarımı motor kendi
/// oturumundan yeniden yükleyip listede satırı olmadan yürütürdü: bırakma saklanır ve motor her başlayınca yinelenir
/// (madde 524). Başlamakta olan (açılış, Yeniden Başlat) motor ve bir yenilemede geç yanıt veren çalışan motor buna girmez.
extension AppModel {
    static let pendingEngineRemovalsFile = "pending-engine-removals.json"

    /// Madde 525: motoru `failed` olan aria2 ya da Transmission kaydı veri taşıyor ya da gönderiyor görünüyorsa duraklatılmış
    /// ve "motoru çalışmıyor" notuyla gösterilir (rclone'un yarıda kalan satırları gibi): uyku engeli, 1 sn'lik yenileme,
    /// ve veri taşıma süresi onu iş saymaz. "Bitince" eylemleri (uyut, kapat, çık) onu bitmemiş iş sayar
    /// (`whenDoneActivities`): çöken motor yüzünden Mac kapatılmaz. Kayıt değişmez: motor yeniden başlayınca birleştirme
    /// kendi durumunu yazar.
    func shownWithoutEngine(_ record: TransferRecord) -> Transfer {
        var transfer = record.transfer
        guard record.id.engine != .rclone, case .failed = engineStates[record.id.engine],
              record.status.isActive || record.status == .seeding else { return transfer }
        transfer.status = .paused
        transfer.noteKey = .engineNotRunning
        transfer.downloadSpeed = 0
        transfer.uploadSpeed = 0
        transfer.etaSeconds = nil
        return transfer
    }

    /// Aktarımı motorundan bırakır (Transmission'a her zaman `delete-local-data: false`; verilere dokunulmaz).
    /// - Returns: Motor onayladı; false: motor çalışmıyor ya da çağrı başarısız.
    func removeFromEngine(_ id: TransferID) async -> Bool {
        if let engineRemoval { return (try? await engineRemoval(id)) != nil }
        switch id.engine {
        case .aria2: return (try? await aria2.client?.remove(id.native)) != nil
        case .transmission: return (try? await transmission.client?.remove([id.native])) != nil
        case .rclone: return true
        }
    }

    /// Madde 524: motor bırakmayı onaylamadı; motor bir sonraki başlayışında yinelenir.
    func notePendingEngineRemoval(_ id: TransferID) {
        guard pendingEngineRemovals.insert(id).inserted else { return }
        savePendingEngineRemovals()
    }

    /// Madde 524: motor başladıktan sonra, çalışıyor gösterilmeden önce bekleyen bırakmalar yinelenir; onaylananlar çıkar.
    /// Her biri bırakılmadan hemen önce yeniden bakılır: o arada yeniden eklenen aktarım (`insertRecord`) kaldırılmaz.
    func replayPendingEngineRemovals(_ kind: EngineKind) async {
        let pending = pendingEngineRemovals.filter { $0.engine == kind }.sorted()
        guard !pending.isEmpty else { return }
        var confirmed = 0
        for id in pending where pendingEngineRemovals.contains(id) {
            guard await removeFromEngine(id) else { continue }
            pendingEngineRemovals.remove(id)
            confirmed += 1
        }
        savePendingEngineRemovals()
        appLog.info(.engine, "\(kind.rawValue): \(confirmed) of \(pending.count) removal(s) requested while it was not running confirmed")
    }

    /// Açılışta (motorlar başlamadan). Okunamayan dosya yok sayılır (bırakmalar eskisi gibi yalnızca bu oturumdadır).
    func loadPendingEngineRemovals() {
        let url = supportDirectory.appendingPathComponent(Self.pendingEngineRemovalsFile)
        guard let data = FileManager.default.contents(atPath: url.path) else { return }
        guard let list = try? JSONDecoder().decode([String].self, from: data) else {
            appLog.warning(.app, "The removals waiting for an engine could not be read; they are ignored")
            return
        }
        // Bilinmeyen biçimdeki öğeler atlanır.
        pendingEngineRemovals = Set(list.compactMap(TransferID.init(string:)))
        // Motor bırakmayı onaylayana dek bildirirse yenileme kaldırılan aktarımı listeye geri getirmez.
        removedTransfers.formUnion(pendingEngineRemovals)
    }

    /// 0600, atomik. Bekleyen yoksa ve dosya hiç yazılmadıysa dosya oluşturulmaz.
    func savePendingEngineRemovals() {
        let url = supportDirectory.appendingPathComponent(Self.pendingEngineRemovalsFile)
        if pendingEngineRemovals.isEmpty, !FileManager.default.fileExists(atPath: url.path) { return }
        do {
            try PrivateFiles.directory(supportDirectory)
            try PrivateFiles.write(JSONEncoder().encode(pendingEngineRemovals.sorted().map(\.description)), to: url)
        } catch {
            appLog.warning(.app, "The removals waiting for an engine could not be saved (error \((error as NSError).code))")
        }
    }
}
