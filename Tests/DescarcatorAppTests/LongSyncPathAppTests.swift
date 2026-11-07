// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 512, gerçek rclone ve sınamanın kendi klasörleriyle (`alias` bağlantısı, uzun sunucu klasörü adları): rclone v1.75.2
/// bisync oturum adını iki yolun çözülmüş hâlinden kurar ("local_<kısa bağ>..local_<alias'ın klasörü>/<klasör>"; uygulamanın
/// rclone'u `--local-no-clone` ile yerel bağlantıyı `local{…}` adıyla verir) ve karşılaştırma bugünkü adın en uzun dosyasını
/// ve eski biçimli adın ("{…}" ekiyle) listesini ister. Denetimin izin verdiği en uzun klasör iki yönlü eşitlenir (eski tahmin
/// bunu reddederdi); bir bayt fazlası karşılaştırmada açıkça "yollar çok uzun" der ve rclone da orada durur. Denetimi geçmeyen
/// çalışmanın (açılışta sürdürülen kayıt gibi) rclone hatası "kilit bulundu" ya da "karşılaştırın" olmaz: aynı açık ileti
/// gösterilir ve çiftin taban çizgisi bırakılmaz.
extension AppModelTests {
    @Test func z512LongTwoWayPathsSyncUpToRclonesLimitAndPastItSayWhyWithoutAskingForACompare() async throws {
        let fixture = try await Self.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: [:])
        let client = try #require(await model.rclone.client)
        let local = fixture.root.appendingPathComponent("L", isDirectory: true)
        try Self.write("yerel", to: local.appendingPathComponent("a.txt"))
        let serverInfo = try await client.call("operations/fsinfo", ["fs": "yerel:"])
        let serverName = try #require(serverInfo["Name"]?.string)
        let serverRoot = try #require(serverInfo["Root"]?.string)
        let localName = try #require(try await client.call("operations/fsinfo", ["fs": .string(local.path)])["Name"]?.string)
        let linkPath = FolderSync.linkURL(for: UUID(), in: model.syncLinksDirectory).path
        let linkPart = FolderSync.sessionPartLength(name: localName, root: linkPath)
        let serverPart = FolderSync.sessionPartLength(name: serverName, root: serverRoot)
        let tooLong = fixture.settings.t(.syncErrorPathTooLong)
        let prefix = "z512-uzun-sunucu-klasoru-"
        /// `extra` bayt uzunluğunda sunucu klasörü adı ve bugünkü oturum adının uzunluğu.
        func z512Folder(_ extra: Int) -> (name: String, session: Int, file: Int) {
            let name = prefix + String(repeating: "x", count: extra)
            let part = (serverPart.current + 1 + name.utf8.count, serverPart.legacy + 1 + name.utf8.count)
            return (name, linkPart.current + 2 + part.0, FolderSync.sessionFileLength(linkPart, part))
        }
        let limit = try #require((0..<200).last { z512Folder($0).file <= FolderSync.maxSessionNameLength })
        let atLimit = z512Folder(limit)
        // Madde 512'den önceki tahmin (her taraf için ad + ":" + kök, "..", en uzun ek) bu çifti reddederdi.
        let previousEstimate = localName.utf8.count + 1 + linkPath.utf8.count + serverName.utf8.count + 1 + serverRoot.utf8.count + 1
            + atLimit.name.utf8.count + 2 + FolderSync.longestSessionSuffix.utf8.count
        #expect(previousEstimate > FolderSync.maxSessionNameLength, "\(previousEstimate)")

        // Sınırda: karşılaştırma, taban çizgisi ve sonraki çalışma.
        try FileManager.default.createDirectory(at: server.appendingPathComponent(atLimit.name), withIntermediateDirectories: true)
        model.beginSyncPair(remote: "yerel", path: atLimit.name)
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
        }
        let plan = try #require(await Self.compare(model))
        #expect(plan.items.contains(.init(action: .copyToRemote, path: "a.txt")), "\(plan.items)")
        model.saveSyncDraft(runNow: true)
        let id = try #require(model.syncPairs.first?.id)
        #expect(await waitUntil(model, timeout: 60) { Self.syncRun(model)?.status == .completed }, "\(Self.syncRun(model)?.errorMessage ?? "")")
        let work = (try? FileManager.default.contentsOfDirectory(atPath: model.syncWorkDirectory.path)) ?? []
        #expect(work.contains { $0.hasSuffix(".path1.lst") && $0.utf8.count == atLimit.session + ".path1.lst".utf8.count },
                "\(atLimit.session) \(work.map(\.utf8.count))")
        try Self.write("sunucu", to: server.appendingPathComponent(atLimit.name).appendingPathComponent("b.txt"))
        let second = await Self.runSync(model, id)
        #expect(second?.status == .completed, "\(second?.errorMessage ?? "")")
        #expect(Self.text(local.appendingPathComponent("b.txt")) == "sunucu")
        #expect(Self.text(server.appendingPathComponent(atLimit.name).appendingPathComponent("a.txt")) == "yerel")

        // Bir bayt fazlası: karşılaştırma açıkça söyler ve hiçbir şey yazmaz; denetimsiz rclone da tam orada durur.
        let other = fixture.root.appendingPathComponent("M", isDirectory: true)
        let past = z512Folder(limit + 1)
        try FileManager.default.createDirectory(at: server.appendingPathComponent(past.name), withIntermediateDirectories: true)
        model.beginSyncPair(remote: "yerel", path: past.name)
        model.updateSyncDraft {
            $0.localPath = other.path
            $0.mode = .twoWay
        }
        model.compareSyncDraft()
        #expect(await waitUntil(model, timeout: 30) { model.syncPairRequest?.plan == .failed(tooLong) },
                "\(String(describing: model.syncPairRequest?.plan))")
        #expect(!FileManager.default.fileExists(atPath: other.appendingPathComponent(FolderSync.markerName).path))
        let draft = try #require(model.syncPairRequest?.draft)
        let unguarded = SyncRun.make(draft, backups: model.syncBackupsDirectory, links: model.syncLinksDirectory, workdir: model.syncWorkDirectory)
        do {
            _ = try await #require(await model.rclone.client).previewSync(unguarded, exclusions: [])
            Issue.record("rclone compared a pair one byte past the limit")
        } catch let error as SyncRunError {
            #expect(error.failure == .pathTooLong, "\(error.message)")
        }
        model.closeSyncPairSheet()

        // Denetimi geçmeyen çalışmalar (açılışta sürdürülen kayıt gibi): liste dosyası (oturum adı 245) ve kilit dosyası (260) taşar.
        for (session, baseline) in [(245, false), (260, true)] {
            let folder = z512Folder(session - atLimit.session + limit).name
            try Self.write("işaret", to: server.appendingPathComponent(folder).appendingPathComponent(FolderSync.markerName))
            let pair = SyncPair(localPath: local.path, remote: "yerel", remotePath: folder, mode: .twoWay, hasBaseline: baseline, confirmed: true)
            model.syncPairs.append(pair)
            try FileManager.default.createSymbolicLink(atPath: FolderSync.linkURL(for: pair.id, in: model.syncLinksDirectory).path,
                                                       withDestinationPath: MountPaths.canonical(local))
            let run = SyncRun.make(pair, backups: model.syncBackupsDirectory, links: model.syncLinksDirectory, workdir: model.syncWorkDirectory)
            let record = TransferRecord(
                id: TransferID(engine: .rclone, native: UUID().uuidString), name: "z512-\(session)", status: .queued, direction: .upload,
                source: pair.remoteFs, directory: pair.localPath,
                rclone: RcloneSpec(srcFs: pair.localPath, srcRemote: nil, dstFs: pair.remoteFs, dstRemote: nil, isDirectory: true, sync: run))
            model.insertRecord(record)
            await model.refresh()
            #expect(await waitUntil(model, timeout: 60) { model.records[record.id]?.status == .failed }, "\(session)")
            #expect(model.records[record.id]?.errorMessage == tooLong, "\(session): \(model.records[record.id]?.errorMessage ?? "")")
            let after = try #require(model.syncPair(pair.id))
            #expect(after.lastError == tooLong && after.hasBaseline == baseline, "\(session): the baseline is kept, no Compare is asked")
        }
        #expect(model.syncPair(id)?.hasBaseline == true && model.syncPair(id)?.lastError == nil)
    }
}
