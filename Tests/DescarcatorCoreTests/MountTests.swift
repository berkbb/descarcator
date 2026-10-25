// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// `rclone nfsmount` ile Finder birimleri (madde 44): komut satırı, bağlama tablosu, kuyruk biçimi ve gerçek bağlamalar.
/// Gerçek bağlamalar yalnızca geçici klasörlerde, yerel bir uzakla ve Finder'dan gizli (`-o nobrowse`) yapılır; her test
/// başarısız olsa da bağlamayı kaldırır. Testler bağlama noktasına yalnızca canlı bağlamada dokunur; ölü bağlama
/// yalnızca `getfsstat` ile denetlenir (bağlama noktasına dokunmak süreci askıda bırakırdı).
@Suite struct MountModelTests {
    @Test func mountArgumentsStayLocalAndCarryNoSecret() {
        let options = MountOptions(readOnly: false, cacheDirectory: URL(fileURLWithPath: "/tmp/cache"), cacheMaxAgeDays: 30,
                                   cacheMaxSizeGB: 10, browsable: true)
        let command = "/usr/bin/security find-generic-password -s svc -a \"/Users/me/.config/rclone/rclone.conf\" -w"
        let arguments = RcloneMountCommand.arguments(remote: "ev-nas:", mountPoint: URL(fileURLWithPath: "/tmp/Volumes.noindex/ev-nas"),
                                                     configFile: URL(fileURLWithPath: "/tmp/rclone.conf"), passwordCommand: command,
                                                     rcPort: 50123, options: options)
        #expect(Array(arguments.prefix(3)) == ["nfsmount", "ev-nas:", "/tmp/Volumes.noindex/ev-nas"])
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        // NFS sunucusu ve denetim kanalı yalnızca 127.0.0.1'de.
        #expect(value("--addr") == "127.0.0.1:0")
        #expect(value("--rc-addr") == "127.0.0.1:50123")
        #expect(arguments.contains("--rc"))
        #expect(value("--config") == "/tmp/rclone.conf")
        #expect(value("--password-command") == command)
        #expect(value("--cache-dir") == "/tmp/cache")
        #expect(value("--vfs-cache-mode") == "full")
        #expect(value("--vfs-cache-max-age") == "720h")
        #expect(value("--vfs-cache-max-size") == "10G")
        // macOS'in NFS istemcisi kilitleri yerelde tutmalı (yoksa öznitelikli dosyalar kopyalanamaz).
        #expect(value("-o") == "locallocks")
        #expect(value("--log-level") == "NOTICE")
        // Gizli bilgi ve kendini ayıran ya da yalnızca FUSE'ta işleyen seçenekler yok.
        for forbidden in ["--rc-pass", "--rc-user", "--rc-no-auth", "DEBUG", "soft", "--noappledouble", "--noapplexattr", "--volname",
                          "--read-only", "nobrowse", "--allow-other"] {
            #expect(!arguments.contains(forbidden), "\(forbidden)")
        }
        #expect(!arguments.contains { $0.hasPrefix("deadtimeout") })

        var readOnly = options
        readOnly.readOnly = true
        readOnly.cacheMaxSizeGB = 0
        readOnly.browsable = false
        readOnly.writeBackSeconds = 60
        readOnly.cacheMaxAgeDays = 0
        let other = RcloneMountCommand.arguments(remote: "a:", mountPoint: URL(fileURLWithPath: "/tmp/a"), configFile: URL(fileURLWithPath: "/c"),
                                                 passwordCommand: nil, rcPort: 1, options: readOnly)
        #expect(other.contains("--read-only") && other.contains("rdonly") && other.contains("nobrowse"))
        #expect(!other.contains("--vfs-cache-max-size") && !other.contains("--password-command"))
        #expect(other[other.firstIndex(of: "--vfs-write-back")! + 1] == "60s")
        // Yazma gecikmesi hep verilir (10 sn): yüklenmeyecek adlar yükleme başlamadan alıkonur.
        #expect(value("--vfs-write-back") == "10s")
        // Gün sınırın altına inmez.
        #expect(other[other.firstIndex(of: "--vfs-cache-max-age")! + 1] == "24h")
    }

    /// rclone v1.75.2'nin `vfs/queue` yanıtı (gerçek çıktıdan): bekleyen, yüklenen ve başarısız denemeli öğeler.
    @Test func vfsQueueParsesRcloneOutput() throws {
        let body = #"""
        {"queue": [{"name": "locked/._fail.txt","id": 4,"size": 4096,"expiry": 114.954627167,"tries": 1,"delay": 120,"uploading": false},
                   {"name": "locked/fail.txt","id": 3,"size": 10,"expiry": -0.5,"tries": 0,"delay": 5,"uploading": true},
                   {"name": "q.txt","id": 1,"size": 7,"expiry": 58.962827542,"tries": 0,"delay": 60,"uploading": false}]}
        """#
        let items = RcloneClient.queueItems(try JSONValue.decode(Data(body.utf8)))
        #expect(items.count == 3)
        #expect(items[0] == VFSQueueItem(name: "locked/._fail.txt", id: 4, size: 4096, expiry: 114.954627167, tries: 1, uploading: false,
                                         delay: 120))
        // Bu kuyruğun yazma gecikmesi 60 sn: ilk öğe bir kez başarısız oldu (bekleme ikiye katlandı), henüz bildirilmez.
        #expect(items[0].failedAttempts(writeBack: 60) == 1 && !items[0].isFailing(writeBack: 60))
        #expect(items[1].failedAttempts(writeBack: 60) == 0 && items[2].failedAttempts(writeBack: 60) == 0)
        #expect(items[1].uploading && items[2].expiry > 0)
        #expect(RcloneClient.queueItems(try JSONValue.decode(Data(#"{"queue": []}"#.utf8))).isEmpty)
    }

    /// Yalnızca art arda başarısız denemeler hata sayılır (reflexion 30). rclone `tries`'ı denemenin başında artırır:
    /// OneDrive'a yüklenmekte olan "test.rtf" `tries: 1` ile görünüyordu ve "yüklenemedi" diye bildirildi; oysa yükleme
    /// birkaç saniye sonra başarıyla bitti. Öğeler rclone v1.75.2'nin gerçek `vfs/queue` çıktısından.
    @Test func onlyRepeatedFailedAttemptsAreReported() throws {
        func item(_ json: String) throws -> VFSQueueItem {
            try #require(RcloneClient.queueItems(try JSONValue.decode(Data(("{\"queue\": [" + json + "]}").utf8))).first)
        }
        // İlk deneme sürüyor (yükleme ilerliyor).
        let running = try item(#"{"name": "test.rtf", "id": 1, "size": 391, "expiry": -0.3, "tries": 1, "delay": 5, "uploading": true}"#)
        #expect(running.failedAttempts(writeBack: 5) == 0 && !running.isFailing(writeBack: 5))
        // Yükleme sürerken adı değişti ya da yeniden kaydedildi: rclone "upload canceled" ile yeniden sıraya koydu.
        let canceled = try item(#"{"name": "b.bin", "id": 7, "size": 12000000, "expiry": 4.7, "tries": 1, "delay": 5, "uploading": false}"#)
        #expect(canceled.failedAttempts(writeBack: 5) == 0)
        // İkinci deneme sürüyor (ilki iptal edilmişti).
        let retrying = try item(#"{"name": "b.bin", "id": 7, "size": 12000000, "expiry": -0.0, "tries": 2, "delay": 5, "uploading": true}"#)
        #expect(retrying.failedAttempts(writeBack: 5) == 0)
        // Yazmayı reddeden sunucu (yazma gecikmesi 1 sn): bekleme 2, 4, 8, 16 sn.
        let delays: [(tries: Int, delay: Int, failures: Int)] = [(1, 2, 1), (2, 4, 2), (3, 8, 3), (4, 16, 4)]
        for (tries, delay, failures) in delays {
            let failed = try item(#"{"name": "._big.bin", "id": 2, "size": 4096, "expiry": 1.8, "tries": "#
                                  + String(tries) + #", "delay": "# + String(delay) + #", "uploading": false}"#)
            #expect(failed.failedAttempts(writeBack: 1) == failures, "\(tries) \(delay)")
            #expect(failed.isFailing(writeBack: 1) == (failures >= VFSQueueItem.reportedFailureAttempts))
        }
        // Üç başarısızlıktan sonra dördüncü deneme sürüyor: bekleme deneme bitene kadar değişmez, hata sürer.
        let againRunning = try item(#"{"name": "a", "id": 3, "size": 1, "expiry": -0.1, "tries": 4, "delay": 8, "uploading": true}"#)
        #expect(againRunning.failedAttempts(writeBack: 1) == 3 && againRunning.isFailing(writeBack: 1))
        // Bekleme 5 dakikada durur: o zaman en az o kadar deneme başarısız olmuştur.
        let capped = VFSQueueItem(name: "a", id: 3, size: 1, expiry: 200, tries: 9, uploading: false, delay: 300)
        #expect(capped.failedAttempts(writeBack: 10) == 5 && capped.isFailing(writeBack: 10))
        // Yazma gecikmesi sınırdan uzun (testler 600 sn verir): sınırdaki bekleme en az bir başarısızlıktır.
        #expect(capped.failedAttempts(writeBack: 600) == 1)
        // Hatadan sonra dosya yeniden kaydedildi: bekleme yazma gecikmesine döndü, yeni bir başarısızlığa kadar hata yok.
        let saved = VFSQueueItem(name: "a", id: 3, size: 1, expiry: 5, tries: 4, uploading: false, delay: 5)
        #expect(saved.failedAttempts(writeBack: 5) == 0)
        // `delay` alanı olmayan yanıt hiçbir şeyi hata saymaz.
        let old = try item(#"{"name": "a", "id": 3, "size": 1, "expiry": 5, "tries": 3, "uploading": false}"#)
        #expect(old.failedAttempts(writeBack: 5) == 0)
    }

    /// Birimlerden yüklenmeyen adlar (kullanıcının kararı): her derinlikte; engelli klasörün içindeki her şey.
    @Test func uploadFilterBlocksMetadataAndLockNamesOnly() {
        let blocked = [
            "._test.rtf", "Belgeler/._not.txt", "._", ".DS_Store", "Belgeler/.DS_Store", "Belgeler/.ds_store",
            ".Spotlight-V100/Store-V2/x", ".Trashes/501/silinen.txt", ".fseventsd/0000001", ".TemporaryItems/folders.501/taslak.rtf",
            ".apdisk", ".VolumeIcon.icns", ".DocumentRevisions-V100/PerUID/x", ".com.apple.timemachine.donotpresent",
            "~$Belge.docx", "Raporlar/~$Sunum.pptx", "$RECYCLE.BIN/S-1-5/desktop.ini", "$x", "a/._b/c.txt",
        ]
        for path in blocked {
            #expect(VolumeUploadFilter.blocks(path, allDotNames: false), "\(path)")
            #expect(VolumeUploadFilter.blocks(path, allDotNames: true), "\(path)")
        }
        // Web sunucularının dosyaları varsayılan olarak yüklenir; "." ile başlayan her ad yalnızca ayar açıkken engellenir.
        let dotNames = [".htaccess", "public_html/.htaccess", ".well-known/acme-challenge/belirteç", ".user.ini", ".env", ".git/config"]
        for path in dotNames {
            #expect(!VolumeUploadFilter.blocks(path, allDotNames: false), "\(path)")
            #expect(VolumeUploadFilter.blocks(path, allDotNames: true), "\(path)")
        }
        let allowed = [
            "test.rtf", "(A Document Being Saved By TextEdit)/test.rtf", "Belge~$.docx", "a$b.txt", "fiyat $5.txt", "Klasör/not.txt",
            "_x.txt", "DS_Store",
        ]
        for path in allowed {
            #expect(!VolumeUploadFilter.blocks(path, allDotNames: false), "\(path)")
            #expect(!VolumeUploadFilter.blocks(path, allDotNames: true), "\(path)")
        }
    }

    /// Bildirimdeki neden, dosyanın kendi son başarısız denemesinden okunur (`core/stats` → `lastError` tektir ve
    /// iptal edilen bir yüklemenin "context canceled"ı orada kalır). Çıktı rclone v1.75.2'nin gerçek günlüğünden.
    @Test func uploadErrorsAreReadFromTheMountOutputPerFile() {
        let lines = [
            "2026/10/25 14:30:30 NOTICE: a.bin.2de33d34.partial: Removing partially written file on error: context canceled",
            "2026/10/25 14:30:30 ERROR : a.bin: Failed to copy: context canceled",
            "2026/10/25 14:36:27 ERROR : ._big.bin: Failed to copy: update stor: 1 error occurred:",
            "\t* 450 \"error during transfer: Read only file system\"",
            "",
            "2026/10/25 14:36:27 ERROR : ._big.bin: vfs cache: failed to upload try #2, will retry in 4s: vfs cache: failed to transfer "
                + "file from cache to remote: update stor: 1 error occurred:",
            "\t* 450 \"error during transfer: Read only file system\"",
            "",
            "2026/10/25 14:36:41 ERROR : Belgeler/not 1.txt: vfs cache: failed to upload try #4, will retry in 16s: couldn't connect: "
                + "dial tcp 127.0.0.1:1: connect: connection refused",
            "2026/10/25 14:36:42 ERROR : ._big.bin: vfs cache: failed to upload try #3, will retry in 8s: vfs cache: failed to transfer "
                + "file from cache to remote: quota exceeded",
            "2026/10/25 14:36:43 NOTICE: Serving remote control on http://127.0.0.1:51832/",
        ]
        let output = lines.joined(separator: "\n")
        #expect(MountUploadLog.lastError(for: "._big.bin", in: output) == "quota exceeded")
        #expect(MountUploadLog.lastError(for: "Belgeler/not 1.txt", in: output)
                == "couldn't connect: dial tcp 127.0.0.1:1: connect: connection refused")
        // Aynı adla biten başka dosyalar ve iptal edilen yüklemeler karışmaz.
        #expect(MountUploadLog.lastError(for: "big.bin", in: output) == nil)
        #expect(MountUploadLog.lastError(for: "not 1.txt", in: output) == nil)
        #expect(MountUploadLog.lastError(for: "a.bin", in: output) == nil)
        // Birkaç satıra yayılan hata tek satırda birleşir.
        let multiline = lines.prefix(8).joined(separator: "\n")
        #expect(MountUploadLog.lastError(for: "._big.bin", in: multiline)
                == "update stor: 1 error occurred: * 450 \"error during transfer: Read only file system\"")
    }

    /// Yalnızca Descarcator'ın bağlamaları: rclone'un yerel NFS sunucusu, bu kullanıcı, bağlama klasörü ya da kayıtlı yol.
    @Test func mountTableKeepsOnlyOwnLocalNFSMounts() {
        let uid: uid_t = 501
        let root = "/Users/me/Library/Application Support/Descarcator/Volumes.noindex"
        let entries = [
            MountEntry(path: root + "/ev-nas", source: "localhost:/", type: "nfs", owner: uid),
            // Unicode biçimi farklı yazılmış ad (NFD) da aynı köktedir.
            MountEntry(path: root + "/Bulu\u{0308}t", source: "localhost:/", type: "nfs", owner: uid),
            MountEntry(path: root + "/başkası", source: "localhost:/", type: "nfs", owner: 502),
            MountEntry(path: root + "/smb", source: "//me@nas/share", type: "smbfs", owner: uid),
            MountEntry(path: root + "/uzak-nfs", source: "nas.local:/export", type: "nfs", owner: uid),
            MountEntry(path: "/Volumes/Data", source: "/dev/disk3s5", type: "apfs", owner: 0),
            MountEntry(path: "/Users/me/elle-bağlanan", source: "localhost:/", type: "nfs", owner: uid),
            MountEntry(path: "/Users/me/eski-klasör/drive", source: "127.0.0.1:/", type: "nfs", owner: uid),
            // Kökün kendisi ve benzer adlı kardeş klasör kökün içinde sayılmaz.
            MountEntry(path: root, source: "localhost:/", type: "nfs", owner: uid),
            MountEntry(path: root + "-başka/x", source: "localhost:/", type: "nfs", owner: uid),
        ]
        let ours = MountTable.ours(in: entries, roots: [root + "/"], points: ["/Users/me/eski-klasör/drive/"], uid: uid)
        #expect(ours.map(\.path) == [root + "/ev-nas", root + "/Bulu\u{0308}t", "/Users/me/eski-klasör/drive"])
        // Tabloda ayrık (NFD) yazılmış ad, bileşik (NFC) adla da bulunur.
        #expect(MountTable.entry(at: root + "/Bul\u{00FC}t", in: entries) != nil)
        #expect(MountTable.entry(at: root + "/ev-nas/", in: entries)?.path == root + "/ev-nas")
        #expect(MountTable.entry(at: root + "/yok", in: entries) == nil)
        // Kök boş ya da "/" ise hiçbir şey eşleşmez.
        #expect(MountTable.ours(in: entries, roots: ["/", ""], points: [], uid: uid).isEmpty)
    }

    @Test func mountPathsResolveTheParentOnly() throws {
        let workspace = try Workspace("MountPaths")
        let root = try workspace.mkdir("Volumes.noindex")
        // Bağlama noktasının kendisi yoktur (ya da ölü bir bağlamadır): yalnızca üst klasör çözülür.
        let point = root.appendingPathComponent("yok")
        #expect(MountPaths.canonical(point) == MountPaths.canonicalRoot(root) + "/yok")
        #expect(MountPaths.key("/a/b/") == "/a/b")
        #expect(MountPaths.key("/a/\u{00E7}") == MountPaths.key("/a/c\u{0327}"))
    }
}

/// Gerçek `rclone nfsmount` bağlamaları (sudo, macFUSE ya da çekirdek uzantısı gerekmez).
@Suite(.serialized) struct LiveMountTests {
    /// Geçici klasörde bir sunucu klasörü, onu `alias` uzağıyla gösteren yapılandırma ve bağlama kökü.
    struct Setup {
        let workspace: Workspace
        let server: URL
        let config: URL
        let root: URL
        let cache: URL

        init(_ name: String) throws {
            workspace = try Workspace(name)
            server = try workspace.mkdir("server")
            root = try workspace.mkdir("Volumes.noindex")
            cache = try workspace.mkdir("cache")
            config = try workspace.write("rclone.conf", Data("[yerel]\ntype = alias\nremote = \(server.path)\n".utf8))
        }

        func mount(_ name: String = "yerel") -> RcloneMount {
            let point = root.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
            return RcloneMount(remote: "yerel:", mountPoint: point)
        }

        func options(readOnly: Bool = false, writeBack: Int? = nil) -> MountOptions {
            MountOptions(readOnly: readOnly, cacheDirectory: cache, cacheMaxAgeDays: 30, cacheMaxSizeGB: 10, browsable: false,
                         writeBackSeconds: writeBack)
        }

        /// Kum havuzu (madde 1): yerel "sunucu" klasörü yazılabilir (gerçek bir sunucunun yerine geçer).
        var sandbox: SandboxSetup { testSandbox(workspace, writable: [server]) }

        /// Test başarısız olsa da: bağlama kaldırılır, süreç durur, kökteki her şey zorla kaldırılır.
        func cleanUp(_ mount: RcloneMount) async {
            _ = await mount.unmount(force: true)
            _ = await MountRecovery.recoverStale(roots: [root], points: [])
        }
    }

    static var available: Bool { vendoredEngine(.rclone) != nil }

    private static func nfsParameters(of path: String) async throws -> String {
        let output = try await OneShot.run(URL(fileURLWithPath: "/usr/bin/nfsstat"), arguments: ["-m"], timeout: 15)
        let lines = output.text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix(path + " from") }) else { return "" }
        return lines[start...].prefix(6).first { $0.contains("NFS parameters") } ?? ""
    }

    private static func listeningAddresses(of pid: Int32) async throws -> [String] {
        let output = try await OneShot.run(URL(fileURLWithPath: "/usr/sbin/lsof"),
                                           arguments: ["-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:LISTEN"], timeout: 15)
        return output.text.split(separator: "\n").dropFirst().compactMap { line in
            line.split(separator: " ").first { $0.contains(":") && $0.contains(".") }.map(String.init)
        }
    }

    /// Birim kendi kum havuzunda (madde 1): `mount`/`mount_nfs` çalışır ve yalnızca kendi bağlama noktasında bağlar.
    /// Aynı profille başka bir noktaya bağlamak "Operation not permitted" ile biter; kişisel veri okunamaz.
    @Test(.enabled(if: available), .timeLimit(.minutes(3)))
    func mountRunsInItsSandboxAndMountsOnlyAtItsOwnPoint() async throws {
        let setup = try Setup("MountSandbox")
        let mount = setup.mount()
        defer { await setup.cleanUp(mount) }
        let rclone = try #require(vendoredEngine(.rclone))
        try await mount.start(executable: rclone, configFile: setup.config, passwordCommand: nil, options: setup.options(),
                              sandbox: setup.sandbox, onExit: { _, _ in })
        let pid = try #require(await mount.pid)
        #expect(isSandboxed(pid) && processName(pid) == "rclone")
        #expect(ChildProcessGuard.registeredPIDs.contains(pid))
        let sandbox = try #require(await mount.sandbox)
        #expect(sandbox.mountPoints == [EngineSandbox.resolved(mount.mountPoint).path])
        #expect(sandbox.executables.contains("/sbin/mount_nfs") && !sandbox.executables.contains("/usr/bin/security"))
        try Data("kum havuzu\n".utf8).write(to: mount.mountPoint.appendingPathComponent("yeni.txt"))
        #expect(try String(contentsOf: mount.mountPoint.appendingPathComponent("yeni.txt"), encoding: .utf8) == "kum havuzu\n")

        // Aynı profil dosyasıyla başka bir noktaya bağlanamaz.
        let other = setup.root.appendingPathComponent("baska")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let profile = setup.sandbox.profileURL("mount-yerel")
        let stray = EngineProcess(executableURL: rclone, arguments: RcloneMountCommand.arguments(
            remote: "yerel:", mountPoint: other, configFile: setup.config, passwordCommand: nil, rcPort: try #require(LoopbackPort.free()),
            options: MountOptions(cacheDirectory: setup.cache, browsable: false)
        ), environment: EngineProcess.baseEnvironment(extra: ["RCLONE_RC_USER": "u", "RCLONE_RC_PASS": Secret.token()]), sandboxProfile: profile)
        try stray.start()
        #expect(await stray.waitUntilExit(timeout: 30))
        #expect(MountTable.entry(at: MountPaths.canonical(other)) == nil)
        #expect(stray.outputTail.contains("Operation not permitted"), "\(stray.outputTail)")
        if MountTable.entry(at: MountPaths.canonical(other)) != nil { await MountRecovery.forceUnmount(MountPaths.canonical(other)) }

        // Kişisel veri okunamaz (sahte ev klasörü).
        try setup.workspace.write("home/.ssh/id_test", Data("gizli".utf8))
        #expect(!sandbox.allowsReading(setup.workspace.url("home/.ssh/id_test")))
        #expect(await mount.unmount(force: false) == .unmounted)
    }

    @Test(.enabled(if: available), .timeLimit(.minutes(3)))
    func mountWritesReadsCopiesWithAttributesAndUnmounts() async throws {
        let setup = try Setup("MountLive")
        let mount = setup.mount()
        defer { await setup.cleanUp(mount) }
        try await mount.start(executable: try #require(vendoredEngine(.rclone)), configFile: setup.config, passwordCommand: nil,
                              options: setup.options(), sandbox: setup.sandbox, onExit: { _, _ in })
        let entry = try #require(MountTable.entry(at: mount.mountPath))
        #expect(entry.isLocalNFS && entry.owner == getuid())
        #expect(MountTable.ours(in: MountTable.entries(), roots: [MountPaths.canonicalRoot(setup.root)], points: []).map(\.path) == [entry.path])

        // NFS sunucusu ve denetim kanalı yalnızca 127.0.0.1'de; yerel kilitler açık.
        let pid = try #require(await mount.pid)
        let addresses = try await Self.listeningAddresses(of: pid)
        #expect(addresses.count == 2)
        #expect(addresses.allSatisfy { $0.hasPrefix("127.0.0.1:") }, "\(addresses)")
        let parameters = try await Self.nfsParameters(of: mount.mountPath)
        #expect(parameters.contains("locallocks"), "\(parameters)")
        #expect(parameters.contains("tcp") && !parameters.contains("soft") && !parameters.contains("deadtimeout"))

        // Önbellek seçenekleri rclone'a ulaştı (vfs/stats).
        let client = try #require(await mount.client)
        let stats = try await client.call("vfs/stats")
        #expect(stats["opt"]?["CacheMode"]?.int == 3)
        let maxAge: Int64 = 30 * 24 * 3600 * 1_000_000_000
        let maxSize: Int64 = 10 << 30
        #expect(stats["opt"]?["CacheMaxAge"]?.int64 == maxAge)
        #expect(stats["opt"]?["CacheMaxSize"]?.int64 == maxSize)
        #expect(stats["opt"]?["ReadOnly"]?.bool == false)

        // Yazma, okuma ve karantina öznitelikli bir dosyanın `cp` ile kopyalanması (locallocks olmadan boş dosya kalırdı).
        let payload = pseudoRandomData(count: 300_000)
        try payload.write(to: mount.mountPoint.appendingPathComponent("veri.bin"))
        #expect(try Data(contentsOf: mount.mountPoint.appendingPathComponent("veri.bin")) == payload)
        let source = try setup.workspace.write("karantinali.txt", Data("öznitelikli içerik\n".utf8))
        let marked = try await OneShot.run(URL(fileURLWithPath: "/usr/bin/xattr"),
                                           arguments: ["-w", "com.apple.quarantine", "0081;00000000;Test;", source.path], timeout: 15)
        #expect(marked.exitCode == 0)
        let copy = try await OneShot.run(URL(fileURLWithPath: "/bin/cp"), arguments: [source.path, mount.mountPoint.appendingPathComponent("kopya.txt").path],
                                         timeout: 30)
        #expect(copy.exitCode == 0, "\(copy.text)")
        // Yüklenecekler (kopyanın "._kopya.txt"i alıkonur, sayılmaz).
        let uploaded = await eventually(timeout: 60) {
            let queue = (try? await mount.uploads()) ?? [VFSQueueItem(name: "?", id: 0, size: 0, expiry: 0, tries: 0, uploading: true)]
            await client.uploadNow(queue)
            return queue.isEmpty
        }
        #expect(uploaded)
        #expect(try Data(contentsOf: setup.server.appendingPathComponent("veri.bin")) == payload)
        #expect(try String(contentsOf: setup.server.appendingPathComponent("kopya.txt"), encoding: .utf8) == "öznitelikli içerik\n")

        // Düzgün kaldırma: bağlama ve süreç gider.
        #expect(await mount.unmount(force: false) == .unmounted)
        #expect(MountTable.entry(at: mount.mountPath) == nil)
        #expect(kill(pid, 0) != 0)
    }

    @Test(.enabled(if: available), .timeLimit(.minutes(2)))
    func readOnlyVolumeRefusesWrites() async throws {
        let setup = try Setup("MountReadOnly")
        try Data("salt okunur\n".utf8).write(to: setup.server.appendingPathComponent("oku.txt"))
        let mount = setup.mount()
        defer { await setup.cleanUp(mount) }
        try await mount.start(executable: try #require(vendoredEngine(.rclone)), configFile: setup.config, passwordCommand: nil,
                              options: setup.options(readOnly: true), sandbox: setup.sandbox, onExit: { _, _ in })
        #expect(try String(contentsOf: mount.mountPoint.appendingPathComponent("oku.txt"), encoding: .utf8) == "salt okunur\n")
        #expect(throws: (any Error).self) { try Data("x".utf8).write(to: mount.mountPoint.appendingPathComponent("yeni.txt")) }
        #expect(!FileManager.default.fileExists(atPath: setup.server.appendingPathComponent("yeni.txt").path))
        let values = try mount.mountPoint.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        #expect(values.volumeIsReadOnly == true)
    }

    /// Açık dosyası olan birim sormadan kaldırılmaz; zorla kaldırma bağlamayı ve süreci bitirir.
    @Test(.enabled(if: available), .timeLimit(.minutes(2)))
    func busyVolumeIsOnlyForcedOnRequest() async throws {
        let setup = try Setup("MountBusy")
        try Data("açık\n".utf8).write(to: setup.server.appendingPathComponent("acik.txt"))
        let mount = setup.mount()
        defer { await setup.cleanUp(mount) }
        try await mount.start(executable: try #require(vendoredEngine(.rclone)), configFile: setup.config, passwordCommand: nil,
                              options: setup.options(), sandbox: setup.sandbox, onExit: { _, _ in })
        let pid = try #require(await mount.pid)
        let handle = try FileHandle(forReadingFrom: mount.mountPoint.appendingPathComponent("acik.txt"))
        #expect(await mount.unmount(force: false) == .busy)
        #expect(MountTable.entry(at: mount.mountPath) != nil)
        #expect(await mount.isRunning)
        #expect(await mount.unmount(force: true) == .unmounted)
        #expect(MountTable.entry(at: mount.mountPath) == nil)
        #expect(kill(pid, 0) != 0)
        try? handle.close()
    }

    /// rclone ölünce (SIGKILL) bağlama ölü kalır ve ona dokunan her şey (Finder dahil) askıda kalırdı. Kurtarma ölü
    /// bağlamayı yalnızca bağlama tablosundan bulur ve süre sınırı içinde zorla kaldırır; test sürecinin hiçbir adımı
    /// bağlama noktasına dokunmaz, bu yüzden askıda kalamaz.
    @Test(.enabled(if: available), .timeLimit(.minutes(2)))
    func staleMountIsRecoveredWithinTheTimeLimit() async throws {
        let setup = try Setup("MountStale")
        let mount = setup.mount()
        defer { await setup.cleanUp(mount) }
        let exited = Counter()
        try await mount.start(executable: try #require(vendoredEngine(.rclone)), configFile: setup.config, passwordCommand: nil,
                              options: setup.options(), sandbox: setup.sandbox) { _, unexpected in if unexpected { exited.increment() } }
        let pid = try #require(await mount.pid)
        #expect(kill(pid, SIGKILL) == 0)
        #expect(await eventually(timeout: 10) { kill(pid, 0) != 0 && exited.value == 1 })
        // Süreç öldü, bağlama hâlâ tabloda (ölü).
        #expect(MountTable.entry(at: mount.mountPath) != nil)
        let started = Date()
        let result = await MountRecovery.recoverStale(roots: [setup.root], points: [])
        let elapsed = Date().timeIntervalSince(started)
        #expect(result.recovered == [mount.mountPath] && result.failed.isEmpty)
        #expect(MountTable.entry(at: mount.mountPath) == nil)
        #expect(elapsed < 40, "kurtarma \(elapsed) sn sürdü")
        // Boş bağlama klasörü silinir (içinde bir şey olsaydı dokunulmazdı).
        MountRecovery.removeEmptyMountPoint(mount.mountPoint)
        #expect(!FileManager.default.fileExists(atPath: mount.mountPoint.path))
    }

    /// Birimden yüklenmeyen adlar (kullanıcının kararı, 2026-10-25): macOS'in ve uygulamaların kendileri için yazdığı
    /// dosyalar ("._", ".DS_Store", ".TemporaryItems", "~$", "$") yerel sunucuya hiç ulaşmaz; sıradan dosyalar ve
    /// ".htaccess" ulaşır. Alıkonan dosyalar birimde ve önbellekte kalır, yeniden bağlamada da yüklenmez; sunucuda zaten
    /// olan bir "._" dosyası macOS onu birimde yeniden yazsa da değişmez ve silinmez; alıkonan geçici dosya izinli bir
    /// ada taşınınca yüklenir; "." ile başlayan her adı engelleme ayarı hemen geçerli olur ve kapanınca dosya yüklenir.
    @Test(.enabled(if: available), .timeLimit(.minutes(4)))
    func metadataNamesNeverReachTheServer() async throws {
        let setup = try Setup("MountFilter")
        // Başka bir Mac'ten sunucuya gelmiş dosya ve geçerli AppleDouble'ı.
        try Data("eski\n".utf8).write(to: setup.server.appendingPathComponent("eski.txt"))
        let packed = try setup.workspace.write("eski-yerel.txt", Data("eski\n".utf8))
        #expect(setxattr(packed.path, "com.apple.metadata:kMDItemComment", "ilk", 3, 0, 0) == 0)
        let oldAppleDouble = setup.server.appendingPathComponent("._eski.txt")
        #expect(copyfile(packed.path, oldAppleDouble.path, nil, copyfile_flags_t(COPYFILE_PACK)) == 0)
        let oldAppleDoubleData = try Data(contentsOf: oldAppleDouble)

        let writeBack = 2
        let mount = setup.mount()
        defer { await setup.cleanUp(mount) }
        let executable = try #require(vendoredEngine(.rclone))
        try await mount.start(executable: executable, configFile: setup.config, passwordCommand: nil,
                              options: setup.options(writeBack: writeBack), sandbox: setup.sandbox, onExit: { _, _ in })
        let point = mount.mountPoint
        func write(_ path: String, _ text: String) throws {
            let url = point.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func onServer(_ path: String) -> Bool { FileManager.default.fileExists(atPath: setup.server.appendingPathComponent(path).path) }

        // Karantinalı dosyanın kopyası "._karantinali.txt"i de yazar (Finder'ın ve TextEdit'in kopyaları gibi).
        let source = try setup.workspace.write("karantinali.txt", Data("öznitelikli\n".utf8))
        _ = try await OneShot.run(URL(fileURLWithPath: "/usr/bin/xattr"), arguments: ["-w", "com.apple.quarantine", "0081;00000000;Test;", source.path],
                                  timeout: 15)
        let copy = try await OneShot.run(URL(fileURLWithPath: "/bin/cp"), arguments: [source.path, point.appendingPathComponent("karantinali.txt").path],
                                         timeout: 30)
        #expect(copy.exitCode == 0, "\(copy.text)")
        try write("not.txt", "not\n")
        try write(".htaccess", "Options -Indexes\n")
        try write(".DS_Store", "görünüm")
        try write("Belgeler/.DS_Store", "görünüm")
        try write("Belgeler/~$Belge.docx", "kilit")
        try write("$RECYCLE.BIN/desktop.ini", "geri dönüşüm")
        try write(".TemporaryItems/taslak.rtf", "taslak\n")
        // Sunucudaki dosyanın özniteliği değişir: macOS birimdeki "._eski.txt"i yeniden yazar.
        let comment = try await OneShot.run(URL(fileURLWithPath: "/usr/bin/xattr"),
                                            arguments: ["-w", "com.apple.metadata:kMDItemComment", "yeni yorum", point.appendingPathComponent("eski.txt").path],
                                            timeout: 15)
        #expect(comment.exitCode == 0, "\(comment.text)")
        let blocked = ["._karantinali.txt", ".DS_Store", "Belgeler/.DS_Store", "Belgeler/~$Belge.docx", "$RECYCLE.BIN/desktop.ini",
                       ".TemporaryItems/taslak.rtf"]

        let client = try #require(await mount.client)
        let uploaded = await eventually(timeout: 60) {
            let uploads = (try? await mount.uploads()) ?? [VFSQueueItem(name: "?", id: 0, size: 0, expiry: 0, tries: 0, uploading: true)]
            return uploads.isEmpty && onServer("not.txt") && onServer(".htaccess") && onServer("karantinali.txt")
        }
        #expect(uploaded)
        // Alıkonanlar kuyrukta uzun süreyle bekler: yazma gecikmesinin iki katı beklendikten sonra da sunucuda yoklar.
        let held = try await client.vfsQueue()
        for name in blocked + ["._eski.txt"] {
            #expect(held.contains { $0.name == name && $0.expiry > VolumeUploadFilter.heldThreshold }, "\(name): \(held)")
        }
        try await Task.sleep(for: .seconds(writeBack * 2 + 1))
        for name in blocked { #expect(!onServer(name), "\(name)") }
        #expect(try Data(contentsOf: oldAppleDouble) == oldAppleDoubleData)
        // Bu Mac'te kalırlar: birimde görünür, uygulamalar okuyabilir.
        #expect(FileManager.default.fileExists(atPath: point.appendingPathComponent("Belgeler/~$Belge.docx").path))
        #expect(try String(contentsOf: point.appendingPathComponent(".DS_Store"), encoding: .utf8) == "görünüm")
        #expect((try? await mount.uploads())?.isEmpty == true)

        // Alıkonan geçici dosya izinli bir ada taşınır (güvenli kayıt): yüklenir.
        try FileManager.default.moveItem(at: point.appendingPathComponent(".TemporaryItems/taslak.rtf"), to: point.appendingPathComponent("taslak.rtf"))
        #expect(await eventually(timeout: 30) {
            (try? String(contentsOf: setup.server.appendingPathComponent("taslak.rtf"), encoding: .utf8)) == "taslak\n"
        })

        // "." ile başlayan her ad: açıkken ".env" alıkonur, kapanınca yüklenir.
        await mount.setBlocksAllDotNames(true)
        try write(".env", "GIZLI=1\n")
        #expect(await eventually(timeout: 15) { (try? await client.vfsQueue())?.contains { $0.name == ".env" } == true })
        try await Task.sleep(for: .seconds(writeBack * 2 + 1))
        #expect(!onServer(".env"))
        #expect((try? await mount.uploads())?.contains { $0.name == ".env" } == false)
        await mount.setBlocksAllDotNames(false)
        #expect(await eventually(timeout: 30) { onServer(".env") })

        // Yeniden bağlama: rclone önbellekte kalanları yeniden sıraya koyar, birim onları yine alıkoyar.
        #expect(await mount.unmount(force: false) == .unmounted)
        let again = setup.mount()
        defer { await setup.cleanUp(again) }
        try await again.start(executable: executable, configFile: setup.config, passwordCommand: nil,
                              options: setup.options(writeBack: writeBack), sandbox: setup.sandbox, onExit: { _, _ in })
        let againClient = try #require(await again.client)
        #expect(await eventually(timeout: 15) {
            ((try? await againClient.vfsQueue()) ?? []).contains { $0.name == ".DS_Store" && $0.expiry > VolumeUploadFilter.heldThreshold }
        })
        try await Task.sleep(for: .seconds(writeBack * 2 + 1))
        for name in blocked where name != ".TemporaryItems/taslak.rtf" { #expect(!onServer(name), "\(name)") }
        #expect(try Data(contentsOf: oldAppleDouble) == oldAppleDoubleData)
        // Engelli klasörlerde sunucuya hiçbir dosya ulaşmadı (klasörün kendisini rclone hemen oluşturur).
        let recycled = (try? FileManager.default.contentsOfDirectory(atPath: setup.server.appendingPathComponent("$RECYCLE.BIN").path)) ?? []
        #expect(recycled.isEmpty, "\(recycled)")
    }

    /// Bekleyen bir yüklemeyle SIGTERM (çıkışta "Şimdi Çık"): rclone hemen ayırır, değişiklik önbellekte kalır ve bir
    /// sonraki bağlamada yüklenir; veri kaybolmaz.
    @Test(.enabled(if: available), .timeLimit(.minutes(3)))
    func pendingWriteSurvivesUnmountAndUploadsOnNextMount() async throws {
        let setup = try Setup("MountPending")
        let first = setup.mount()
        defer { await setup.cleanUp(first) }
        try await first.start(executable: try #require(vendoredEngine(.rclone)), configFile: setup.config, passwordCommand: nil,
                              options: setup.options(writeBack: 600), sandbox: setup.sandbox, onExit: { _, _ in })
        try Data("bekleyen değişiklik\n".utf8).write(to: first.mountPoint.appendingPathComponent("bekleyen.txt"))
        let client = try #require(await first.client)
        let queued = await eventually(timeout: 15) { ((try? await client.vfsQueue()) ?? []).contains { $0.name == "bekleyen.txt" } }
        #expect(queued)
        #expect(await first.unmount(force: true) == .unmounted)
        #expect(!FileManager.default.fileExists(atPath: setup.server.appendingPathComponent("bekleyen.txt").path))

        let second = setup.mount()
        defer { await setup.cleanUp(second) }
        try await second.start(executable: try #require(vendoredEngine(.rclone)), configFile: setup.config, passwordCommand: nil,
                               options: setup.options(writeBack: 1), sandbox: setup.sandbox, onExit: { _, _ in })
        let arrived = await eventually(timeout: 60) {
            (try? String(contentsOf: setup.server.appendingPathComponent("bekleyen.txt"), encoding: .utf8)) == "bekleyen değişiklik\n"
        }
        #expect(arrived)
    }
}
