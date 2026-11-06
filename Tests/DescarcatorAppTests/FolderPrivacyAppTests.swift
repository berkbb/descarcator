// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 447: macOS'un engellediği indirme klasörü modelde (motor gerekmez: kayıtlar ve motorların durumları sınamada
/// verilir). Ev klasörü sahtedir, POSIX izinleri ve uygulamanın yazma denemesi sınamanın elindedir; Sistem Ayarları açılmaz
/// (`openURL` kaydedilir), gerçek bildirim gönderilmez (`notificationSink`).
@Suite @MainActor struct FolderPrivacyModelTests {
    final class Seams: @unchecked Sendable {
        let lock = NSLock()
        var posix: [String: Bool] = [:]
        var writable: Set<String> = []
        var probed: [String] = []
        var opened: [URL] = []
    }

    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let seams: Seams
        let notifications: NotificationBox
        let home: String
        let cleanUp: () -> Void
    }

    private func makeModel() throws -> Setup {
        let store = try TestDefaults("DescarcatorPrivacy")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.notifyOnFinish = true
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.diskProbe = FakeDiskProbe()
        model.refreshDiskMounts()
        let home = support.appendingPathComponent("home").path
        model.privacyHome = home
        let seams = Seams()
        model.posixAllowsWriting = { path in seams.lock.withLock { seams.posix[path] } }
        model.folderWriteProbe = { url in
            seams.lock.withLock {
                seams.probed.append(url.path)
                return seams.writable.contains(url.path)
            }
        }
        model.openURL = { seams.opened.append($0) }
        let box = NotificationBox()
        model.notificationSink = { box.items.append($0) }
        return Setup(model: model, settings: settings, seams: seams, notifications: box, home: home, cleanUp: {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    private func record(_ engine: EngineKind, _ native: String, folder: String) -> TransferRecord {
        var record = TransferRecord(id: TransferID(engine: engine, native: native), name: "\(native).bin", status: .downloading,
                                    source: engine == .aria2 ? "http://127.0.0.1:9/\(native).bin" : nil, directory: folder,
                                    totalBytes: 1000, completedBytes: 400, queueOrder: 0)
        if engine == .rclone {
            record.rclone = RcloneSpec(srcFs: "sunucu:", srcRemote: "\(native).bin", dstFs: folder, dstRemote: "\(native).bin", isDirectory: false)
        }
        return record
    }

    private func failed(_ record: TransferRecord, _ message: String, problem: DiskProblem? = .writeFailed) -> Transfer {
        Transfer(id: record.id, name: record.name, status: .failed, totalBytes: record.totalBytes,
                 directory: record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) }, errorMessage: message, diskProblem: problem)
    }

    @Test func aFolderMacOSBlocksSaysSoLinksToPrivacySettingsAndOffersRetry() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let desktop = setup.home + "/Desktop/Filme"
        let documents = setup.home + "/Documents"
        let locked = setup.home + "/Downloads/Kilitli"
        let elsewhere = "/Users/Shared/Descarcari-\(UUID().uuidString.prefix(6))"
        setup.seams.posix = [desktop: true, documents: true, locked: false, elsewhere: true]
        let blocked = record(.aria2, "a1", folder: desktop)
        let torrent = record(.transmission, "h1", folder: documents)
        let posix = record(.aria2, "a2", folder: locked)
        let plain = record(.aria2, "a3", folder: elsewhere)
        for item in [blocked, torrent, posix, plain] { model.records[item.id] = item }
        let report = [
            blocked.id: failed(blocked, "Failed to open the file \(desktop)/a1.bin, cause: Operation not permitted"),
            torrent.id: failed(torrent, "Couldn't get 'h1.bin': Permission denied (13)"),
            posix.id: failed(posix, "Failed to open the file \(locked)/a2.bin, cause: Permission denied"),
            plain.id: failed(plain, "Failed to open the file \(elsewhere)/a3.bin, cause: Operation not permitted"),
        ]
        model.merge(live: report, liveEngines: [.aria2, .transmission])
        model.rebuildTransfers(live: report)

        // macOS engelledi: not, Yeniden Dene (torrentte de) ve Gizlilik ayarlı bildirim.
        for id in [blocked.id, torrent.id] {
            let transfer = try #require(model.transfer(id))
            #expect(transfer.status == .failed && transfer.noteKey == .blockedByMacOS)
            #expect(AppModel.rowActions(for: transfer).toggle == .retry)
        }
        // POSIX izinleri yazmaya izin vermiyor ya da klasör korunan bir yerde değil: genel hata, eskisi gibi.
        for id in [posix.id, plain.id] { #expect(model.transfer(id)?.noteKey == nil && model.records[id]?.note == nil) }
        let byID = Dictionary(uniqueKeysWithValues: setup.notifications.items.map { ($0.userInfo["transfer"] ?? "", $0) })
        let note = setup.settings.note(.blockedByMacOS)
        #expect(note == "macOS blocked access to this folder.")
        #expect(byID[blocked.id.description]?.category == NotificationActions.blockedCategory)
        #expect(byID[blocked.id.description]?.body == "a1.bin\n" + note)
        #expect(byID[torrent.id.description]?.category == NotificationActions.blockedCategory)
        #expect(byID[posix.id.description]?.category == NotificationActions.failedCategory && byID[posix.id.description]?.body == "a2.bin")
        #expect(NotificationActions.buttons(in: NotificationActions.blockedCategory) == [.privacySettings, .retry])
        #expect(model.appLog.entries.contains { $0.message == "macOS blocked access to a download folder (desktop, aria2)" })
        // Günlüğün özetinde yol yoktur (motorun iletisi yalnızca gizli ayrıntıdadır, eskisi gibi).
        #expect(!model.appLog.entries.contains { $0.message.contains(desktop) || $0.message.contains("Desktop") })

        // Satırdaki ve bildirimdeki bağlantı uygulamanın açma yolundan Dosyalar ve Klasörler'i açar.
        model.openPrivacySettings()
        await model.handleNotificationTap(.button(.privacySettings, blocked.id))
        #expect(setup.seams.opened == [FolderPrivacy.settingsURL, FolderPrivacy.settingsURL])

        // Not, aktarım hatalı kaldıkça kalır.
        model.merge(live: report, liveEngines: [.aria2, .transmission])
        #expect(model.records[blocked.id]?.note == .blockedByMacOS && model.records[torrent.id]?.note == .blockedByMacOS)

        // Uygulamaya dönülünce: uygulama hâlâ yazamıyor, not kalır; izin verildi, not kalkar (Yeniden Dene kalır).
        await model.recheckBlockedFolders()
        #expect(Set(setup.seams.probed) == [desktop, documents])
        #expect(model.records[blocked.id]?.note == .blockedByMacOS)
        setup.seams.lock.withLock { setup.seams.writable = [desktop] }
        await model.recheckBlockedFolders()
        #expect(model.records[blocked.id]?.note == nil && model.transfer(blocked.id)?.noteKey == nil)
        #expect(model.transfer(blocked.id).map { AppModel.rowActions(for: $0).toggle } == .retry)
        #expect(model.records[torrent.id]?.note == .blockedByMacOS)
    }

    /// Madde 474: aria2'nin hata 18'i ("Download aborted.") neden taşımaz. Klasör korunan bir yerdeyse, POSIX izinleri
    /// yazmaya izin veriyorsa ve uygulamanın kendisi de klasöre (yoksa var olan en yakın üst klasörüne) yazamıyorsa macOS
    /// engellemiştir; yoksa satır "klasör oluşturulamadı" der.
    @Test func aria2FolderNotCreatedIsClassifiedByTheAppsOwnWriteCheck() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let blockedFolder = setup.home + "/Desktop/Filme/Yeni"
        let allowedFolder = setup.home + "/Documents/Yeni"
        let elsewhere = "/Users/Shared/Descarcari-\(UUID().uuidString.prefix(6))/Yeni"
        setup.seams.posix = [blockedFolder: true, allowedFolder: true, elsewhere: true]
        setup.seams.writable = [allowedFolder, elsewhere]
        let blocked = record(.aria2, "c1", folder: blockedFolder)
        let allowed = record(.aria2, "c2", folder: allowedFolder)
        let plain = record(.aria2, "c3", folder: elsewhere)
        // Madde 485: var olan klasöre yazılamadı (hata 16) aynı biçimde sınıflandırılır.
        let blockedWrite = record(.aria2, "c4", folder: blockedFolder)
        let plainWrite = record(.aria2, "c5", folder: elsewhere)
        for item in [blocked, allowed, plain, blockedWrite, plainWrite] { model.records[item.id] = item }
        func aborted(_ record: TransferRecord) -> Transfer {
            Transfer(id: record.id, name: record.name, status: .failed, totalBytes: record.totalBytes,
                     directory: record.directory.map { URL(fileURLWithPath: $0, isDirectory: true) }, errorMessage: "Download aborted.",
                     noteKey: [blockedWrite.id, plainWrite.id].contains(record.id) ? .folderNotWritable : .folderNotCreated,
                     diskProblem: .writeFailed)
        }
        let report = Dictionary(uniqueKeysWithValues: [blocked, allowed, plain, blockedWrite, plainWrite].map { ($0.id, aborted($0)) })
        model.merge(live: report, liveEngines: [.aria2])
        model.rebuildTransfers(live: report)

        #expect(model.transfer(blocked.id)?.noteKey == .blockedByMacOS && model.transfer(blockedWrite.id)?.noteKey == .blockedByMacOS)
        #expect(Set(setup.seams.probed) == [blockedFolder, allowedFolder], "korunmayan yerde uygulama yazmayı denemez")
        for id in [allowed.id, plain.id] { #expect(model.transfer(id)?.noteKey == .folderNotCreated) }
        #expect(model.transfer(plainWrite.id)?.noteKey == .folderNotWritable)
        #expect(setup.settings.note(.folderNotCreated) == "The download folder could not be created.")
        #expect(setup.settings.note(.folderNotWritable) == "The download folder cannot be written to.")
        let byID = Dictionary(uniqueKeysWithValues: setup.notifications.items.map { ($0.userInfo["transfer"] ?? "", $0) })
        #expect(byID[blocked.id.description]?.category == NotificationActions.blockedCategory)
        #expect(byID[allowed.id.description]?.category == NotificationActions.failedCategory)
        // Motor hata 18'i bildirmeyi sürdürür: uygulamanın kararı kalır.
        model.merge(live: report, liveEngines: [.aria2])
        #expect(model.records[blocked.id]?.note == .blockedByMacOS && model.records[allowed.id]?.note == .folderNotCreated)
    }

    @Test func serverDownloadsAreClassifiedAndTheEngineSandboxKeepsItsOwnExplanation() async throws {
        let setup = try makeModel()
        defer { setup.cleanUp() }
        let model = setup.model
        let downloads = setup.home + "/Downloads"
        setup.seams.posix = [downloads: true]
        var server = record(.rclone, "r1", folder: downloads)
        let message = "open \(downloads)/r1.bin.1a2b3c4d.partial: operation not permitted"
        #expect(model.isBlockedByMacOS(server, message: message))
        #expect(!model.isBlockedByMacOS(server, message: "open \(downloads)/r1.bin.partial: no space left on device"))
        // Klasör eşitlemesi ve yüklemeler bu kurala girmez.
        var upload = server
        upload.direction = .upload
        #expect(!model.isBlockedByMacOS(upload, message: message))
        // Motorun kum havuzu klasörü kapsamıyor: "klasör izni bekleniyor" açıklaması kalır, macOS suçlanmaz.
        model.activeSandboxes[.rclone] = EngineSandbox(executables: [], writable: [], protectedFromWriting: [], denied: [], reallowed: [],
                                                       readable: [], mountPoints: [])
        #expect(!model.isBlockedByMacOS(server, message: message))
        model.activeSandboxes[.rclone] = nil

        // Yeniden Dene: notu ve hatayı silip sıraya koyar.
        server.status = .failed
        server.errorMessage = message
        server.note = .blockedByMacOS
        model.records[server.id] = server
        model.rebuildTransfers()
        let row = try #require(model.transfer(server.id))
        #expect(row.noteKey == .blockedByMacOS && AppModel.rowActions(for: row).toggle == .retry)
        await model.handleNotificationTap(.button(.retry, server.id))
        #expect(model.records[server.id]?.status == .queued && model.records[server.id]?.note == nil)
        #expect(model.records[server.id]?.errorMessage == nil)
    }
}
