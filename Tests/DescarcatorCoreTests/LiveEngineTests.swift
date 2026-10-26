// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Paketteki gerçek motorlarla uçtan uca akışlar. Ağa çıkılmaz: HTTP sunucusu olarak yerel `rclone serve http`
/// kullanılır, torrentler izleyicisizdir ve DHT/PEX/LPD kapalıdır.
@Suite(.serialized) struct LiveEngineTests {
    /// Bir klasörü 127.0.0.1'de HTTP ile sunar (aria2 testleri için).
    final class LocalHTTPServer: @unchecked Sendable {
        let process: EngineProcess
        let port: UInt16

        init(serving directory: URL) async throws {
            let rclone = try #require(vendoredEngine(.rclone))
            let port = try #require(LoopbackPort.free())
            self.port = port
            process = EngineProcess(
                executableURL: rclone, arguments: ["serve", "http", directory.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null"],
                environment: EngineProcess.baseEnvironment()
            )
            try process.start()
            let url = URL(string: "http://127.0.0.1:\(port)/")!
            let ready = await eventually(timeout: 15) { (try? await URLSession.shared.data(from: url)) != nil }
            #expect(ready, "yerel HTTP sunucusu açılmadı: \(process.diagnostic())")
        }

        func url(_ name: String) -> String { "http://127.0.0.1:\(port)/\(name)" }

        func stop() async { await process.terminate(gracePeriod: 2) }
    }

    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil))
    func aria2DownloadsPausesResumesAndQuarantines() async throws {
        let workspace = try Workspace("aria2")
        let payload = pseudoRandomData(count: 3_000_000)
        try workspace.write("www/sample.bin", payload)
        let downloads = try workspace.mkdir("downloads")
        let server = try await LocalHTTPServer(serving: workspace.url("www"))
        defer { Task { await server.stop() } }

        let service = Aria2Service(stateDirectory: workspace.url("state"))
        let version = try await service.start(
            executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
            settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace), onExit: { _ in }
        )
        #expect(version == "1.37.0")
        let client = try #require(await service.client)

        // Gizli simge komut satırında değil, 0600 izinli yapılandırma dosyasında.
        let conf = workspace.url("state/aria2.conf")
        let attributes = try FileManager.default.attributesOfItem(atPath: conf.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let gid = try await client.addURIs([server.url("sample.bin")], directory: downloads)
        let finished = await eventually(timeout: 30) {
            let transfers = (try? await client.statuses())?.compactMap(Aria2Mapper.transfer) ?? []
            return transfers.first { $0.id.native == gid }?.status == .completed
        }
        #expect(finished)
        let transfer = try #require(try await client.statuses().compactMap(Aria2Mapper.transfer).first { $0.id.native == gid })
        #expect(transfer.name == "sample.bin")
        #expect(transfer.totalBytes == Int64(payload.count))
        #expect(transfer.localPath?.path == downloads.appendingPathComponent("sample.bin").path)
        #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.bin")) == payload)

        // Var olan dosyanın üzerine yazılmaz: ikinci indirme yeni bir ad alır.
        let second = try await client.addURIs([server.url("sample.bin")], directory: downloads)
        let renamed = await eventually(timeout: 30) {
            let item = (try? await client.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == second }
            return item?.status == .completed
        }
        #expect(renamed)
        let names = try FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted()
        #expect(names == ["sample.1.bin", "sample.bin"], "\(names)")
        #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.1.bin")) == payload)

        // Karantina işareti.
        let marked = DownloadQuarantine.apply(to: downloads.appendingPathComponent("sample.bin"), agent: "Descarcator",
                                              origin: server.url("sample.bin"))
        #expect(marked == 1)
        #expect(DownloadQuarantine.value(of: downloads.appendingPathComponent("sample.bin"))?.hasPrefix("00") == true)
        // Zaten işaretli öğe yeniden yazılmaz.
        #expect(DownloadQuarantine.apply(to: downloads.appendingPathComponent("sample.bin"), agent: "Descarcator", origin: nil) == 0)

        // Kaldırma dosyaya dokunmaz; Çöp Sepeti'ne taşıma yalnızca indirme klasörünün içinde çalışır.
        try await client.remove(gid)
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("sample.bin").path))
        #expect(throws: DownloadTrash.Problem.isDirectoryRoot) { try DownloadTrash.check(downloads, inside: downloads) }
        #expect(throws: DownloadTrash.Problem.outsideDirectory) {
            try DownloadTrash.check(workspace.url("www/sample.bin"), inside: downloads)
        }
        await service.stop()
        #expect(await service.isRunning == false)
    }

    /// Madde 18: aria2'nin sırası bekleyen ve duraklatılmış indirmelerdir; `changePosition` (`POS_SET`) uygulamanın planladığı
    /// sırayı verir. İndirmeler duraklatılmış eklenir: aria2 hiçbir bağlantıya gitmez (adres 127.0.0.1:9, kapalı kapı).
    @Test(.enabled(if: vendoredEngine(.aria2) != nil))
    func aria2QueueFollowsTheListOrder() async throws {
        let workspace = try Workspace("aria2-queue")
        let downloads = try workspace.mkdir("downloads")
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: downloads,
                                    settings: Aria2Configuration.Settings(), sandbox: testSandbox(workspace), onExit: { _ in })
        do {
            let client = try #require(await service.client)
            var gids: [String] = []
            for index in 0..<4 { gids.append(try await client.addURIs(["http://127.0.0.1:9/sira-\(index).bin"], directory: downloads, paused: true)) }
            #expect(try await client.waitingOrder() == gids)
            let target = [gids[3], gids[1], gids[0], gids[2]]
            for change in QueueOrder.positionChanges(from: try await client.waitingOrder(), to: target) {
                #expect(try await client.changePosition(change.id, to: change.position) == change.position)
            }
            #expect(try await client.waitingOrder() == target)
            #expect(FileManager.default.subpaths(atPath: downloads.path)?.isEmpty == true, "duraklatılmış indirme dosya açmaz")
        } catch {
            await service.stop()
            throw error
        }
        await service.stop()
    }

    @Test(.enabled(if: vendoredEngine(.transmission) != nil))
    func transmissionSeedsExistingDataStopsStartsAndRemoves() async throws {
        let workspace = try Workspace("transmission")
        let payload = pseudoRandomData(count: 1_500_000, seed: 7)
        let downloads = try workspace.mkdir("downloads")
        try workspace.write("downloads/sample.bin", payload)
        let torrent = TorrentFixture.make(name: "sample.bin", data: payload)
        let hash = TorrentFixture.infoHash(of: torrent, name: "sample.bin", data: payload)

        let service = TransmissionService(configDirectory: workspace.url("transmission"))
        let settings = TransmissionConfiguration.Settings(peerPort: Int(LoopbackPort.free() ?? 51999), portForwarding: false,
                                                          dht: false, pex: false, lpd: false)
        let version = try await service.start(
            executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads, settings: settings,
            sandbox: testSandbox(workspace), onExit: { _ in }
        )
        #expect(version == "4.1.4")
        let client = try #require(await service.client)

        let added = try await client.add(metainfo: torrent, directory: downloads)
        #expect(added.hash == hash)
        #expect(added.isDuplicate == false)
        #expect(try await client.add(metainfo: torrent, directory: downloads).isDuplicate)

        let seeding = await eventually(timeout: 30) {
            (try? await client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding
        }
        #expect(seeding)
        var transfer = try #require(try await client.torrents().compactMap(TransmissionMapper.transfer).first)
        #expect(transfer.id == TransferID(engine: .transmission, native: hash))
        #expect(transfer.totalBytes == Int64(payload.count))
        #expect(transfer.fraction == 1)
        #expect(transfer.localPath?.path == downloads.appendingPathComponent("sample.bin").path)

        try await client.stop([hash])
        let stopped = await eventually(timeout: 10) {
            (try? await client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .completed
        }
        #expect(stopped)
        try await client.start([hash])
        let resumed = await eventually(timeout: 10) {
            (try? await client.torrents())?.compactMap(TransmissionMapper.transfer).first?.status == .seeding
        }
        #expect(resumed)

        let detail = try await client.torrents(fields: TransmissionClient.detailFields, hashes: [hash])
        transfer = try #require(detail.compactMap(TransmissionMapper.transfer).first)
        #expect(transfer.files.map(\.path) == ["sample.bin"])

        try await client.remove([hash])
        #expect(try await client.torrents().isEmpty)
        #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.bin")) == payload, "veri silinmemeli")

        // Parola daemon'un ayarlarında özet olarak saklanır; düz hâli dosyada kalmaz.
        await service.stop()
        let saved = try String(contentsOf: workspace.url("transmission/settings.json"), encoding: .utf8)
        #expect(saved.contains("\"rpc-password\": \"{"))
    }

    /// Tür menüsündeki S3 sağlayıcıları paketteki rclone'un listesiyle birebir aynıdır; öneriler rc üzerinden okunur.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func s3ProfilesMatchTheBundledRclone() async throws {
        let workspace = try Workspace("rclone-providers")
        let service = RcloneService(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: workspace.url("rclone.conf"),
                                    sandbox: testSandbox(workspace), onExit: { _ in })
        let client = try #require(await service.client)
        let raw = try await client.call("config/providers", timeout: 60)
        let s3 = try #require(raw["providers"]?.array?.first { $0["Name"]?.string == "s3" })
        let option = try #require(s3["Options"]?.array?.first { $0["Name"]?.string == "provider" })
        let bundled = Set((option["Examples"]?.array ?? []).compactMap { $0["Value"]?.string })
        #expect(Set(ConnectionProfile.s3Providers.compactMap(\.s3Provider) + ["AWS"]) == bundled)
        let (hints, gcs) = try await client.connectionHints()
        #expect(hints["Wasabi"]?.endpoints.contains { $0.value == "s3.wasabisys.com" } == true)
        // Yükleme varsayılanları sağlayıcıya göre: sunucu tarafı şifreleme AWS'de var, Wasabi'de yok.
        #expect(hints["AWS"]?.options.isSuperset(of: ["location_constraint", "storage_class", "server_side_encryption", "acl", "bucket_acl"]) == true)
        #expect(hints["Wasabi"]?.options.contains("server_side_encryption") == false && hints["Wasabi"]?.options.contains("acl") == true)
        #expect(hints["AWS"]?.suggestions["storage_class"]?.contains { $0.value == "GLACIER_IR" } == true)
        #expect(hints["Scaleway"]?.suggestions["storage_class"]?.contains { $0.value == "ONEZONE_IA" } == true)
        #expect(gcs["location"]?.contains { $0.value == "europe-west1" } == true && gcs["object_acl"]?.isEmpty == false)
        #expect(hints["Hetzner"]?.regions.map(\.value).contains("fsn1") == true)
        #expect(hints["Storj"]?.endpoints.count == 1)
        #expect(hints["AWS"]?.regions.isEmpty == false)
        await service.stop()
    }

    /// Her profilin alanları ve sabit değerleri paketteki rclone'da o arka ucun seçenekleridir: yanlış bir ad rclone'da
    /// sessizce yok sayılır ve bağlantı eksik kurulurdu (ör. Proton Drive'da `pass` değil `password`).
    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func profilesUseOptionsOfTheBundledRclone() async throws {
        let workspace = try Workspace("rclone-options")
        let service = RcloneService(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: workspace.url("rclone.conf"),
                                    sandbox: testSandbox(workspace), onExit: { _ in })
        let client = try #require(await service.client)
        let raw = try await client.call("config/providers", timeout: 60)
        var options: [String: Set<String>] = [:]
        for provider in raw["providers"]?.array ?? [] {
            guard let name = provider["Name"]?.string else { continue }
            options[name] = Set((provider["Options"]?.array ?? []).compactMap { $0["Name"]?.string })
        }
        for kind in ConnectionKind.allCases { #expect(options[kind.backend] != nil, "\(kind.backend) paketteki rclone'da yok") }
        for profile in ConnectionProfile.all {
            let known = options[profile.kind.backend] ?? []
            // Nextcloud ve ownCloud'da sunucu adresi rclone'a değil `url` kurulurken kullanılır.
            for field in profile.fields where !(profile.davPath != nil && field == .host) {
                #expect(known.contains(profile.parameter(for: field)), "\(profile.id): \(profile.parameter(for: field))")
            }
            for key in profile.fixed.keys { #expect(known.contains(key), "\(profile.id): \(key)") }
        }
        await service.stop()
    }

    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func rcloneCreatesRemoteListsCopiesBothWaysAndDeletes() async throws {
        let workspace = try Workspace("rclone")
        let remoteRoot = try workspace.mkdir("remote")
        try workspace.write("remote/docs/report.txt", Data("hello rclone".utf8))
        try workspace.write("remote/photo.jpg", pseudoRandomData(count: 200_000))
        let downloads = try workspace.mkdir("downloads")
        let config = workspace.url("config/rclone.conf")

        let service = RcloneService(stateDirectory: workspace.url("state"))
        let version = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: config,
                                              sandbox: testSandbox(workspace, writable: [remoteRoot, downloads]), onExit: { _ in })
        #expect(version == "v1.75.2")
        let client = try #require(await service.client)

        try await client.createRemote(name: "test", type: "alias", parameters: ["remote": remoteRoot.path])
        let remotes = try await client.remotes()
        #expect(remotes == [RemoteConnection(name: "test", type: "alias")])
        let remote = remotes[0]

        let root = try await client.list(remote, path: "")
        #expect(Set(root.map(\.name)) == ["docs", "photo.jpg"])
        #expect(root.first { $0.name == "docs" }?.isDirectory == true)
        #expect(root.first { $0.name == "photo.jpg" }?.size == 200_000)
        #expect(root.first { $0.name == "photo.jpg" }?.modified != nil)

        // Klasör indirme.
        let docs = try #require(root.first { $0.name == "docs" })
        let (spec, target) = RcloneSpec.download(docs, from: remote, to: downloads)
        let job = try await spec.start(with: client)
        let done = await eventually(timeout: 30) { (try? await client.jobStatus(job))?.finished == true }
        #expect(done)
        #expect(try await client.jobStatus(job).success)
        #expect(try String(contentsOf: target.appendingPathComponent("report.txt"), encoding: .utf8) == "hello rclone")
        let stats = try await client.stats(job: job)
        #expect(stats.bytes == 12)

        // Aynı adlı öğe varsa yeni ad seçilir.
        #expect(RcloneSpec.download(docs, from: remote, to: downloads).target.lastPathComponent == "docs 2")

        // Dosya yükleme ve klasör oluşturma.
        let local = try workspace.write("upload/notes.md", Data("# notes".utf8))
        try await client.makeDirectory(remote, path: "inbox")
        let upload = RcloneSpec.upload(local, isDirectory: false, to: remote, folder: "inbox")
        let uploadJob = try await upload.start(with: client)
        let uploaded = await eventually(timeout: 30) { (try? await client.jobStatus(uploadJob))?.finished == true }
        #expect(uploaded)
        #expect(try String(contentsOf: remoteRoot.appendingPathComponent("inbox/notes.md"), encoding: .utf8) == "# notes")

        // Silme (kök hiçbir zaman silinmez).
        try await client.deleteFile(remote, path: "inbox/notes.md")
        try await client.purge(remote, path: "docs")
        #expect(!FileManager.default.fileExists(atPath: remoteRoot.appendingPathComponent("docs").path))
        await #expect(throws: RPCError.self) { try await client.purge(remote, path: "/") }

        try await client.deleteRemote("test")
        #expect(try await client.remotes().isEmpty)
        await service.stop()
    }
}
