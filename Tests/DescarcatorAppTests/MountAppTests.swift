// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Finder birimleri (madde 44), oturum açınca başlatma ve yeniden bağlama (45), son bağlantı (41) ve geçmiş (52):
/// uygulama modeli, gerçek motorlar ve gerçek `rclone nfsmount` bağlamaları. Bağlamalar yalnızca testin geçici
/// klasöründe, yerel uzaklarla (`alias`, `rclone serve ftp`) ve Finder'dan gizli yapılır; her test başarısız olsa da
/// `cleanUp` birimleri kaldırır. `AppModelTests` ile aynı sırada (tek tek) çalışır.
extension AppModelTests {
    /// Testin klasöründe bir "sunucu" klasörü ve onu gösteren "yerel" bağlantısı (`alias`).
    @MainActor
    static func localServer(_ fixture: Fixture, files: [String: String] = [:], name: String = "yerel") async throws -> URL {
        let server = fixture.root.appendingPathComponent("server-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        for (path, text) in files {
            let url = server.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let client = try #require(await fixture.model.rclone.client)
        try await client.createRemote(name: name, type: "alias", parameters: ["remote": server.path])
        await fixture.model.refreshRemotes()
        return server
    }

    @Test func mountsAConnectionUploadsFromTheCacheAndUnmounts() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["Belgeler/not.txt": "merhaba\n"])
        #expect(model.canMount("yerel"))
        #expect(await model.mountNow("yerel"))
        let volume = try #require(model.volume("yerel"))
        #expect(volume.state == .mounted)
        #expect(volume.mountPoint.path == model.defaultMountRoot.appendingPathComponent("yerel").path)
        #expect(model.defaultMountRoot.lastPathComponent == "Volumes.noindex")
        let path = MountPaths.canonical(volume.mountPoint)
        #expect(model.settings.mountedVolumes["yerel"] == path)
        #expect(MountTable.entry(at: path)?.isLocalNFS == true)
        // Önbellek uygulama desteğinde (Caches değil), yalnızca sahibin erişebildiği klasörde.
        #expect(model.mountCacheDirectory.lastPathComponent == "VolumeCache.noindex")
        #expect(Self.permissions(model.mountCacheDirectory) == 0o700)
        #expect(!model.canMount("yerel"))

        // Okuma, yazma ve önbellekten yükleme.
        #expect(Self.text(volume.mountPoint.appendingPathComponent("Belgeler/not.txt")) == "merhaba\n")
        try Data("yeni\n".utf8).write(to: volume.mountPoint.appendingPathComponent("yeni.txt"))
        #expect(await model.pendingMountUploads() > 0)
        #expect(await model.waitForMountUploads(timeout: 60))
        #expect(Self.text(server.appendingPathComponent("yeni.txt")) == "yeni\n")
        await model.refresh()
        #expect(model.volume("yerel")?.pendingUploads == 0)

        // Bağlıyken bağlantının adı değiştirilemez, bağlantı silinemez (önce birim kaldırılır).
        await #expect(throws: ConnectionChangeError.mounted) {
            try await model.saveConnection(ConnectionDraft(name: "yeni-ad"), mode: .edit(name: "yerel", section: ["type": "alias"]))
        }
        model.requestRemoveConnection("yerel")
        #expect(model.alert?.message == model.settings.t(.connectionMounted) && model.alert?.action == nil)
        model.alert = nil

        // Kullanımdaki birim sormadan kaldırılmaz; "Zorla Kaldır" kaldırır.
        let handle = try FileHandle(forReadingFrom: volume.mountPoint.appendingPathComponent("Belgeler/not.txt"))
        model.requestUnmount("yerel")
        #expect(await waitUntil(model, timeout: 30) { model.alert != nil })
        #expect(model.alert?.title == model.settings.t(.unmountBusyTitle, "yerel"))
        #expect(model.volume("yerel")?.state == .mounted)
        let force = try #require(model.alert?.action)
        model.alert = nil
        force()
        #expect(await waitUntil(model, timeout: 30) { model.volume("yerel") == nil })
        try? handle.close()
        #expect(MountTable.entry(at: path) == nil)
        #expect(model.settings.mountedVolumes["yerel"] == nil)
        // Boş bağlama klasörü silinir.
        #expect(!FileManager.default.fileExists(atPath: volume.mountPoint.path))
        #expect(model.canMount("yerel"))
    }

    /// Kaldırmadan önce bekleyen yüklemeler sorulur: "Yüklemeler Bitince Kaldır" önce yükler, sonra kaldırır.
    @Test func unmountWaitsForPendingUploadsWhenAsked() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        model.mountWriteBackSeconds = 600
        await model.launch()
        let server = try await Self.localServer(fixture)
        #expect(await model.mountNow("yerel"))
        let point = try #require(model.volume("yerel")?.mountPoint)
        try Data("bekleyen\n".utf8).write(to: point.appendingPathComponent("bekleyen.txt"))
        #expect(await waitUntil(model, timeout: 15) { (model.volume("yerel")?.pendingUploads ?? 0) > 0 })
        model.requestUnmount("yerel")
        #expect(await waitUntil(model, timeout: 15) { model.alert != nil })
        #expect(model.alert?.title == model.settings.t(.unmountPendingTitle, model.volume("yerel")?.pendingUploads ?? 0))
        let wait = try #require(model.alert?.action)
        model.alert = nil
        wait()
        #expect(await waitUntil(model, timeout: 60) { model.volume("yerel") == nil })
        #expect(Self.text(server.appendingPathComponent("bekleyen.txt")) == "bekleyen\n")
        #expect(MountTable.entry(at: MountPaths.canonical(point)) == nil)
    }

    /// Çıkış: bekleyen yükleme beklenirse sunucuya ulaşır; "Şimdi Çık" denirse önbellekte kalır, birim çıkışta
    /// kaldırılır ve açılışta yeniden bağlanınca yüklenir (veri kaybolmaz).
    @Test func quitKeepsPendingWritesAndTheNextLaunchRemountsAndUploadsThem() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        model.mountWriteBackSeconds = 600
        await model.launch()
        let server = try await Self.localServer(fixture)
        #expect(await model.mountNow("yerel"))
        #expect(model.hasMountedVolumes)
        let point = try #require(model.volume("yerel")?.mountPoint)
        let path = MountPaths.canonical(point)
        let pid = try #require(await model.mountServices["yerel"]?.pid)

        // Bekle ve çık: kuyruk hemen yüklenir (600 sn beklenmez).
        try Data("birinci\n".utf8).write(to: point.appendingPathComponent("birinci.txt"))
        #expect(await model.pendingMountUploads() > 0)
        #expect(model.quitPendingUploads > 0)
        #expect(await model.waitForMountUploads(timeout: 60))
        #expect(model.quitPendingUploads == 0)
        #expect(Self.text(server.appendingPathComponent("birinci.txt")) == "birinci\n")

        // "Şimdi Çık": bekleyen yükleme önbellekte kalır.
        try Data("ikinci\n".utf8).write(to: point.appendingPathComponent("ikinci.txt"))
        #expect(await model.pendingMountUploads() > 0)
        await fixture.shutdown()
        #expect(MountTable.entry(at: path) == nil)
        #expect(kill(pid, 0) != 0)
        #expect(model.volumes.isEmpty)
        #expect(Self.text(server.appendingPathComponent("ikinci.txt")) == nil)
        // Açılışta yeniden bağlanacaklar listesi korunur.
        #expect(model.settings.mountedVolumes["yerel"] == path)

        let reopened = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(reopened.model.volume("yerel")?.state == .mounted)
        #expect(MountTable.entry(at: path) != nil)
        let uploaded = await waitUntil(reopened.model, timeout: 60) { Self.text(server.appendingPathComponent("ikinci.txt")) == "ikinci\n" }
        #expect(uploaded)

        // Ayar kapalıysa açılışta bağlanmaz (liste korunur).
        await reopened.shutdown()
        let third = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await third.cleanUp() }
        third.settings.remountAtLaunch = false
        await third.model.launch()
        #expect(third.model.volumes.isEmpty)
        #expect(MountTable.entry(at: path) == nil)
        #expect(third.settings.mountedVolumes["yerel"] == path)
    }

    /// Birimin rclone'u ölünce (SIGKILL) bağlama ölü kalır (Finder askıda kalırdı): uygulama bunu fark eder, birimi süre
    /// sınırı içinde zorla kaldırır, kullanıcıya söyler ve birimi "bağlanamadı" olarak gösterir (Yeniden Bağla).
    @Test func unexpectedExitIsRecoveredAndReported() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture)
        #expect(await model.mountNow("yerel"))
        let path = MountPaths.canonical(try #require(model.volume("yerel")?.mountPoint))
        let pid = try #require(await model.mountServices["yerel"]?.pid)
        let started = Date()
        #expect(kill(pid, SIGKILL) == 0)
        let recovered = await waitUntil(model, timeout: 40) { model.volume("yerel")?.isFailed == true && model.alert != nil }
        #expect(recovered)
        #expect(Date().timeIntervalSince(started) < 40)
        #expect(MountTable.entry(at: path) == nil)
        #expect(model.alert?.title == model.settings.t(.volumeStoppedTitle, "yerel"))
        // Açılışta yeniden bağlanacaklar listesinde kalır; "Yeniden Bağla" çalışır.
        #expect(model.settings.mountedVolumes["yerel"] != nil)
        #expect(model.canMount("yerel"))
        #expect(await model.mountNow("yerel"))
        #expect(model.volume("yerel")?.state == .mounted)
        await model.unmount("yerel", force: false)
        #expect(model.volume("yerel") == nil && model.settings.mountedVolumes["yerel"] == nil)
    }

    /// Finder'dan çıkarılan birim (umount) listeden ve açılışta bağlanacaklardan çıkar.
    @Test func volumeEjectedInFinderIsForgotten() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        _ = try await Self.localServer(fixture)
        #expect(await model.mountNow("yerel"))
        let path = MountPaths.canonical(try #require(model.volume("yerel")?.mountPoint))
        #expect(await MountRecovery.unmount(path) == .unmounted)
        #expect(await waitUntil(model, timeout: 30) { model.volume("yerel") == nil })
        #expect(model.settings.mountedVolumes["yerel"] == nil)
        #expect(model.alert == nil)
    }

    /// Önceki oturumdan kalan ölü birim (rclone'u ölmüş) açılışta, motorlar başlarken zorla kaldırılır ve söylenir.
    @Test func staleMountFromAnEarlierSessionIsRecoveredAtLaunch() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let server = fixture.root.appendingPathComponent("eski-sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let config = fixture.root.appendingPathComponent("eski.conf")
        try Data("[eski]\ntype = alias\nremote = \(server.path)\n".utf8).write(to: config)
        let point = model.defaultMountRoot.appendingPathComponent("eski", isDirectory: true)
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        let old = RcloneMount(remote: "eski:", mountPoint: point)
        try await old.start(executable: try #require(vendoredEngine(.rclone)), configFile: config, passwordCommand: nil,
                            options: MountOptions(cacheDirectory: fixture.root.appendingPathComponent("eski-cache"), browsable: false),
                            onExit: { _, _ in })
        let pid = try #require(await old.pid)
        #expect(kill(pid, SIGKILL) == 0)
        #expect(await waitUntil(model, timeout: 10) { kill(pid, 0) != 0 })
        #expect(MountTable.entry(at: old.mountPath) != nil)

        let started = Date()
        await model.launch()
        #expect(Date().timeIntervalSince(started) < 60)
        #expect(MountTable.entry(at: old.mountPath) == nil)
        #expect(model.alert?.title == model.settings.t(.staleRecoveredTitle))
        #expect(model.alert?.message.contains("eski") == true)
        #expect(!FileManager.default.fileExists(atPath: point.path))
    }

    /// FTP'de aynı boyutlu değişiklik (reflexion 18'deki tuzak) birimden sunucuya ulaşır: VFS önbelleği dosyayı eşitlik
    /// denetimi yapmadan yükler.
    @Test func sameSizeEditThroughAnFTPVolumeReachesTheServer() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let (served, remote) = try await Self.hosting(fixture, files: ["public_html/index.php": "<?php echo 1; ?>\n"])
        #expect(await model.mountNow(remote))
        let point = try #require(model.volume(remote)?.mountPoint)
        let file = point.appendingPathComponent("public_html/index.php")
        #expect(Self.text(file) == "<?php echo 1; ?>\n")
        try Data("<?php echo 2; ?>\n".utf8).write(to: file)
        #expect(await model.waitForMountUploads(timeout: 60))
        #expect(Self.text(served.appendingPathComponent("public_html/index.php")) == "<?php echo 2; ?>\n")
        await model.unmount(remote, force: false)
        #expect(model.volume(remote) == nil)
    }
}
