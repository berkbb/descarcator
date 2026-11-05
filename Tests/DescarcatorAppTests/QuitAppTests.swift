// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Bağlantı kabul eden ama hiç yanıt vermeyen bir izleyici (yalnızca 127.0.0.1): yavaş ya da erişilemeyen gerçek bir
/// izleyici gibi, Transmission'ın çıkışta gönderdiği "stopped" duyurusu yanıt beklerken asılı kalır.
final class SilentTracker: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var connections: [Int32] = []
    private var stopped = false

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { _ = $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        listener = fd
        port = UInt16(bigEndian: address.sin_port)
        let thread = Thread { [weak self] in
            while let self {
                let client = accept(self.listener, nil, nil)
                guard client >= 0 else { return }
                self.lock.withLock { if self.stopped { close(client) } else { self.connections.append(client) } }
            }
        }
        thread.start()
    }

    var announceURL: String { "http://127.0.0.1:\(port)/announce" }

    func stop() {
        lock.withLock {
            stopped = true
            connections.forEach { close($0) }
            connections = []
        }
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }
}

/// Çıkış (madde 3 / reflexion 83): her motorun durma süresi gerçek motorlarla ölçülür; süren bir aria2 indirmesi ve süren
/// bir torrent varken çıkılır, motorlar yetim kalmaz, aria2.session ve Transmission'ın .resume dosyası yazılır, uygulama
/// yeniden açılınca ikisi de kaldığı yerden sürer. Torrentin izleyicisi yanıt vermez (çıkıştaki "stopped" duyurusu asılı
/// kalır). `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// rclone'un HTTP sunucusu, hız sınırıyla (indirme çıkışa kadar sürer).
    static func slowServer(_ directory: URL, bwlimit: String) async throws -> (EngineProcess, UInt16) {
        let port = try #require(LoopbackPort.free())
        let process = EngineProcess(executableURL: try #require(vendoredEngine(.rclone)),
                                    arguments: ["serve", "http", directory.path, "--addr", "127.0.0.1:\(port)", "--config", "/dev/null",
                                                "--bwlimit", bwlimit],
                                    environment: EngineProcess.baseEnvironment())
        try process.start()
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, (try? await URLSession.shared.data(from: url)) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        return (process, port)
    }

    static func pseudoRandom(count: Int, seed: UInt64) -> Data {
        var state = seed
        return Data((0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        })
    }

    @Test func quitDuringAnActiveDownloadAndTorrentResumesBothAfterRelaunch() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        try bindAppTransmissionToLoopback(fixture)
        let model = fixture.model
        await model.launch()
        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true })

        // Boştayken çıkış süresi (karşılaştırma için).
        let idle = try await Fixture()
        defer { await idle.cleanUp() }
        await idle.model.launch()
        await idle.model.prepareForTermination()
        let idleTimings = try #require(idle.model.lastQuitTimings)
        print("QUITTIMING idle \(idleTimings)")
        // Boştayken (eskiden 4 sn): aria2'nin olay döngüsü SIGTERM'i en geç 1 sn içinde görür.
        #expect(idleTimings.total < 2_500, "\(idleTimings)")
        // Bağlı bir Finder birimiyle (yerel `alias` bağlantısı, bekleyen yükleme yok).
        let withVolume = try await Fixture()
        defer { await withVolume.cleanUp() }
        await withVolume.model.launch()
        _ = try await Self.localServer(withVolume, files: ["not.txt": "merhaba\n"])
        #expect(await withVolume.model.mountNow("yerel"))
        await withVolume.model.prepareForTermination()
        let volumeTimings = try #require(withVolume.model.lastQuitTimings)
        print("QUITTIMING volume \(volumeTimings)")
        #expect(volumeTimings.volumes != nil)
        #expect(MountTable.entries().allSatisfy { !$0.path.hasPrefix(withVolume.root.path) }, "birim kaldırıldı")

        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let httpPayload = Self.pseudoRandom(count: 4_000_000, seed: 83)
        try httpPayload.write(to: www.appendingPathComponent("buyuk.bin"))
        let (server, port) = try await Self.slowServer(www, bwlimit: "150k")
        defer { Task { await server.terminate(gracePeriod: 2) } }
        let tracker = try SilentTracker()
        defer { tracker.stop() }
        let seeder = try await LocalSeeder(root: fixture.root, uploadLimit: 60_000)
        defer { Task { await seeder.stop() } }
        let torrentPayload = Self.pseudoRandom(count: 1_000_000, seed: 84)
        let torrent = makeTorrent(name: "film.bin", data: torrentPayload, announce: tracker.announceURL)
        let hash = try TorrentNameAppTests.hash(of: torrent)
        try await seeder.seed(torrent, files: [("film.bin", torrentPayload)])
        try seeder.introduce(hash, to: model)
        let torrentFile = fixture.root.appendingPathComponent("film.torrent")
        try torrent.write(to: torrentFile)
        // Önce torrent (eşe bağlanması birkaç saniye sürebilir), sonra indirme: çıkışta ikisi de sürüyor olmalı.
        #expect(await model.add([try #require(LinkClassifier.classify(torrentFile.path))], directory: fixture.downloads).isEmpty)
        let torrentID = TransferID(engine: .transmission, native: hash)
        #expect(await waitUntil(model, timeout: 60) {
            model.transfer(torrentID)?.status == .downloading && (model.transfer(torrentID)?.completedBytes ?? 0) > 50_000
        })
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/buyuk.bin"))], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model, timeout: 30) {
            let download = model.transfers.first { $0.engine == .aria2 }
            return download?.status == .downloading && (download?.completedBytes ?? 0) > 100_000
        })
        let download = try #require(model.transfers.first { $0.engine == .aria2 })
        let torrentBefore = model.transfer(torrentID)?.completedBytes ?? 0
        #expect(model.activeCount == 2)
        let pids = await [model.aria2.pid, model.transmission.pid, model.rclone.pid].compactMap { $0 }
        #expect(pids.count == 3)

        await model.prepareForTermination()
        let timings = try #require(model.lastQuitTimings)
        print("QUITTIMING active \(timings)")
        // Motorlar yetim kalmaz: süreçler bitti ve ChildProcessGuard'da kayıtlı değiller.
        for pid in pids {
            #expect(kill(pid, 0) != 0, "\(pid) hâlâ çalışıyor")
            #expect(!ChildProcessGuard.registeredPIDs.contains(pid))
        }
        // aria2 ve rclone SIGTERM'de hemen çıkar (eskiden RPC ile 4–5 sn ve 1,5 sn); Transmission yanıt vermeyen izleyiciye
        // "stopped" duyurusunu en çok `announceWait` kadar bekler, sonra ikinci SIGTERM'de çıkar (en kötü durumda SIGKILL).
        #expect(timings.aria2 < 2_000 && timings.rclone < 2_000, "\(timings)")
        #expect(timings.transmission < Int((TransmissionService.announceWait + 1.5) * 1_000), "\(timings)")
        // aria2 oturumu ve Transmission'ın kaldığı yer diske yazıldı.
        let session = try String(contentsOf: fixture.root.appendingPathComponent("support/aria2/aria2.session"), encoding: .utf8)
        #expect(session.contains("buyuk.bin"), "\(session)")
        let resume = model.transmission.configDirectory.appendingPathComponent("resume/\(hash).resume")
        #expect(FileManager.default.fileExists(atPath: resume.path))
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("buyuk.bin.aria2").path))

        // Yeniden açılış: ikisi de kaldığı yerden sürer ve biter. Gönderenin sınırı kaldırılır (test kısa sürsün).
        _ = try await seeder.client.call("session-set", ["speed-limit-up-enabled": false])
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        await second.launch()
        #expect(await waitUntil(second, timeout: 20) {
            (second.transfer(download.id)?.completedBytes ?? 0) >= download.completedBytes / 2
                && (second.transfer(torrentID)?.completedBytes ?? 0) >= torrentBefore
        }, "kaldığı yerden: aria2 \(download.completedBytes), torrent \(torrentBefore)")
        #expect(await waitUntil(second, timeout: 90) {
            second.transfer(download.id)?.status == .completed && second.transfer(torrentID)?.status == .seeding
        })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("buyuk.bin")) == httpPayload)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("film.bin")) == torrentPayload)
    }
}
