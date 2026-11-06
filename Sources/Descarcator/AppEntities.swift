// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import DescarcatorCore
import Foundation

// Kestirmeler'de seçilebilen tek bir aktarım, eşitleme çifti ya da sunucu bağlantısı (madde 98; Copiator'ın `JobEntity`'si
// gibi). Varlıklar yalnızca ad taşır: bağlantının türü, sunucusu, kullanıcı adı, parolası ya da yapılandırması hiçbir zaman;
// her ad `ShortcutInput.entityName`'den geçer (adresle adlandırılmış bir aktarımın adresi kimlik bilgisi ve sorgu olmadan
// kısaltılır). Sorgular uygulamanın kendi modelini okur (`ShortcutActions.model()`; testlerde testin modeli) ve uygulama
// kestirme için yeni açıldıysa açılışı bekler. Başlıklar `Localizable.strings` anahtarlarıdır (`AppIntents.swift`'teki gibi).

/// Aktarım listesindeki bir aktarım: adı, durumu ve motoru; kimliği `TransferID`'nin metnidir.
nonisolated struct TransferEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "intentTransferParameter")
    static let defaultQuery = TransferEntityQuery()

    /// `TransferID.description`: `aria2:<gid>`, `transmission:<hash>`, `rclone:<uuid>`.
    let id: String
    let name: String
    /// Durumun uygulamanın dilindeki adı.
    let status: String
    /// Motorun adı (aria2, Transmission, rclone).
    let engine: String

    @MainActor init(_ transfer: Transfer, settings: AppSettings) {
        id = transfer.id.description
        name = ShortcutInput.entityName(transfer.name)
        status = settings.status(transfer.status)
        engine = transfer.id.engine.displayName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(status) · \(engine)")
    }
}

nonisolated struct TransferEntityQuery: EntityQuery {
    func entities(for identifiers: [TransferEntity.ID]) async throws -> [TransferEntity] {
        try await ShortcutActions.transferEntities(identifiers)
    }

    func suggestedEntities() async throws -> [TransferEntity] {
        try await ShortcutActions.transferEntities(nil)
    }
}

/// Bir eşitleme çifti: yerel klasörünün adı ve listedeki çalışma adı ("klasör → bağlantı:yol").
nonisolated struct SyncPairEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "intentSyncPairParameter")
    static let defaultQuery = SyncPairEntityQuery()

    let id: UUID
    let name: String
    let summary: String

    @MainActor init(_ pair: SyncPair, model: AppModel) {
        id = pair.id
        name = Self.name(of: pair)
        summary = ShortcutInput.entityName(model.syncRunName(pair))
    }

    /// Siri'nin söylediği ve seçicinin gösterdiği ad: yerel klasörün adı.
    static func name(of pair: SyncPair) -> String { ShortcutInput.entityName(pair.localURL.lastPathComponent) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(summary)")
    }
}

nonisolated struct SyncPairEntityQuery: EntityQuery {
    func entities(for identifiers: [SyncPairEntity.ID]) async throws -> [SyncPairEntity] {
        try await ShortcutActions.syncPairEntities(identifiers)
    }

    func suggestedEntities() async throws -> [SyncPairEntity] {
        try await ShortcutActions.syncPairEntities(nil)
    }
}

/// Bir sunucu bağlantısı: yalnızca rclone yapılandırmasındaki bölümün adı.
nonisolated struct ConnectionEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "intentConnectionParameter")
    static let defaultQuery = ConnectionEntityQuery()

    /// Bölümün adı (bağlantının kimliği; adres ya da kimlik bilgisi değildir).
    let id: String
    let name: String

    init(_ remote: RemoteConnection) {
        id = remote.name
        name = ShortcutInput.entityName(remote.name)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct ConnectionEntityQuery: EntityQuery {
    func entities(for identifiers: [ConnectionEntity.ID]) async throws -> [ConnectionEntity] {
        try await ShortcutActions.connectionEntities(identifiers)
    }

    func suggestedEntities() async throws -> [ConnectionEntity] {
        try await ShortcutActions.connectionEntities(nil)
    }
}

/// Alternatif hız sınırlarının açık ya da kapalı hâli ("Alternatif Hızı Ayarla" eyleminin seçeneği ve Siri cümlesinin
/// parametresi).
nonisolated enum AlternativeSpeedMode: String, AppEnum {
    case on, off

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "intentAltSpeedParameter")
    static let caseDisplayRepresentations: [AlternativeSpeedMode: DisplayRepresentation] = [
        .on: "intentAltSpeedOn",
        .off: "intentAltSpeedOff",
    ]
}
