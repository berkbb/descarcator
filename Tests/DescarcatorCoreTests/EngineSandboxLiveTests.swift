// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Kum havuzunun rclone ve anahtar zinciri tarafındaki yardımcıları, gerçek çıktı biçimleriyle.
@Suite struct RcloneSandboxModelTests {
    /// `job/list` çağrısı kendisi de bir iş kimliği tüketir (rclone v1.75.2'nin gerçek çıktısı).
    @Test func runningJobsIgnoreTheListCallItself() {
        let idle: JSONValue = ["executeId": "x", "finishedIds": [1], "jobids": [1, 2], "runningIds": [2]]
        #expect(RcloneClient.runningJobs(idle).isEmpty)
        let busy: JSONValue = ["executeId": "x", "finishedIds": [2, 3, 1], "jobids": [1, 2, 3, 4, 5], "runningIds": [4, 5]]
        #expect(RcloneClient.runningJobs(busy) == [4])
    }

    /// `security default-keychain` çıktısı ve birimlerin çalıştırabildiği araçlar.
    @Test func keychainPathAndMountTools() {
        #expect(RcloneKeychain.quotedPath("    \"/Users/x/Library/Keychains/login.keychain-db\"\n") == "/Users/x/Library/Keychains/login.keychain-db")
        #expect(RcloneKeychain.quotedPath("") == nil)
        #expect(RcloneMount.mountTools.map(\.path) == ["/sbin/mount", "/sbin/mount_nfs", "/sbin/umount"])
        #expect(!RcloneMount.mountTools.contains { $0.lastPathComponent == "diskutil" })
    }
}

/// Paketteki gerçek motorlar kendi kum havuzlarında (madde 1): işlerini yapar, verilen klasörlerin dışına yazamaz,
/// kişisel veri klasörlerini okuyamaz. Kişisel veriler çalışma alanındaki sahte bir ev klasöründedir: testler gerçek
/// `~/.ssh` ya da anahtar zincirlerine hiç dokunmaz. Ağa çıkılmaz (yerel `rclone serve http/sftp`, izleyicisiz torrent).
@Suite(.serialized) struct EngineSandboxLiveTests {
    /// Motor süreci gerçekten kum havuzunda, PID motorun kendisi (sandbox-exec yerinde çalıştırdı) ve `ChildProcessGuard`'a
    /// kayıtlı: uygulama çökse de SIGTERM motorun kendisine gider.
    private static func expectSandboxedEngine(_ pid: Int32?, named name: String) {
        guard let pid else {
            Issue.record("motor çalışmıyor")
            return
        }
        #expect(isSandboxed(pid), "\(name) kum havuzunda değil")
        #expect(processName(pid) == name)
        #expect(ChildProcessGuard.registeredPIDs.contains(pid))
        #expect(!isSandboxed(getpid()), "test süreci kum havuzunda olmamalı")
    }

    /// Kum havuzunun profiliyle tek seferlik bir motor çalıştırması (aynı profil dosyası).
    private static func runOnce(_ executable: URL, _ arguments: [String], profile: URL, timeout: TimeInterval = 60) async throws
        -> (exitCode: Int32?, output: String) {
        let process = EngineProcess(executableURL: executable, arguments: arguments, environment: EngineProcess.baseEnvironment(),
                                    sandboxProfile: profile)
        try process.start()
        let finished = await process.waitUntilExit(timeout: timeout)
        if !finished { await process.terminate(gracePeriod: 2) }
        try? await Task.sleep(for: .milliseconds(200))
        return (finished ? 0 : nil, process.outputTail)
    }

    // MARK: Yeniden izinli klasörün içindeki saklı yer (madde 520)

    /// Gerçek kurulumda her motorun durum klasörü `~/Library`'dedir, yani yeniden izinlidir (kural 4); içindeki saklı klasör
    /// (rclone'un düz metin yapılandırma yedekleri) gerçek `sandbox-exec` altında da okunamaz (kural 4b). Öbür kum havuzu
    /// testlerinin durum klasörü geçici bir yerdedir: kural 4 orada hiç yazılmaz, bu yüzden açığı görmüyorlardı.
    @Test(.timeLimit(.minutes(1)))
    func aPrivateFolderInsideTheStateFolderStaysClosedUnderTheRealSandbox() async throws {
        let workspace = try Workspace("sandbox-4b")
        let state = try workspace.mkdir("home/Library/Application Support/Descarcator/rclone")
        let backups = try workspace.mkdir("home/Library/Application Support/Descarcator/rclone/config-backups")
        try workspace.write("home/Library/Application Support/Descarcator/rclone/config-backups/rclone.conf", Data("gizli-yedek\n".utf8))
        try workspace.write("home/Library/Application Support/Descarcator/rclone/own.txt", Data("kendi-dosyasi\n".utf8))
        let cat = URL(fileURLWithPath: "/bin/cat")
        let launch = try SandboxLaunch.prepare(name: "cat-4b", executable: cat, writableFolders: [state],
                                               temporaryDirectory: state.appendingPathComponent("tmp", isDirectory: true),
                                               setup: testSandbox(workspace, privateFolders: [backups]))
        #expect(launch.sandbox.reallowed.contains(.subpath(EngineSandbox.resolved(state).path)), "durum klasörü ~/Library'de: yeniden izinli")
        #expect(launch.sandbox.closedAgain.contains(.subpath(EngineSandbox.resolved(backups).path)))
        let own = try await Self.runOnce(cat, [state.appendingPathComponent("own.txt").path], profile: launch.profile, timeout: 20)
        #expect(own.output.contains("kendi-dosyasi"), "\(own.output)")
        let hidden = try await Self.runOnce(cat, [backups.appendingPathComponent("rclone.conf").path], profile: launch.profile, timeout: 20)
        #expect(!hidden.output.contains("gizli-yedek"))
        #expect(hidden.output.contains("Operation not permitted"), "\(hidden.output)")
    }

    // MARK: Uygulamanın çalıştırdığı programlar (madde 520 (b))

    /// Verilen (yazılabilir) bir klasörün içinde duran program gerçek `sandbox-exec` altında değiştirilemez: üzerine
    /// yazılamaz, yeniden adlandırmayla yerine başkası konamaz, ona giden klasörler yeniden adlandırılamaz (yoksa yerlerine
    /// bir sembolik bağ konurdu: çekirdek çözülmüş yolu denetler). Yanındaki sıradan dosya yine oluşturulur.
    @Test(.timeLimit(.minutes(1)))
    func aProgramInsideAGrantedFolderCannotBeReplacedUnderTheRealSandbox() async throws {
        let workspace = try Workspace("sandbox-programs")
        let granted = try workspace.mkdir("granted")
        let engine = try workspace.write("granted/tools/bin/engine", Data("asıl-motor\n".utf8))
        try workspace.write("granted/other", Data("sahte-motor\n".utf8))
        let bash = URL(fileURLWithPath: "/bin/bash")
        var setup = testSandbox(workspace, writable: [granted])
        setup.programs = [engine]
        let launch = try SandboxLaunch.prepare(name: "bash-programs", executable: bash, helpers: [URL(fileURLWithPath: "/bin/mv")],
                                               writableFolders: [try workspace.mkdir("state")],
                                               temporaryDirectory: workspace.url("state/tmp"), setup: setup)
        let script = """
        cd '\(granted.path)' || exit 1
        echo değişti >> tools/bin/engine || echo YAZMA-YASAK
        /bin/mv other tools/bin/engine || echo YERINE-KOYMA-YASAK
        /bin/mv tools/bin/engine moved || echo TASIMA-YASAK
        /bin/mv tools tools2 || echo UST-KLASOR-YASAK
        /bin/mv tools/bin tools/bin2 || echo KLASOR-YASAK
        echo yan > tools/bin/beside && echo YANINDAKI-YAZILDI
        echo yeni > new.txt && /bin/mv new.txt renamed.txt && echo SIRADAN-TASIMA
        """
        let result = try await Self.runOnce(bash, ["-c", script], profile: launch.profile, timeout: 20)
        for marker in ["YAZMA-YASAK", "YERINE-KOYMA-YASAK", "TASIMA-YASAK", "UST-KLASOR-YASAK", "KLASOR-YASAK", "YANINDAKI-YAZILDI",
                       "SIRADAN-TASIMA"] {
            #expect(result.output.contains(marker), "\(marker): \(result.output)")
        }
        #expect(try String(contentsOf: engine, encoding: .utf8) == "asıl-motor\n")
        #expect(FileManager.default.fileExists(atPath: workspace.url("granted/other").path))
        #expect(!FileManager.default.fileExists(atPath: workspace.url("granted/tools2").path))
        #expect(try String(contentsOf: workspace.url("granted/tools/bin/beside"), encoding: .utf8) == "yan\n")
        #expect(FileManager.default.fileExists(atPath: workspace.url("granted/renamed.txt").path))
    }

    /// Uygulama içi motor güncellemesinin yedek klasörü kilitli bir klasördür: verilen (yazılabilir) bir klasörün içinde olsa
    /// da gerçek `sandbox-exec` altında içindeki program değiştirilemez, yanına dosya konamaz, klasör taşınamaz; okunur.
    @Test(.timeLimit(.minutes(1)))
    func theManagedEngineFolderCannotBeWrittenUnderTheRealSandbox() async throws {
        let workspace = try Workspace("sandbox-managed-engine")
        let granted = try workspace.mkdir("granted")
        let engine = try workspace.write("granted/engine/rclone", Data("asıl-motor\n".utf8))
        let bash = URL(fileURLWithPath: "/bin/bash")
        var setup = testSandbox(workspace, writable: [granted])
        setup.programs = [engine.deletingLastPathComponent()]
        let launch = try SandboxLaunch.prepare(name: "bash-managed-engine", executable: bash,
                                               helpers: [URL(fileURLWithPath: "/bin/mv"), URL(fileURLWithPath: "/bin/cat")],
                                               writableFolders: [try workspace.mkdir("state")],
                                               temporaryDirectory: workspace.url("state/tmp"), setup: setup)
        let script = """
        cd '\(granted.path)' || exit 1
        echo değişti >> engine/rclone || echo YAZMA-YASAK
        echo yeni > engine/beside || echo YANINA-YAZMA-YASAK
        /bin/mv engine engine2 || echo KLASOR-YASAK
        /bin/cat engine/rclone
        echo yan > beside.txt && echo DISARIDA-YAZILDI
        """
        let result = try await Self.runOnce(bash, ["-c", script], profile: launch.profile, timeout: 20)
        for marker in ["YAZMA-YASAK", "YANINA-YAZMA-YASAK", "KLASOR-YASAK", "asıl-motor", "DISARIDA-YAZILDI"] {
            #expect(result.output.contains(marker), "\(marker): \(result.output)")
        }
        #expect(try String(contentsOf: engine, encoding: .utf8) == "asıl-motor\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: engine.deletingLastPathComponent().path) == ["rclone"])
        #expect(!FileManager.default.fileExists(atPath: workspace.url("granted/engine2").path))
    }

    /// Tek seferlik çalıştırma (`OneShot.run`, sürüm okumanın ve yapılandırma şifrelemenin yolu) gerçekten kum havuzundadır:
    /// yazamaz; başlatıcı yoksa kum havuzsuz denenmez.
    @Test(.timeLimit(.minutes(1)))
    func aOneShotRunIsSandboxedAndNeverFallsBack() async throws {
        let workspace = try Workspace("sandbox-oneshot")
        let target = workspace.url("yazılmamalı.txt")
        let bash = URL(fileURLWithPath: "/bin/bash")
        let sandbox = EngineSandbox.oneShot(executable: bash, home: workspace.url("home"))
        let output = try await OneShot.run(bash, arguments: ["-c", "echo x > '\(target.path)' || echo YASAK; echo bitti"], timeout: 20,
                                           sandbox: sandbox)
        #expect(output.exitCode == 0 && output.text.contains("YASAK") && output.text.contains("bitti"), "\(output.text)")
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await #expect(throws: EngineError.sandboxUnavailable) {
            _ = try await OneShot.run(bash, arguments: ["-c", "echo x > '\(target.path)'"], timeout: 20, sandbox: sandbox,
                                      launcher: workspace.url("no-sandbox-exec"))
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// Motorun sürümü kum havuzunda okunur (`EngineLocator.probe`).
    @Test(.enabled(if: vendoredEngine(.aria2) != nil), .timeLimit(.minutes(1)))
    func theVersionProbeWorksInsideItsSandbox() async throws {
        let workspace = try Workspace("sandbox-probe")
        let aria2 = try #require(vendoredEngine(.aria2))
        let info = try await EngineLocator.probe(.aria2, customPath: aria2.path, sandbox: (workspace.url("home"), EngineSandbox.launcher))
        #expect(info.version.first?.isNumber == true && info.url == aria2)
        await #expect(throws: EngineError.sandboxUnavailable) {
            _ = try await EngineLocator.probe(.aria2, customPath: aria2.path, sandbox: (workspace.url("home"), workspace.url("yok")))
        }
    }

    /// `rclone config encryption` kum havuzunda çalışır: yapılandırmayı (yanındaki geçici adla) yazar, parolayı
    /// `/usr/bin/security` ile yasaklı `Library/Keychains` klasöründeki anahtar zincirinden okur.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil), .timeLimit(.minutes(2)))
    func theConfigVaultEncryptsAndDecryptsInsideItsSandbox() async throws {
        let workspace = try Workspace("sandbox-vault")
        let keychainFile = try TemporaryKeychain(in: try workspace.mkdir("home/Library/Keychains"))
        defer { keychainFile.delete() }
        let keychain = RcloneKeychain(keychain: keychainFile.url)
        let config = try workspace.write("home/.config/rclone/rclone.conf", Data("[eski]\ntype = alias\nremote = /tmp\n".utf8))
        let vault = RcloneConfigVault(executable: try #require(vendoredEngine(.rclone)), config: config, keychain: keychain,
                                      sandbox: (workspace.url("home"), EngineSandbox.launcher))
        try await vault.encrypt(backupDirectory: workspace.url("backups"))
        #expect(RcloneConfigFile.state(of: config) == .encrypted)
        try await vault.decrypt()
        #expect(RcloneConfigFile.state(of: config) != .encrypted)
        #expect(try String(contentsOf: config, encoding: .utf8).contains("[eski]"))
    }

    // MARK: aria2

    @Test(.enabled(if: vendoredEngine(.aria2) != nil && vendoredEngine(.rclone) != nil), .timeLimit(.minutes(3)))
    func aria2DownloadsOnlyIntoGivenFoldersAndCannotReadPersonalData() async throws {
        let workspace = try Workspace("sandbox-aria2")
        let payload = pseudoRandomData(count: 1_500_000, seed: 11)
        try workspace.write("www/sample.bin", payload)
        let downloads = try workspace.mkdir("downloads")
        let outside = try workspace.mkdir("outside")
        let later = workspace.url("later/İndirilenler")
        let server = try await LiveEngineTests.LocalHTTPServer(serving: workspace.url("www"))
        defer { Task { await server.stop() } }
        // Sahte kişisel veri: aria2'nin girdi dosyası olarak okumaya çalışacağı liste.
        try workspace.write("home/.ssh/list.txt", Data((server.url("sample.bin") + "\n").utf8))
        try workspace.write("elsewhere/list.txt", Data((server.url("sample.bin") + "\n").utf8))

        let aria2 = try #require(vendoredEngine(.aria2))
        let setup = testSandbox(workspace)
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: aria2, downloadDirectory: downloads, settings: Aria2Configuration.Settings(), sandbox: setup,
                                    onExit: { _ in })
        Self.expectSandboxedEngine(await service.pid, named: "aria2c")
        let client = try #require(await service.client)
        func transfer(_ gid: String) async -> Transfer? {
            (try? await client.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == gid }
        }

        // Verilen klasöre indirir.
        let gid = try await client.addURIs([server.url("sample.bin")], directory: downloads)
        #expect(await eventually(timeout: 30) { await transfer(gid)?.status == .completed })
        #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.bin")) == payload)

        // Verilmeyen klasöre yazamaz.
        let refused = try await client.addURIs([server.url("sample.bin")], directory: outside)
        #expect(await eventually(timeout: 30) { await transfer(refused)?.status == .failed })
        // aria2 hata kodu 16: dosya açılamadı ya da oluşturulamadı (kum havuzu "Operation not permitted").
        let reason = try await client.call("aria2.tellStatus", [.string(refused), ["errorCode", "errorMessage"]])
        #expect(reason["errorCode"]?.string == "16", "\(reason)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)

        // Duraklatılmış eklenen indirme klasöre dokunmaz; motor o klasöre izinle yeniden başlatılınca oturumdan aynı
        // GID'le geri gelir ve sürdürülünce biter (uygulamanın "klasör izni bekleniyor" akışı).
        let waiting = try await client.addURIs([server.url("sample.bin")], directory: later, paused: true)
        try? await Task.sleep(for: .seconds(1))
        #expect(await transfer(waiting)?.status == .paused)
        #expect(!FileManager.default.fileExists(atPath: later.path))
        await service.stop()
        // Uygulama, kullanıcının seçtiği klasörü izin vermeden önce oluşturur: kum havuzundaki motor üst klasörlere yazamaz.
        try FileManager.default.createDirectory(at: later, withIntermediateDirectories: true)
        _ = try await service.start(executable: aria2, downloadDirectory: downloads, settings: Aria2Configuration.Settings(),
                                    sandbox: testSandbox(workspace, writable: [later]), onExit: { _ in })
        let restarted = try #require(await service.client)
        #expect(await (try? restarted.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == waiting }?.status == .paused)
        try await restarted.unpause(waiting)
        #expect(await eventually(timeout: 30) {
            (try? await restarted.statuses())?.compactMap(Aria2Mapper.transfer).first { $0.id.native == waiting }?.status == .completed
        })
        #expect(try Data(contentsOf: later.appendingPathComponent("sample.bin")) == payload)
        await service.stop()

        // Kişisel veri okunamaz: aynı profille aria2'nin kendisi listeyi açamaz; başka yerdeki aynı liste okunur.
        let profile = setup.profileURL("aria2")
        let denied = try await Self.runOnce(aria2, ["--input-file=\(workspace.url("home/.ssh/list.txt").path)", "--dir=\(downloads.path)",
                                                    "--allow-overwrite=true", "--summary-interval=0"], profile: profile)
        #expect(denied.output.contains("Failed to open the file"), "\(denied.output)")
        #expect(!denied.output.contains("download completed"))
        try? FileManager.default.removeItem(at: downloads.appendingPathComponent("sample.bin"))
        let allowed = try await Self.runOnce(aria2, ["--input-file=\(workspace.url("elsewhere/list.txt").path)", "--dir=\(downloads.path)",
                                                     "--allow-overwrite=true", "--summary-interval=0"], profile: profile)
        #expect(allowed.output.contains("download completed"), "\(allowed.output)")
        #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.bin")) == payload)
    }

    // MARK: Transmission

    @Test(.enabled(if: vendoredEngine(.transmission) != nil), .timeLimit(.minutes(3)))
    func transmissionSeedsInItsSandboxAndCannotMoveDataOutOrReadPersonalData() async throws {
        let workspace = try Workspace("sandbox-transmission")
        let payload = pseudoRandomData(count: 800_000, seed: 21)
        let downloads = try workspace.mkdir("downloads")
        let granted = try workspace.mkdir("granted")
        let outside = try workspace.mkdir("outside")
        try workspace.write("downloads/sample.bin", payload)
        let torrent = TorrentFixture.make(name: "sample.bin", data: payload)
        let hash = TorrentFixture.infoHash(of: torrent, name: "sample.bin", data: payload)
        let other = pseudoRandomData(count: 100_000, seed: 22)
        let otherTorrent = TorrentFixture.make(name: "other.bin", data: other)
        let secret = try workspace.write("home/.ssh/other.torrent", otherTorrent)
        let readable = try workspace.write("elsewhere/other.torrent", otherTorrent)

        let service = TransmissionService(configDirectory: workspace.url("transmission"))
        let settings = TransmissionConfiguration.Settings(peerPort: Int(LoopbackPort.free() ?? 51998), portForwarding: false,
                                                          dht: false, pex: false, lpd: false)
        _ = try await service.start(executable: try #require(vendoredEngine(.transmission)), downloadDirectory: downloads,
                                    settings: settings, sandbox: testSandbox(workspace, writable: [granted]), onExit: { _ in })
        Self.expectSandboxedEngine(await service.pid, named: "transmission-daemon")
        let client = try #require(await service.client)
        func status() async -> Transfer? {
            (try? await client.torrents())?.compactMap(TransmissionMapper.transfer).first { $0.id.native == hash }
        }

        // Var olan veriyle gönderim.
        _ = try await client.add(metainfo: torrent, directory: downloads)
        #expect(await eventually(timeout: 30) { await status()?.status == .seeding })

        // Verinin verilmeyen bir klasöre taşınması başarısız olur; veri yerinde kalır.
        try await client.call("torrent-set-location", ["ids": [.string(hash)], "location": .string(outside.path), "move": true])
        try? await Task.sleep(for: .seconds(3))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("sample.bin").path))
        #expect(try Data(contentsOf: downloads.appendingPathComponent("sample.bin")) == payload)
        // Verilen klasöre taşınır.
        try await client.call("torrent-set-location", ["ids": [.string(hash)], "location": .string(granted.path), "move": true])
        #expect(await eventually(timeout: 20) {
            (try? Data(contentsOf: granted.appendingPathComponent("sample.bin"))) == payload
        })

        // Daemon .torrent dosyasını kişisel veri klasöründen okuyamaz; başka yerdeki aynı dosyayı okur.
        await #expect(throws: RPCError.self) { try await client.add(link: secret.path, directory: downloads, paused: true) }
        let added = try await client.add(link: readable.path, directory: downloads, paused: true)
        #expect(added.name == "other.bin")
        try await client.remove([hash, added.hash])
        await service.stop()
    }

    // MARK: rclone

    @Test(.enabled(if: vendoredEngine(.rclone) != nil), .timeLimit(.minutes(3)))
    func rcloneCopiesBothWaysOnlyIntoGivenFoldersAndCannotReadPersonalData() async throws {
        let workspace = try Workspace("sandbox-rclone")
        let server = try workspace.mkdir("server")
        try workspace.write("server/docs/report.txt", Data("rapor".utf8))
        let downloads = try workspace.mkdir("downloads")
        let outside = try workspace.mkdir("outside")
        let upload = try workspace.write("elsewhere/notes.md", Data("# notlar".utf8))
        let secret = try workspace.write("home/.ssh/id_test", Data("gizli anahtar".utf8))

        let service = RcloneService(stateDirectory: workspace.url("state"))
        _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: workspace.url("config/rclone.conf"),
                                    sandbox: testSandbox(workspace, writable: [server, downloads]), onExit: { _ in })
        Self.expectSandboxedEngine(await service.pid, named: "rclone")
        let client = try #require(await service.client)
        // Yapılandırma rclone'un yanına yazdığı geçici dosya ve yeniden adlandırmayla kum havuzunda yazılır.
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        let remote = try #require(try await client.remotes().first)
        #expect(await service.isIdle())

        func run(_ job: Int) async throws -> RcloneClient.JobStatus {
            _ = await eventually(timeout: 30) { (try? await client.jobStatus(job))?.finished == true }
            return try await client.jobStatus(job)
        }
        // İndirme verilen klasöre, yükleme herhangi bir yerden (okuma geniştir).
        let docs = try #require(try await client.list(remote, path: "").first { $0.name == "docs" })
        let (download, target) = RcloneSpec.download(docs, from: remote, to: downloads)
        #expect(try await run(try await download.start(with: client)).success)
        #expect(try String(contentsOf: target.appendingPathComponent("report.txt"), encoding: .utf8) == "rapor")
        let up = RcloneSpec.upload(upload, isDirectory: false, to: remote, folder: "")
        #expect(try await run(try await up.start(with: client)).success)
        #expect(try String(contentsOf: server.appendingPathComponent("notes.md"), encoding: .utf8) == "# notlar")

        // Verilmeyen klasöre yazamaz.
        let refused = try await run(try await client.copyFile(srcFs: remote.fs + "docs", srcRemote: "report.txt", dstFs: outside.path,
                                                               dstRemote: "report.txt"))
        #expect(!refused.success)
        #expect(refused.error?.lowercased().contains("not permitted") == true, "\(refused.error ?? "")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        // Kişisel veri okunamaz (yükleme kaynağı olarak da).
        let stolen = try await run(try await client.copyFile(srcFs: secret.deletingLastPathComponent().path, srcRemote: "id_test",
                                                             dstFs: remote.fs, dstRemote: "id_test"))
        #expect(!stolen.success)
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("id_test").path))
        await service.stop()
    }

    /// SFTP anahtarı kişisel veri klasöründe (`~/.ssh`): yapılandırmanın adını verdiği anahtar dosyası tek istisna olarak
    /// okunur; istisna olmadan bağlanılamaz.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/ssh-keygen")),
          .timeLimit(.minutes(3)))
    func rcloneReadsOnlyTheSFTPKeyNamedInItsConfig() async throws {
        let workspace = try Workspace("sandbox-sftp")
        let rclone = try #require(vendoredEngine(.rclone))
        let served = try workspace.mkdir("served")
        try workspace.write("served/merhaba.txt", Data("merhaba".utf8))
        try workspace.mkdir("home/.ssh")
        let key = workspace.url("home/.ssh/id_descarcator_test")
        for (file, comment) in [(key, "istemci"), (workspace.url("hostkey"), "sunucu")] {
            let made = try await OneShot.run(URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
                                             arguments: ["-q", "-t", "ed25519", "-N", "", "-C", comment, "-f", file.path], timeout: 30)
            #expect(made.exitCode == 0, "\(made.text)")
        }
        let port = try #require(LoopbackPort.free())
        let sftp = EngineProcess(executableURL: rclone, arguments: [
            "serve", "sftp", served.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null", "--key", workspace.url("hostkey").path,
            "--authorized-keys", key.path + ".pub",
        ], environment: EngineProcess.baseEnvironment())
        try sftp.start()
        defer { Task { await sftp.terminate(gracePeriod: 2) } }

        let config = try workspace.write("config/rclone.conf", Data("""
        [anahtarli]
        type = sftp
        host = 127.0.0.1
        port = \(port)
        user = deneme
        key_file = \(key.path)

        """.utf8))
        let service = RcloneService(stateDirectory: workspace.url("state"))
        let remote = RemoteConnection(name: "anahtarli", type: "sftp")

        // İstisna yok: anahtar okunamaz, bağlanılamaz.
        _ = try await service.start(executable: rclone, configFile: config, sandbox: testSandbox(workspace), onExit: { _ in })
        var client = try #require(await service.client)
        await #expect(throws: (any Error).self) { try await client.list(remote, path: "") }
        // Yapılandırmadan çıkan yol istisna olur (uygulama da böyle yapar).
        let paths = try await client.remotesAndPaths(home: workspace.url("home")).paths
        #expect(paths.readable == [key.path])
        await service.stop()

        let setup = testSandbox(workspace, readable: paths.readable.map { URL(fileURLWithPath: $0) })
        _ = try await service.start(executable: rclone, configFile: config, sandbox: setup, onExit: { _ in })
        client = try #require(await service.client)
        let ready = await eventually(timeout: 20) { (try? await client.list(remote, path: ""))?.contains { $0.name == "merhaba.txt" } == true }
        #expect(ready)
        let sandbox = try #require(await service.sandbox)
        #expect(sandbox.allowsReading(key))
        #expect(!sandbox.allowsReading(URL(fileURLWithPath: key.path + ".pub")))
        await service.stop()
    }

    /// Şifreli yapılandırma, parolası anahtar zincirinde: `--password-command` (`/usr/bin/security`) rclone'un kum havuzunda
    /// çalışır. Anahtar zinciri gerçek desendedir (`<ev>/Library/Keychains/…`, yasaklı klasör): yalnızca o dosyaya okuma
    /// izni verilince rcd açılır; izin olmadan parola okunamaz ve rcd başlamaz.
    @Test(.enabled(if: vendoredEngine(.rclone) != nil), .timeLimit(.minutes(3)))
    func rcloneReadsItsEncryptedConfigThroughTheKeychainInItsSandbox() async throws {
        let workspace = try Workspace("sandbox-keychain")
        let keychainFolder = try workspace.mkdir("home/Library/Keychains")
        let keychainFile = try TemporaryKeychain(in: keychainFolder)
        defer { keychainFile.delete() }
        let keychain = RcloneKeychain(keychain: keychainFile.url)
        let rclone = try #require(vendoredEngine(.rclone))
        let server = try workspace.mkdir("server")
        let config = try workspace.write("home/.config/rclone/rclone.conf", Data("[eski]\ntype = alias\nremote = \(server.path)\n".utf8))
        let vault = RcloneConfigVault(executable: rclone, config: config, keychain: keychain)
        try await vault.encrypt(backupDirectory: workspace.url("backups"))
        #expect(RcloneConfigFile.state(of: config) == .encrypted)
        let command = keychain.passwordCommandValue(for: config)
        let files = await keychain.keychainFiles()
        #expect(!files.isEmpty && files.allSatisfy { $0.path.hasPrefix(keychainFolder.path) })

        // İzin yok: security anahtar zincirini okuyamaz, rclone parolayı alamaz.
        let service = RcloneService(stateDirectory: workspace.url("state"))
        // rcd yapılandırmayı ilk kullanımda açar; servis bunu hemen dener ve kum havuzu hatası olarak bildirir (uygulama
        // kum havuzu olmadan çalıştırmayı önerir).
        do {
            _ = try await service.start(executable: rclone, configFile: config, passwordCommand: command,
                                        sandbox: testSandbox(workspace), onExit: { _ in })
            Issue.record("rcd anahtar zinciri izni olmadan açılmamalıydı")
        } catch EngineError.sandboxFailed(let message) {
            #expect(message.contains("password command failed"), "\(message)")
        }
        #expect(await service.isRunning == false)
        #expect(await service.client == nil)

        // Yalnızca anahtar zinciri dosyası okunabilir: rcd açılır, yapılandırmayı okur ve (yanındaki dosyalara) yazar.
        _ = try await service.start(executable: rclone, configFile: config, passwordCommand: command,
                                    sandbox: testSandbox(workspace, readable: files), onExit: { _ in })
        Self.expectSandboxedEngine(await service.pid, named: "rclone")
        let client = try #require(await service.client)
        #expect(try await client.remotes().map(\.name) == ["eski"])
        try await client.createRemote(name: "yeni", type: "alias", parameters: ["remote": server.path])
        #expect(RcloneConfigFile.state(of: config) == .encrypted)
        #expect(try await client.remotes().map(\.name).sorted() == ["eski", "yeni"])
        let sandbox = try #require(await service.sandbox)
        #expect(sandbox.executables.contains("/usr/bin/security"))
        #expect(!sandbox.allowsReading(keychainFolder.appendingPathComponent("login.keychain-db")))
        // Profil dosyasında parola ya da RPC sırrı yoktur.
        let profile = try String(contentsOf: workspace.url("sandbox-profiles/rclone.sb"), encoding: .utf8)
        #expect(!profile.contains("RCLONE_RC_PASS") && !profile.contains(command))
        await service.stop()
    }
}
