// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 98 modelde, motor olmadan: tek bir aktarımı, eşitleme çiftini ya da bağlantıyı seçen Kestirmeler eylemleri arayüzün
/// model işlevlerinden geçer (`pauseTransfers`, `resumeTransfers`, `syncNow`, `setAlternativeSpeed`) ve varlık sorguları
/// yalnızca ad döndürür. Testler eylemlerin `perform()`'unun çağırdığı `ShortcutActions` işlevlerine modeli kendisi verir:
/// paylaşılan `modelOverride` başka takımlarla yarışmaz. Aktarım sahte bir rclone kaydıdır, çiftin diski takılı olmayan sahte
/// bir `/Volumes` yoludur (`FakeDiskProbe`); gerçek bir motora, sunucuya ya da birime dokunulmaz, ayarlar `TestDefaults`'tadır.
@Suite @MainActor struct EntityShortcutsModelTests {
    @MainActor struct Setup {
        let model: AppModel
        let settings: AppSettings
        let support: URL
        let store: TestDefaults

        init() throws {
            store = try TestDefaults("DescarcatorEntityShortcuts")
            support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
            settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
            settings.language = .en
            model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
            model.activateApp = {}
            model.diskProbe = FakeDiskProbe()
            model.refreshDiskMounts()
            model.markLaunchedForPreview()
            model.engineStates[.rclone] = .running(version: "v1.75.2")
        }

        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
    }

    static func failure(_ body: () async throws -> String) async -> String? {
        do {
            _ = try await body()
            return nil
        } catch let failure as ShortcutActions.Failure {
            return failure.message
        } catch {
            return "\(error)"
        }
    }

    static func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Aktarımı Sürdür ve Duraklat listedeki düğmelerin yolunu izler (kayıt sıraya
    /// girer, sonra duraklar); durumu uymayan aktarım değişmez, listede olmayan bir kimlik söylenir. Alternatif hız anahtarı
    /// ayarı açar ve kapatır.
    @Test func pauseResumeAndAlternativeSpeedGoThroughTheModel() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let id = TransferID(engine: .rclone, native: UUID().uuidString)
        model.insertRecord(TransferRecord(id: id, name: "rapor.pdf", status: .paused, source: "sftp-ev:rapor.pdf", directory: setup.support.path))
        await model.refresh()
        try #require(model.transfer(id)?.status == .paused)

        let entity = try #require(await ShortcutActions.transferEntities([id.description], model: model).first)
        #expect(entity.name == "rapor.pdf" && entity.engine == "rclone" && entity.status == settings.status(.paused))
        #expect(try await ShortcutActions.resumeTransfer(entity.id, model: model) == settings.t(.intentTransferResumed, "rapor.pdf"))
        #expect(model.records[id]?.status == .queued, "resumed through resumeTransfers")
        #expect(try await ShortcutActions.resumeTransfer(id.description, model: model) == settings.t(.intentTransferCannotResume, "rapor.pdf"))

        #expect(try await ShortcutActions.pauseTransfer(id.description, model: model) == settings.t(.intentTransferPaused, "rapor.pdf"))
        #expect(model.records[id]?.status == .paused && model.transfer(id)?.status == .paused)
        #expect(try await ShortcutActions.pauseTransfer(id.description, model: model) == settings.t(.intentTransferCannotPause, "rapor.pdf"))
        let gone = TransferID(engine: .aria2, native: "0123456789abcdef").description
        #expect(await Self.failure { try await ShortcutActions.pauseTransfer(gone, model: model) } == settings.t(.intentErrorTransferGone))

        #expect(!settings.altSpeedEnabled)
        #expect(try await ShortcutActions.setAlternativeSpeed(true, model: model) == settings.t(.intentAltSpeedOnDone))
        #expect(settings.altSpeedEnabled)
        #expect(try await ShortcutActions.setAlternativeSpeed(false, model: model) == settings.t(.intentAltSpeedOffDone))
        #expect(!settings.altSpeedEnabled)
    }

    /// Şimdi Eşitle: hazır çift `syncNow` → `enqueueSyncRun` ile sıraya girer (diski takılı değil: kayıt diski bekler), süren
    /// çift ikinci kez başlamaz, karşılaştırılmamış çiftte karşılaştırma sayfası açılır; silinen çift söylenir. Bağlantı
    /// eylemleri bilinmeyen ve bağlı olmayan bağlantıyı söyler, hiçbir şey bağlamaz.
    @Test func syncNowQueuesThroughTheSamePathAndConnectionsAreChecked() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let settings = setup.settings
        let disk = "/Volumes/DescFakeEntity-\(UUID().uuidString.prefix(6))"
        let ready = SyncPair(localPath: disk + "/Foto", remote: "sftp-ev", remotePath: "yedek", mode: .upload, hasBaseline: true, confirmed: true)
        let unready = SyncPair(localPath: setup.support.appendingPathComponent("Yeni").path, remote: "sftp-ev", remotePath: "yeni", mode: .upload)
        model.syncPairs = [ready, unready]

        let entity = try #require(await ShortcutActions.syncPairEntities([ready.id], model: model).first)
        #expect(try await ShortcutActions.syncNow(entity.id, model: model) == settings.t(.intentSyncQueued, "Foto"))
        #expect(await Self.waitUntil { model.activeSyncRun(ready.id) != nil })
        let run = try #require(model.activeSyncRun(ready.id))
        #expect(model.records[run]?.name == model.syncRunName(ready) && model.records[run]?.status == .waitingForDisk)
        #expect(try await ShortcutActions.syncNow(ready.id, model: model) == settings.t(.syncErrorRunning))
        #expect(model.records.count == 1, "never a second run")

        #expect(try await ShortcutActions.syncNow(unready.id, model: model) == settings.t(.intentSyncCompare, "Yeni"))
        #expect(model.syncPairRequest?.draft.id == unready.id)
        #expect(await Self.failure { try await ShortcutActions.syncNow(UUID(), model: model) } == settings.t(.toastNoticeSyncPairGone))

        model.remotesForPreview([RemoteConnection(name: "sftp-ev", type: "sftp")])
        #expect(await Self.failure { try await ShortcutActions.mount("yok", model: model) } == settings.t(.intentErrorConnectionGone))
        #expect(await Self.failure { try await ShortcutActions.unmount("sftp-ev", model: model) } == settings.t(.intentErrorNotMounted, "sftp-ev"))
        #expect(model.volumes.isEmpty)
    }

    /// Varlık sorguları ad, durum ve motor döndürür: adresle adlandırılmış aktarımın kullanıcı adı, parolası ve sorgusu, bağlantının
    /// türü hiçbir alanda yoktur; `entities(for:)` yalnızca istenenleri döndürür.
    @Test func entityQueriesReturnNamesWithoutSecrets() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let model = setup.model
        let link = TransferID(engine: .rclone, native: UUID().uuidString)
        let plain = TransferID(engine: .rclone, native: UUID().uuidString)
        model.insertRecord(TransferRecord(id: link, name: "https://kullanici:gizli-parola@example.com/dosya.iso?token=gizli-belirtec",
                                          status: .paused, directory: setup.support.path))
        model.insertRecord(TransferRecord(id: plain, name: "notlar.txt", status: .paused, directory: setup.support.path))
        await model.refresh()
        model.remotesForPreview([RemoteConnection(name: "sftp-ev", type: "sftp"), RemoteConnection(name: "s3-yedek", type: "s3")])
        model.syncPairs = [SyncPair(localPath: setup.support.appendingPathComponent("Belgeler").path, remote: "sftp-ev", remotePath: "belgeler",
                                    mode: .twoWay, hasBaseline: true, confirmed: true)]

        let transfers = await ShortcutActions.transferEntities(nil, model: model)
        #expect(Set(transfers.map(\.name)) == ["dosya.iso", "notlar.txt"])
        let fields = transfers.flatMap { [$0.id, $0.name, $0.status, $0.engine] }
        #expect(!fields.contains { $0.contains("gizli") || $0.contains("kullanici") || $0.contains("token") })
        #expect(await ShortcutActions.transferEntities([plain.description], model: model).map(\.name) == ["notlar.txt"])

        let connections = await ShortcutActions.connectionEntities(nil, model: model)
        #expect(connections.map(\.name) == ["sftp-ev", "s3-yedek"] && connections.map(\.id) == ["sftp-ev", "s3-yedek"])
        #expect(await ShortcutActions.connectionEntities(["s3-yedek"], model: model).map(\.name) == ["s3-yedek"])

        let pairs = await ShortcutActions.syncPairEntities(nil, model: model)
        #expect(pairs.map(\.name) == ["Belgeler"])
        #expect(pairs.first?.summary == model.syncRunName(model.syncPairs[0]))
    }
}
