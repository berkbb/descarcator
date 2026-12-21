// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 114, motorsuz: klasörün Çöp Sepeti'ne taşınmayacağı yerler ve karar (yalnızca boyutlar yetmez, iz yoksa ya da
/// değiştiyse taşınmaz, `.DS_Store` sunucuda olmasa da olur).
@Suite struct UploadTrashFolderRulesTests {
    @Test func z701HomeTopLevelSystemAndMountRootsAreRefused() throws {
        let root = DownloadTrash.resolved(FileManager.default.temporaryDirectory
            .appendingPathComponent("z701-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("ev", isDirectory: true)
        let project = home.appendingPathComponent("Projeler/arsiv", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        let homes = [home]
        func refused(_ path: String) -> Bool { UploadTreeSnapshot.isRefusedLocation(URL(fileURLWithPath: path), homes: homes) }
        #expect(refused(home.path) && refused(home.appendingPathComponent("Documents").path) && refused(root.path), "ev ve üstleri")
        #expect(refused("/") && refused("/Users") && refused("/Applications") && refused("/private"), "kökteki klasörler")
        // Bağlı birimlerin kökleri (bu Mac'te ne bağlıysa; `/System/Volumes/Data` kökle aynı `st_dev`'i bildirir).
        // Yalnızca yerel birimler (ağ birimine bakmak takılabilirdi); yalnızca öznitelikler okunur.
        let volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? [])
            .filter { $0.path != "/" && (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true }
        for volume in volumes { #expect(refused(volume.path), "\(volume.path)") }
        if FileManager.default.fileExists(atPath: "/System/Volumes/Data") { #expect(refused("/System/Volumes/Data")) }
        #expect(!refused(project.path) && !refused(home.appendingPathComponent("Projeler").path))
        let snapshot = UploadTreeSnapshot.take(home, links: PersonalDataLinks(rules: [], list: { _ in [] }), homes: homes)
        #expect(snapshot.problem == .location && snapshot.files.isEmpty)
    }

    @Test func z701OnlyAnUnchangedChecksumVerifiedTreeIsTrashed() {
        var tree = UploadTreeSnapshot()
        tree.files = ["a.txt": .init(size: 1, modified: 1, inode: 1), "alt/b.bin": .init(size: 2, modified: 2, inode: 2)]
        tree.folders = ["alt"]
        let all = RcloneCheckResult(hashType: "md5", missingOnDestination: [".DS_Store"], matched: ["a.txt", "alt/b.bin"])
        let hashes = ["a.txt": "0cc175b9c0f1b6a831c399e269772661", "alt/b.bin": "92eb5ffee6ae2fec3ad71c777531578f"]
        #expect(UploadFolderTrash.decision(before: tree, after: tree, check: all, serverHashes: hashes) == .trash)
        #expect(all.verification == .damagedFiles(1) && UploadFolderTrash.relevant(all).verification == .checksumMatched("md5"),
                "the row says what the decision saw")
        #expect(UploadFolderTrash.decision(before: nil, after: tree, check: all, serverHashes: hashes) == .keep(.notRecorded))
        #expect(UploadFolderTrash.decision(before: tree, after: tree, check: RcloneCheckResult(hashType: nil, matched: ["a.txt", "alt/b.bin"]),
                                           serverHashes: hashes) == .keep(.unverified), "yalnızca boyutlar yetmez")
        #expect(UploadFolderTrash.decision(before: tree, after: tree, check: nil, serverHashes: hashes) == .keep(.unverified))
        #expect(UploadFolderTrash.decision(before: tree, after: tree, check: RcloneCheckResult(hashType: "md5", matched: ["a.txt"]),
                                           serverHashes: hashes) == .keep(.missing(1)))
        var changed = tree
        changed.files["a.txt"] = .init(size: 1, modified: 5, inode: 1)
        #expect(UploadFolderTrash.decision(before: tree, after: changed, check: all, serverHashes: hashes) == .keep(.changed))
        var added = tree
        added.folders.insert("yeni")
        #expect(UploadFolderTrash.decision(before: tree, after: added, check: all, serverHashes: hashes) == .keep(.changed))
        var linked = tree
        linked.problem = .symbolicLink("bag")
        #expect(UploadFolderTrash.decision(before: tree, after: linked, check: all, serverHashes: hashes)
            == .keep(.problem(.symbolicLink("bag"))))
    }
}

/// Madde 114, gerçek rclone ve testin `alias` bağlantısıyla: ayar açıkken yüklenen klasör, sunucudaki her dosyası özetle
/// aynı ve yükleme başladığından beri değişmemişse tek öğe olarak testin Çöp Sepeti'ne taşınır; Geri Koy onu geri koyar.
/// Yükleme sürerken değişen, sunucuda dosyası eksik kalan ve sembolik bağ tutan klasörler yerinde kalır ve nedeni söylenir.
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct UploadTrashFolderAppTests {
    static func z701Server(_ fixture: Fixture) async throws -> URL {
        let server = fixture.root.appendingPathComponent("z701-server", isDirectory: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("Gelen"), withIntermediateDirectories: true)
        let client = try #require(await fixture.model.rclone.client)
        try await client.createRemote(name: "z701-alias", type: "alias", parameters: ["remote": server.path])
        await fixture.model.refreshRemotes()
        await waitForRcloneSandbox(fixture.model)
        return server
    }

    static func z701Folder(_ fixture: Fixture, _ name: String, files: [String: Data]) throws -> URL {
        let folder = fixture.root.appendingPathComponent("z701-yerel/\(name)", isDirectory: true)
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        return folder
    }

    static func z701Trashed(_ fixture: Fixture) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: fixture.root.appendingPathComponent("Trash.test").path)) ?? []
    }

    @Test func z701VerifiedFolderGoesToTheTrashAndPutBackRestoresIt() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        settings.trashUploadedAfterVerify = true
        await model.launch()
        let server = try await Self.z701Server(fixture)
        let inner = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let folder = try Self.z701Folder(fixture, "Arşiv", files: [
            "rapor.txt": Data("z701 rapor".utf8), "alt/veri.bin": inner, "alt/derin/boş.txt": Data(), ".DS_Store": Data("finder".utf8),
        ])

        let outcome = await model.uploadFromOtherApp([folder], toRemote: "z701-alias", folder: "Gelen")
        #expect(outcome == .started(1), "\(outcome)\n\(browserDiagnosis(model))")
        let id = try #require(model.records.values.first { $0.localPath == folder.path }?.id)
        #expect(model.records[id]?.trashSourceAfterUpload == true && model.uploadTreeSnapshots[id] != nil)
        #expect(await waitUntil(model, timeout: 60) { model.records[id]?.status == .completed })
        #expect(await waitUntil(model, timeout: 60) { model.records[id]?.trashSourceAfterUpload == nil })
        await model.waitForVerifications()

        #expect(!FileManager.default.fileExists(atPath: folder.path), "the folder went to the Trash")
        #expect(Self.z701Trashed(fixture).contains { $0.hasSuffix("-Arşiv") }, "\(Self.z701Trashed(fixture))")
        #expect(try Data(contentsOf: server.appendingPathComponent("Gelen/Arşiv/alt/veri.bin")) == inner)
        if case .checksumMatched = model.records[id]?.verification {} else {
            Issue.record("özet karşılaştırılmadı: \(String(describing: model.records[id]?.verification))")
        }
        #expect(model.shownToasts.contains(settings.t(.toastUploadTrashed, "Arşiv")), "\(model.shownToasts)")
        #expect(model.toast?.putBack.map(\.original) == [folder.path], "the toast offers Undo")
        #expect(model.uploadTreeSnapshots.isEmpty)
        let entry = try #require(model.transferHistory.first { $0.transferID == id.description })
        #expect(entry.trashedItems?.map(\.original) == [folder.path] && model.canPutBack(entry))

        // Aktarım Geçmişi › Geri Koy klasörü içeriğiyle yerine koyar.
        let result = model.putBackTransferHistoryEntries([entry.id])
        #expect(result.succeeded && result.reveal?.path == folder.path, "\(result.message)")
        #expect(try Data(contentsOf: folder.appendingPathComponent("alt/veri.bin")) == inner)
        #expect(try Data(contentsOf: folder.appendingPathComponent("rapor.txt")) == Data("z701 rapor".utf8))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("alt/derin/boş.txt").path))
        #expect(model.transferHistory.first { $0.id == entry.id }?.trashedItems == nil)
    }

    @Test func z701ChangedMissingAndLinkedFoldersStayInPlace() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        settings.trashUploadedAfterVerify = true
        // Yükleme süzgecinin dışarıda bıraktığı dosya sunucuda yoktur.
        settings.transferExclusionPatterns = TransferExclusions.defaultPatterns + ["*.z701skip"]
        await model.launch()
        let server = try await Self.z701Server(fixture)
        let changed = try Self.z701Folder(fixture, "Degisen", files: ["buyuk.bin": Data(count: 200_000), "not.txt": Data("ilk".utf8)])
        let missing = try Self.z701Folder(fixture, "Eksik", files: ["tut.txt": Data("tut".utf8), "gunluk.z701skip": Data("x".utf8)])
        let linked = try Self.z701Folder(fixture, "Bagli", files: ["a.txt": Data("a".utf8)])
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("bag"),
                                                   withDestinationURL: linked.appendingPathComponent("a.txt"))
        // Kuyruk bekletilir (madde 105): yüklemeler eklenir ve izleri alınır ama rclone işi başlamaz; değişiklik böylece
        // yükleme eklendikten sonra ve rclone kaynağı listelemeden önce yapılır (yeni içerik yüklenir, özet de tutar).
        model.setQueueHeld(true)

        let outcome = await model.uploadFromOtherApp([changed, missing, linked], toRemote: "z701-alias", folder: "Gelen")
        #expect(outcome == .started(3), "\(outcome)\n\(browserDiagnosis(model))")
        let ids = try [changed, missing, linked].map { folder in
            try #require(model.records.values.first { $0.localPath == folder.path }?.id)
        }
        _ = await model.uploadTreeSnapshots[ids[0]]?.value
        #expect(model.records[ids[0]]?.status == .queued)
        try Data("sonra".utf8).write(to: changed.appendingPathComponent("not.txt"))
        model.setQueueHeld(false)
        await model.refresh()

        #expect(await waitUntil(model, timeout: 60) { ids.allSatisfy { model.records[$0]?.status == .completed } })
        #expect(await waitUntil(model, timeout: 60) { ids.allSatisfy { model.records[$0]?.trashSourceAfterUpload == nil } })
        await model.waitForVerifications()

        for folder in [changed, missing, linked] {
            #expect(FileManager.default.fileExists(atPath: folder.path), "\(folder.lastPathComponent) stays")
        }
        #expect(Self.z701Trashed(fixture).isEmpty, "nothing is trashed: \(Self.z701Trashed(fixture))")
        // Değişen klasörün yeni içeriği sunucuda ve özeti tutuyor: yalnızca yüklemenin başından beri değişmesi onu tutar.
        #expect(try Data(contentsOf: server.appendingPathComponent("Gelen/Degisen/not.txt")) == Data("sonra".utf8))
        if case .checksumMatched = model.records[ids[0]]?.verification {} else {
            Issue.record("özet karşılaştırılmadı: \(String(describing: model.records[ids[0]]?.verification))")
        }
        #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("Gelen/Eksik/tut.txt").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Gelen/Eksik/gunluk.z701skip").path))
        let toasts = model.shownToasts
        #expect(toasts.contains(settings.t(.toastUploadKeptChanged, "Degisen")), "\(toasts)")
        #expect(toasts.contains(settings.t(.toastUploadKeptMissing, "Eksik", 1)), "\(toasts)")
        #expect(toasts.contains(settings.t(.toastUploadKeptLink, "Bagli", "bag")), "\(toasts)")
        for name in ["Degisen", "Eksik", "Bagli"] { #expect(!toasts.contains(settings.t(.toastUploadTrashed, name))) }
        #expect(model.appLog.entries.filter { $0.message.hasPrefix("An uploaded folder stays in place") }.count == 3)
        #expect(!model.appLog.entries.contains { $0.message.contains("Degisen") || $0.message.contains("Bagli") }, "no names in the log")
    }

    /// Madde 528: sunucu bir dosyanın özetini boş bildirir (testin `alias`'ı üzerinde parçalı bir `chunker` nesnesi, üst
    /// verisinden md5'i silinmiş; Swift ya da S3 uyumlu sunuculardaki parçalı nesneler gibi). `operations/check` md5 ile
    /// her dosyayı "aynı" bulur; klasör yine de yerinde kalır, satır yalnızca boyutların tuttuğunu söyler.
    @Test func z528AFolderWithABlankServerHashStaysInPlace() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        model.activateApp = {}
        await model.launch()
        let server = try await Self.z701Server(fixture)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "z528-chunk", type: "chunker",
                                      parameters: ["remote": "z701-alias:", "chunk_size": "100Ki", "hash_type": "md5"])
        await model.refreshRemotes()
        let big = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let folder = try Self.z701Folder(fixture, "Parcali", files: ["rapor.txt": Data("z528 rapor".utf8), "alt/büyük.bin": big])

        // Ayar kapalıyken yüklenir: doğrulama, sunucudaki üst veri değiştirildikten sonra elle başlatılır.
        #expect(await model.uploadFromOtherApp([folder], toRemote: "z528-chunk", folder: "Gelen") == .started(1))
        let id = try #require(model.records.values.first { $0.localPath == folder.path }?.id)
        #expect(await waitUntil(model, timeout: 60) { model.records[id]?.status == .completed })
        await model.waitForVerifications()
        let destination = try #require(model.records[id]?.rclone?.dstFs)

        // Parçalı nesnenin üst verisi (`simplejson`): md5 silinince rclone bu dosyanın özetini boş bildirir.
        let meta = server.appendingPathComponent("Gelen/Parcali/alt/büyük.bin")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any])
        #expect(object["md5"] != nil && object["nchunks"] as? Int == 3, "\(object)")
        object["md5"] = nil
        try JSONSerialization.data(withJSONObject: object).write(to: meta)
        let check = UploadFolderTrash.relevant(try await client.checkUploadedFolder(local: folder, destination: destination))
        #expect(check.hashType == "md5" && check.matched.count == 2 && check.differ.isEmpty, "the check alone would accept it")
        let hashes = try await client.uploadedHashes(destination: destination, type: "md5")
        #expect(hashes.count == 2 && hashes["rapor.txt"]?.isEmpty == false && hashes.values.filter(\.isEmpty).count == 1, "\(hashes)")

        model.recordUploadTree(folder, for: id)
        var record = try #require(model.records[id])
        record.trashSourceAfterUpload = true
        record.verification = nil
        model.startUploadTrashIfVerified(&record)
        model.records[id] = record
        await model.waitForVerifications()

        #expect(FileManager.default.fileExists(atPath: folder.path), "the folder stays")
        #expect(try Data(contentsOf: folder.appendingPathComponent("alt/büyük.bin")) == big)
        #expect(Self.z701Trashed(fixture).isEmpty, "nothing is trashed: \(Self.z701Trashed(fixture))")
        #expect(model.records[id]?.verification == .sizesMatched, "\(String(describing: model.records[id]?.verification))")
        #expect(model.records[id]?.trashSourceAfterUpload == nil)
        #expect(model.shownToasts.contains(settings.t(.toastUploadKept, "Parcali")), "\(model.shownToasts)")
        #expect(!model.shownToasts.contains(settings.t(.toastUploadTrashed, "Parcali")))
        #expect(model.appLog.entries.contains { $0.message == "An uploaded folder stays in place (not verified by checksum)" })
    }
}
