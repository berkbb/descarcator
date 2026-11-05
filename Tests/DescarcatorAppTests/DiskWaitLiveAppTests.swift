// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Uygulama testlerinin küçük disk görüntüsü (madde 67; çekirdek testlerindeki `TestDiskImage` ile aynı kurallar):
/// geçici klasörde `hdiutil create`, benzersiz adla `-nobrowse` bağlama, yalnızca bu görüntünün aygıtı çıkarılır ve
/// `cleanUp` her durumda zorla çıkarır.
final class AppTestDiskImage: @unchecked Sendable {
    let image: URL
    let name: String
    private(set) var mountPoint: URL?
    private(set) var device: String?

    /// Görüntülerin ad önekleri (`attachedTestImages`).
    static let prefixes = ["DescTest", "DescCase", "DescFAT"]

    /// - Parameter fileSystem: `hdiutil -fs` (madde 82: "ExFAT", "MS-DOS FAT32"; madde 150: "Case-sensitive APFS").
    /// - Parameter prefix: Ad öneki (`prefixes`'ten biri).
    /// Madde 495: `hdiutil create` ve `attach` yük altında saniyeler sürer; testler ana aktörde olduğundan ikisi de bir GCD
    /// iş parçacığında çalışır (eskiden çağıranın ana aktörünü, dolayısıyla süreçteki bütün ana aktör testlerini tutuyordu).
    init(in folder: URL, megabytes: Int = 20, fileSystem: String = "APFS", prefix: String = "DescTest") async throws {
        name = "\(prefix)-\(UUID().uuidString.prefix(8))"
        image = folder.appendingPathComponent("\(name).dmg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // FAT ve exFAT birim adları en çok 11 ve 15 karakterdir: bağlama noktası `attach` ile plist'ten okunur.
        let volume = fileSystem.hasSuffix("APFS") ? name : "DF" + name.suffix(8)
        _ = try await Self.runOffTheMainActor(["create", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", volume, "-layout", "NONE",
                                               image.path])
        let output = try await Self.runOffTheMainActor(attachArguments)
        try record(attachOutput: output)
    }

    /// Test `cleanUp`'ı çağırdıysa yalnızca dosya silinir; çağırmadıysa son çare olarak burada zorla çıkarılır.
    deinit {
        if let target = device ?? mountPoint?.path { _ = try? Self.run(["detach", target, "-force"]) }
        try? FileManager.default.removeItem(at: image)
    }

    private var attachArguments: [String] { ["attach", "-nobrowse", "-noautoopen", "-plist", image.path] }

    /// Madde 495: `attach`, `detach`, `cleanUp` ve `attachedTestImages` da `hdiutil`'i bir GCD iş parçacığında bekler.
    func attach() async throws {
        try record(attachOutput: await Self.runOffTheMainActor(attachArguments))
    }

    private func record(attachOutput output: Data) throws {
        guard let plist = try PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let point = entities.compactMap({ $0["mount-point"] as? String }).first else { throw CocoaError(.fileReadUnknown) }
        mountPoint = URL(fileURLWithPath: point, isDirectory: true)
        device = entities.compactMap { $0["dev-entry"] as? String }.min { $0.count < $1.count }
    }

    @discardableResult
    func detach(force: Bool = false) async -> Bool {
        guard let target = device ?? mountPoint?.path else { return true }
        guard (try? await Self.runOffTheMainActor(["detach", target] + (force ? ["-force"] : []))) != nil else { return false }
        mountPoint = nil
        device = nil
        return true
    }

    func cleanUp() async {
        if mountPoint != nil { await detach(force: true) }
        try? FileManager.default.removeItem(at: image)
    }

    /// Birimi yaklaşık `bytes` boş kalana kadar doldurur (APFS üst verisi yüzünden erken dolarsa orada durur).
    func fill(leaving bytes: Int64) throws {
        guard let mountPoint, let free = DiskSpace.capacity(atMountPath: mountPoint.path)?.available else { return }
        let folder = mountPoint.appendingPathComponent("fill", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("filler.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let chunk = Data(count: 1 << 20)
        var written: Int64 = 0
        while written < free - bytes {
            let part = chunk.prefix(Int(min(Int64(chunk.count), free - bytes - written)))
            do { try handle.write(contentsOf: part) } catch { break }
            written += Int64(part.count)
        }
        try? handle.synchronize()
    }

    func emptyFill() {
        guard let mountPoint else { return }
        try? FileManager.default.removeItem(at: mountPoint.appendingPathComponent("fill/filler.bin"))
    }

    /// `run`, çağıranın iş parçacığını (ana aktörü ya da ortak havuzu) tutmadan.
    static func runOffTheMainActor(_ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try run(arguments) }) }
        }
    }

    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    static func attachedTestImages() async -> [String] {
        guard let data = try? await runOffTheMainActor(["info", "-plist"]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return [] }
        return images.compactMap { $0["image-path"] as? String }.filter { path in
            prefixes.contains { (path as NSString).lastPathComponent.hasPrefix($0 + "-") }
        }
    }
}

/// Madde 67, gerçek motorlarla: çıkarılan ve dolan hedef disk.
extension AppModelTests {
    /// Madde 87, gerçek rclone ile: sunucudaki dosyanın adı "No space left on device.bin" ve yazılamayan (salt okunur) bir
    /// klasöre indirilir; rclone'un hatası adı da taşır. Yalnızca hata kısmı okunur: bol yerli diskte aktarım "yer bekliyor"
    /// olmaz (eskiden olurdu, sürer, yeniden hata verir ve dönerdi), hata verir; geçmiş "disk dolu" değil "yazılamadı" der.
    @Test func aFileNamedLikeAFullDiskNeverWaitsForSpace() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        // Başlangıç diskinde 500 GB boş (sınama gerçek diskin dolu olup olmamasına bağlı değil).
        model.diskProbe = FakeDiskProbe()
        await model.launch()
        let server = fixture.root.appendingPathComponent("sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let name = "No space left on device.bin"
        try Data(repeating: 5, count: 200_000).write(to: server.appendingPathComponent(name))
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.map(\.name) == [name] })
        let locked = fixture.root.appendingPathComponent("salt okunur", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        #expect(chmod(locked.path, 0o555) == 0)
        defer { chmod(locked.path, 0o755) }

        model.download(try #require(model.mainBrowser.browser?.entries), to: locked)
        #expect(await waitUntil(model, timeout: 60) { model.transfers.first.map { $0.status == .failed || $0.status == .waitingForDisk } == true })
        let transfer = try #require(model.transfers.first)
        #expect(transfer.status == .failed && transfer.diskWait == nil, "\(transfer.status) \(String(describing: transfer.diskWait))")
        let message = model.records[transfer.id]?.errorMessage ?? ""
        #expect(message.contains(name) && message.hasSuffix(": permission denied"), "\(message)")
        #expect(DiskProblem.rclone(message: message) == .writeFailed)
        #expect(model.transferHistory.filter { $0.transferID == transfer.id.description }.map(\.failure) == [.diskWrite])
        #expect(!FileManager.default.fileExists(atPath: locked.appendingPathComponent(name).path))
    }

    /// aria2 ve rclone indirmeleri: disk çıkarılınca (sahte bağlama tablosu, gerçek motorlar) bekler ve motorda durur;
    /// uygulama disk yokken yeniden açılınca hatalı değil bekliyor görünür; disk gelince kaldıkları yerden biter.
    @Test func downloadsWaitForAnEjectedDiskAcrossARelaunchAndFinish() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let probe = FakeDiskProbe()
        let disk = fixture.root.appendingPathComponent("FakeUSB", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "Fake USB", uuid: "FAKE-USB-UUID")
        let model = fixture.model
        model.diskProbe = probe
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Data((0..<4_000_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        try payload.write(to: www.appendingPathComponent("film.bin"))
        let (server, port) = try await fixture.serve(www)
        defer { Task { await server.terminate(gracePeriod: 2) } }
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": www.path])
        await model.refreshRemotes()
        fixture.settings.downloadLimitKB = 300
        fixture.settings.uploadLimitKB = 300
        model.applyEngineSettings()

        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/film.bin"))
        #expect(await model.add([link], directory: disk.appendingPathComponent("web")).isEmpty)
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.count == 1 })
        model.download(try #require(model.mainBrowser.browser?.entries), to: disk.appendingPathComponent("server"))
        #expect(await waitUntil(model) { model.transfers.count == 2 && model.transfers.allSatisfy { $0.status == .downloading && $0.completedBytes > 0 } })
        let ids = Set(model.transfers.map(\.id))
        #expect(model.records.values.allSatisfy { $0.volume?.uuid == "FAKE-USB-UUID" })

        probe.eject(disk.path)
        #expect(await waitUntil(model) { model.transfers.allSatisfy { $0.status == .waitingForDisk } })
        #expect(model.transfers.allSatisfy { $0.diskWait?.reason == .diskMissing && $0.diskWait?.volume.name == "Fake USB" })
        let aria2ID = try #require(ids.first { $0.engine == .aria2 })
        let rcloneID = try #require(ids.first { $0.engine == .rclone })
        // aria2 duraklatıldı, rclone işi durdu.
        let aria2Client = try #require(await model.aria2.client)
        var engineStatus: TransferStatus?
        for _ in 0..<50 where engineStatus != .paused {
            engineStatus = try await aria2Client.statuses().compactMap(Aria2Mapper.transfer).first { $0.id == aria2ID }?.status
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(engineStatus == .paused)
        #expect(model.records[rcloneID]?.rclone?.jobID == nil)

        // Disk yokken uygulama yeniden açılır: aktarımlar hatalı değil, bekliyor.
        await fixture.shutdown()
        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        reopened.model.diskProbe = probe
        await reopened.model.launch()
        let again = reopened.model
        #expect(await waitUntil(again) { again.transfers.count == 2 && again.transfers.allSatisfy { $0.status == .waitingForDisk } })
        try? await Task.sleep(for: .seconds(2))
        await again.refresh()
        #expect(again.transfers.allSatisfy { $0.status == .waitingForDisk }, "\(again.transfers.map { "\($0.id) \($0.status)" })")
        #expect(!again.transfers.contains { $0.status == .failed })

        // Disk geri geldi: ikisi de biter, dosyalar bayt bayt aynı.
        reopened.settings.downloadLimitKB = 0
        reopened.settings.uploadLimitKB = 0
        again.applyEngineSettings()
        probe.attach(disk.path, name: "Fake USB", uuid: "FAKE-USB-UUID")
        #expect(await waitUntil(again, timeout: 60) { again.transfers.count == 2 && again.transfers.allSatisfy { $0.status == .completed } })
        #expect(try Data(contentsOf: disk.appendingPathComponent("web/film.bin")) == payload)
        #expect(try Data(contentsOf: disk.appendingPathComponent("server/film.bin")) == payload)
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.appendingPathComponent("web").path) == ["film.bin"])
    }

    /// Gönderen torrent: disk çıkarılınca bekler ve Transmission'da durur; disk gelince doğrulanıp yeniden gönderir.
    @Test func seedingTorrentWaitsForItsDiskAndIsVerifiedWhenItReturns() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let probe = FakeDiskProbe()
        let disk = fixture.root.appendingPathComponent("FakeUSB", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        probe.attach(disk.path, name: "Fake USB", uuid: "FAKE-USB-UUID")
        let model = fixture.model
        model.diskProbe = probe
        await model.launch()
        let payload = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try payload.write(to: disk.appendingPathComponent("seed.bin"))
        let torrent = fixture.root.appendingPathComponent("seed.torrent")
        try makeTorrent(name: "seed.bin", data: payload).write(to: torrent)
        try await addSeeding(model, torrent, directory: disk)
        #expect(await waitUntil(model) { model.transfers.first?.status == .seeding })
        let id = try #require(model.transfers.first?.id)

        probe.eject(disk.path)
        #expect(await waitUntil(model) { model.transfer(id)?.status == .waitingForDisk })
        let client = try #require(await model.transmission.client)
        var engine: Int?
        for _ in 0..<50 where engine != 0 {
            engine = try await client.torrents(fields: ["hashString", "status"], hashes: [id.native]).first?["status"]?.int
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(engine == 0, "Transmission'da durdu")
        probe.attach(disk.path, name: "Fake USB", uuid: "FAKE-USB-UUID")
        #expect(await waitUntil(model) { model.transfer(id)?.status == .seeding })
        #expect(model.records[id]?.diskWait == nil)
    }

    /// Gerçek bir birim: disk görüntüsüne inen aria2 indirmesi, Finder'ın "çıkarılmak üzere" bildirimiyle duraklar; disk
    /// zorlanmadan çıkarılır, geri takılınca kaldığı yerden bayt bayt aynı biter. Sonra disk doldurulur: yeni indirme yer
    /// bekler, yer açılınca biter.
    @Test func aRealDiskImageIsEjectedFilledAndResumedByteForByte() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true))
        defer { await disk.cleanUp() }
        let model = fixture.model
        fixture.settings.notifyOnFinish = true
        var titles: [String] = []
        model.notificationSink = { titles.append($0.title) }
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let payload = Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 &* 29) })
        let big = Data((0..<8_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try payload.write(to: www.appendingPathComponent("film.bin"))
        try big.write(to: www.appendingPathComponent("big.bin"))
        let (server, port) = try await fixture.serve(www)
        defer { Task { await server.terminate(gracePeriod: 2) } }
        let mount = try #require(disk.mountPoint)
        fixture.settings.downloadLimitKB = 400
        model.applyEngineSettings()

        let target = mount.appendingPathComponent("İndirilenler", isDirectory: true)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/film.bin"))], directory: target).isEmpty)
        #expect(await waitUntil(model, timeout: 40) { (model.transfers.first?.completedBytes ?? 0) > 600_000 })
        let id = try #require(model.transfers.first?.id)
        #expect(model.records[id]?.volume?.name == disk.name && model.records[id]?.volume?.uuid != nil)
        // Madde 495: `detach` artık ana aktörü tutmaz; uygulama bu arada `willUnmountNotification`'ı yanıtlar, aktarımı
        // duraklatıp diski boşaltırdı (bir sonraki adımın sınadığı davranış). Burada yalnızca motorun açık dosyaları sınanır.
        model.stopObservingVolumes()
        #expect(!(await disk.detach()), "indirirken disk meşgul")
        model.observeVolumes()

        // Finder çıkarmak üzere: aktarım duraklar, dosyalar kapanır, disk zorlanmadan çıkarılır.
        model.volumeWillUnmount(mount.path)
        #expect(await waitUntil(model) { model.transfer(id)?.status == .waitingForDisk })
        #expect(await untilAwaiting(timeout: 15) { await disk.detach() })
        model.volumeDidChange(mount.path)
        await model.refresh()
        #expect(model.transfer(id)?.diskWait?.reason == .diskMissing)
        #expect(!FileManager.default.fileExists(atPath: mount.path), "takılı olmayan diskin klasörü oluşturulmaz")
        #expect(titles.filter { $0.contains(disk.name) }.count == 1)

        try await disk.attach()
        fixture.settings.downloadLimitKB = 0
        model.applyEngineSettings()
        model.volumeDidChange(mount.path)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(id)?.status == .completed })
        #expect(try Data(contentsOf: target.appendingPathComponent("film.bin")) == payload)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["film.bin"])
        #expect(titles.filter { $0.contains(disk.name) }.count == 2, "\(titles)")

        // Disk doldu: kalan 8 MB sığmaz, indirme yer bekler; yer açılınca biter.
        try disk.fill(leaving: 3_000_000)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/big.bin"))], directory: target).isEmpty)
        let bigID = try #require(model.transfers.first { $0.name == "big.bin" }?.id)
        #expect(await waitUntil(model, timeout: 30) { model.transfer(bigID)?.status == .waitingForDisk })
        #expect(model.transfer(bigID)?.diskWait?.reason == .notEnoughSpace)
        #expect(!model.transfers.contains { $0.status == .failed })
        disk.emptyFill()
        // aria2 diski dolunca hata verdiyse indirme aynı klasöre yeniden eklenir (yeni GID, `.aria2` ile kaldığı yerden).
        #expect(await waitUntil(model, timeout: 60) { model.transfers.first { $0.name == "big.bin" }?.status == .completed })
        #expect(model.transfers.count == 2)
        // aria2 kaldığı yerden sürer; dolu diskte `.aria2` denetim dosyasını yazamadıysa yarım dosyaya eklemez, boş bir adla
        // ("big.1.bin") baştan indirir (anayasa 5). Her iki durumda da biten dosya bayt bayt aynıdır.
        let finished = try #require(model.transfers.first { $0.name.hasPrefix("big") }?.localPath)
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).sorted()
        #expect(try Data(contentsOf: finished) == big, "\(finished.lastPathComponent) in \(names)")
        #expect(!names.contains { $0.hasSuffix(".aria2") }, "\(names)")
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}
