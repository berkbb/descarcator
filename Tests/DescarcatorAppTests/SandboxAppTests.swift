// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Darwin
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Motor kum havuzu (madde 1) uygulama modeliyle: motorlar varsayılan olarak kum havuzunda, yeni klasöre giden aktarım
/// motor boşalana kadar bekler ve süren aktarım hiç kesilmez, kum havuzu başlatılamazsa kullanıcıya sorulur, korunan
/// klasörden yükleme baştan reddedilir. `AppModelTests` ile aynı sırada (tek tek) çalışır.
extension AppModelTests {
    /// Süreç bir kum havuzunda mı (`sandbox_check`, yalnızca testlerde).
    static func sandboxed(_ pid: Int32?) -> Bool {
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
        guard let pid, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else { return false }
        return unsafeBitCast(symbol, to: Check.self)(pid, nil, 0) == 1
    }

    static func posixPermissions(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }

    static func pids(_ model: AppModel) async -> [EngineKind: Int32] {
        var result: [EngineKind: Int32] = [:]
        result[.aria2] = await model.aria2.pid
        result[.transmission] = await model.transmission.pid
        result[.rclone] = await model.rclone.pid
        return result
    }

    @Test func enginesRunInTheirSandboxesByDefault() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        #expect(EngineKind.allCases.allSatisfy { fixture.settings.isSandboxed($0) })
        await model.launch()
        let pids = await Self.pids(model)
        for kind in EngineKind.allCases {
            #expect(model.engineStates[kind]?.isRunning == true, "\(kind)")
            #expect(Self.sandboxed(pids[kind]), "\(kind) kum havuzunda değil")
            #expect(pids[kind].map { ChildProcessGuard.registeredPIDs.contains($0) } == true)
            #expect(model.activeSandboxes[kind] != nil)
        }
        // Profiller yalnızca sahibin okuyabildiği dosyalarda; motorlar profil klasörünü okuyamaz.
        for name in ["aria2", "transmission", "rclone"] {
            #expect(Self.posixPermissions(model.sandboxDirectory.appendingPathComponent("\(name).sb")) == 0o600)
        }
        #expect(Self.posixPermissions(model.sandboxDirectory) == 0o700)
        let aria2 = try #require(model.activeSandboxes[.aria2])
        let rclone = try #require(model.activeSandboxes[.rclone])
        #expect(!aria2.allowsReading(model.sandboxDirectory.appendingPathComponent("rclone.sb")))
        // Her motor yalnızca kendi dosyalarına dokunur: aria2 kayıtları, rclone yapılandırmasını ve Transmission'ın
        // durumunu okuyamaz; rclone düz metin yapılandırma yedeklerini okuyamaz.
        #expect(!aria2.allowsReading(model.supportDirectory.appendingPathComponent("transfers.json")))
        #expect(!aria2.allowsReading(fixture.settings.rcloneConfigURL))
        #expect(!aria2.allowsReading(model.transmission.configDirectory.appendingPathComponent("settings.json")))
        #expect(aria2.allowsWriting(into: fixture.downloads) && !aria2.allowsWriting(into: fixture.root))
        #expect(rclone.allowsWriting(fixture.settings.rcloneConfigURL))
        #expect(!rclone.allowsReading(model.rclone.stateDirectory.appendingPathComponent("config-backups/rclone.conf")))
        #expect(rclone.allowsWriting(into: model.editingDirectory) && rclone.allowsWriting(into: model.quickLookDirectory))
        // Parola komutu için yalnızca security; anahtar zinciri dosyası okunabilir.
        #expect(rclone.executables.contains("/usr/bin/security"))
        #expect(model.rcloneKeychainFiles.allSatisfy { rclone.allowsReading($0) })
    }

    /// aria2 indirirken yeni bir klasöre eklenen bağlantı duraklatılmış eklenir ve klasör izni bekler; süren indirme
    /// kesilmez. İndirme bitince aria2 o klasöre izinle yeniden başlatılır ve bekleyen indirme kendiliğinden biter.
    @Test func aria2WaitsForANewFolderWithoutCuttingTheRunningDownload() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        fixture.settings.downloadLimitKB = 700
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 3_000_000).write(to: www.appendingPathComponent("first.bin"))
        try Data(repeating: 4, count: 200_000).write(to: www.appendingPathComponent("second.bin"))
        let (_, port) = try await fixture.serve(www)
        let firstPID = await model.aria2.pid

        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/first.bin"))], directory: fixture.downloads).isEmpty)
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "first.bin" && $0.status == .downloading } })
        let other = fixture.root.appendingPathComponent("Diğer İndirmeler", isDirectory: true)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/second.bin"))], directory: other).isEmpty)
        let second = try #require(model.transfers.first { $0.name == "second.bin" })
        #expect(second.status == .paused || second.status == .queued)
        #expect(model.transfers.first { $0.id == second.id }?.noteKey == .waitingForFolderAccess)
        #expect(await model.aria2.pid == firstPID, "aria2 indirirken yeniden başlatılmamalı")

        // İlk indirme kesilmeden biter; ardından aria2 yeni klasöre izinle yeniden başlar ve ikinci indirme biter.
        #expect(await waitUntil(model, timeout: 60) { model.transfers.contains { $0.name == "first.bin" && $0.status == .completed } })
        #expect(await waitUntil(model, timeout: 60) { model.transfer(second.id)?.status == .completed })
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("first.bin")).count == 3_000_000)
        #expect(try Data(contentsOf: other.appendingPathComponent("second.bin")).count == 200_000)
        #expect(await model.aria2.pid != firstPID)
        #expect(model.transfer(second.id)?.noteKey == nil)
        #expect(model.activeSandboxes[.aria2]?.allowsWriting(into: other) == true)
    }

    /// Madde 503: eklemenin yenilemesi sürmekte olan bir yenilemeye denk gelip atlanınca (tam koşuda yük altında) aria2'nin
    /// yeni indirmesini hiçbir yenileme görmemiştir. Yeni klasör için aria2 yine de yeniden başlatılmaz: indirme yeniden
    /// başlatma sırasında biterse aria2 onu oturumuna yazmaz ve boyutu bilinmeyen kayıt "motorda yok" kalırdı (`failed 0/-1`).
    @Test func aria2IsNotRestartedForANewFolderWhileADownloadNoRefreshSawYetWaits() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        try Data(repeating: 5, count: 300_000).write(to: www.appendingPathComponent("data.bin"))
        let (_, port) = try await fixture.serve(www)
        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/data.bin"))

        model.refreshInFlight = true
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        model.refreshInFlight = false
        let first = try #require(model.records.values.first { $0.directory == fixture.downloads.path }?.id)
        let direct = fixture.root.appendingPathComponent("direct", isDirectory: true)
        #expect(await model.add([link], directory: direct).isEmpty)
        #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.name == "data.bin" && $0.status == .completed }.count == 2 })
        #expect(model.records[first]?.note == nil)
        #expect(try Data(contentsOf: direct.appendingPathComponent("data.bin")).count == 300_000)
    }

    /// Transmission'da gönderim sürerken yeni bir klasör: indiren torrent olmadığı için daemon hemen yeniden başlatılır;
    /// gönderen torrent kaybolmaz ve yeniden gönderir.
    @Test func transmissionRestartsForANewFolderWhileOnlySeeding() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let first = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try first.write(to: fixture.downloads.appendingPathComponent("first.bin"))
        let firstTorrent = fixture.root.appendingPathComponent("first.torrent")
        try makeTorrent(name: "first.bin", data: first).write(to: firstTorrent)
        try await addSeeding(model, firstTorrent, directory: fixture.downloads)
        #expect(await waitUntil(model) { model.transfers.first?.status == .seeding })
        let firstPID = await model.transmission.pid

        let other = fixture.root.appendingPathComponent("torrentler", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let second = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        try second.write(to: other.appendingPathComponent("second.bin"))
        let secondTorrent = fixture.root.appendingPathComponent("second.torrent")
        try makeTorrent(name: "second.bin", data: second).write(to: secondTorrent)
        try await addSeeding(model, secondTorrent, directory: other)
        #expect(await model.transmission.pid != firstPID)
        #expect(await waitUntil(model) { model.transfers.count == 2 && model.transfers.allSatisfy { $0.status == .seeding } })
        #expect(model.activeSandboxes[.transmission]?.allowsWriting(into: other) == true)
    }

    /// rclone bir indirmeyi sürdürürken başka bir klasöre indirme bekler; iş bitince rclone yeniden başlatılır ve bekleyen
    /// indirme başlar. Yerel klasöre giden bağlantının (alias) hedefi yapılandırmadan okunur ve yazılabilir olur.
    @Test func rcloneWaitsForANewFolderUntilItsJobFinishes() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await Self.localServer(fixture, files: ["kucuk.txt": "küçük\n"], name: "sunucu")
        try Data(repeating: 5, count: 4_000_000).write(to: server.appendingPathComponent("buyuk.bin"))
        // Alias hedefi rclone'a verildi (yapılandırma değişince rcd boştayken yeniden başlatıldı): yükleme yazabilir.
        #expect(model.rcloneConfigPaths?.targets["sunucu"] == [server.path])
        #expect(model.activeSandboxes[.rclone]?.allowsWriting(into: server) == true)
        fixture.settings.downloadLimitKB = 1000
        fixture.settings.uploadLimitKB = 1000
        model.applyEngineSettings()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries.count == 2 })
        let entries = try #require(model.mainBrowser.browser?.entries)
        let rclonePID = await model.rclone.pid

        model.download(entries.filter { $0.name == "buyuk.bin" })
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "buyuk.bin" && $0.status == .downloading } })
        let other = fixture.root.appendingPathComponent("başka klasör", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        model.download(entries.filter { $0.name == "kucuk.txt" }, to: other)
        #expect(await waitUntil(model, timeout: 10) {
            model.transfers.first { $0.name == "kucuk.txt" }.map { $0.status == .queued && $0.noteKey == .waitingForFolderAccess } == true
        })
        #expect(await model.rclone.pid == rclonePID, "rclone iş sürerken yeniden başlatılmamalı")

        #expect(await waitUntil(model, timeout: 60) { model.transfers.contains { $0.name == "buyuk.bin" && $0.status == .completed } })
        #expect(await waitUntil(model, timeout: 60) { model.transfers.contains { $0.name == "kucuk.txt" && $0.status == .completed } })
        #expect(try String(contentsOf: other.appendingPathComponent("kucuk.txt"), encoding: .utf8) == "küçük\n")
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("buyuk.bin")).count == 4_000_000)
        #expect(await model.rclone.pid != rclonePID)
    }

    /// rclone'da uçuşta kısa bir rc çağrısı varken (burada hız sınırıyla ~2 sn süren eşzamanlı bir kopya; gerçekte yenilemenin
    /// kendi çağrıları ya da aynı bekleyen klasörü gören `reconcileSandboxGrants`'in `job/list` yoklaması) istenen yeni klasör
    /// "rclone meşgul" diye reddedilmez: çağrı bitince rclone o klasörle yeniden başlatılır, süren çağrı kesilmez. Önceden
    /// tek yoklama hemen false dönüyordu ve iki yönlü eşitlemenin Karşılaştır'ı tam test koşularında böyle başarısız oldu
    /// (`twoWaySyncNeverDeletesOrOverwritesForGood`).
    @Test func rcloneFolderAccessWaitsForAShortCallInsteadOfFailing() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.rclone.client)
        let rclonePID = await model.rclone.pid
        let payload = Data(repeating: 7, count: 300_000)
        try payload.write(to: fixture.downloads.appendingPathComponent("kaynak.bin"))
        _ = try await client.call("core/bwlimit", ["rate": "100k"])
        let source = fixture.downloads.path
        let copy = Task {
            try await client.call("operations/copyfile", ["srcFs": .string(source), "srcRemote": "kaynak.bin", "dstFs": .string(source),
                                                          "dstRemote": "kopya.bin"], timeout: 60)
        }
        let deadline = Date().addingTimeInterval(10)
        while model.rclone.callsInFlight == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.rclone.callsInFlight > 0, "the copy is in flight")
        let folder = fixture.root.appendingPathComponent("yeni klasör", isDirectory: true)
        #expect(await model.prepareFolderAccess(folder, for: .rclone))
        #expect(model.activeSandboxes[.rclone]?.allowsWriting(into: folder) == true)
        _ = try await copy.value
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("kopya.bin")) == payload, "süren çağrı kesilmedi")
        #expect(await model.rclone.pid != rclonePID, "rclone klasörle yeniden başlatıldı")
    }

    /// `sandbox-exec` yoksa motorlar sessizce kum havuzu olmadan çalıştırılmaz: başlamazlar ve tek bir uyarı kum havuzu
    /// olmadan çalıştırmayı önerir. Kullanıcı seçince çalışırlar; Ayarlar'dan kum havuzu yeniden açılabilir.
    @Test func aMissingSandboxIsReportedAndRunningWithoutItIsTheUsersChoice() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        model.sandboxLauncher = fixture.root.appendingPathComponent("no-sandbox-exec")
        await model.launch()
        for kind in EngineKind.allCases {
            #expect(model.engineStates[kind]?.isRunning == false, "\(kind) kum havuzu olmadan çalışmamalı")
        }
        let alert = try #require(model.alert)
        #expect(alert.title == fixture.settings.t(.sandboxFailedTitle, "aria2, Transmission, rclone"))
        #expect(alert.message.contains(fixture.settings.t(.errorSandboxUnavailable)))
        #expect(alert.actionTitle == fixture.settings.t(.sandboxRunWithout) && alert.isDestructive)

        let action = try #require(alert.action)
        action()
        #expect(await waitUntil(model, timeout: 30) { EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true } })
        #expect(EngineKind.allCases.allSatisfy { !fixture.settings.isSandboxed($0) })
        let pids = await Self.pids(model)
        #expect(EngineKind.allCases.allSatisfy { !Self.sandboxed(pids[$0]) && model.activeSandboxes[$0] == nil })

        // Ayarlar › Motorlar: kum havuzu yeniden açılır, motor yeniden başlatılır.
        model.sandboxLauncher = EngineSandbox.launcher
        model.setSandboxed(true, for: .aria2)
        #expect(await waitUntil(model, timeout: 30) { model.activeSandboxes[.aria2] != nil && model.engineStates[.aria2]?.isRunning == true })
        #expect(Self.sandboxed(await model.aria2.pid))
    }

    /// Kişisel veri klasöründeki bir öğe yüklenmez (rclone'un kum havuzu okuyamaz): baştan söylenir, öbürleri yüklenir.
    @Test func uploadsFromProtectedFoldersAreRefusedUpFront() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let home = fixture.root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        let key = home.appendingPathComponent(".ssh/id_test")
        try Data("gizli".utf8).write(to: key)
        let notes = fixture.root.appendingPathComponent("notlar.txt")
        try Data("not".utf8).write(to: notes)
        model.sandboxHome = home
        await model.launch()
        let server = try await Self.localServer(fixture, name: "sunucu")
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries != nil })

        _ = await model.requestUpload([key, notes])?.value
        let alert = try #require(model.alert)
        #expect(alert.title == fixture.settings.t(.uploadProtectedTitle))
        #expect(alert.message.contains("id_test") && alert.message.contains(".ssh"))
        #expect(await waitUntil(model) { model.transfers.contains { $0.name == "notlar.txt" && $0.status == .completed } })
        #expect(!model.transfers.contains { $0.name == "id_test" })
        #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("notlar.txt").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("id_test").path))
    }

    /// Sahte ev klasörü (kişisel veri listesinin test kapısı) ve onun `.ssh` klasöründeki sahte anahtar; yerel sunucu.
    private func protectedHome(_ fixture: Fixture) async throws -> (home: URL, key: URL, secret: Data, server: URL) {
        let model = fixture.model
        let home = fixture.root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        let key = home.appendingPathComponent(".ssh/id_test")
        let secret = Data("GIZLI-ANAHTAR-\(UUID().uuidString)".utf8)
        try secret.write(to: key)
        model.sandboxHome = home
        await model.launch()
        let server = try await Self.localServer(fixture, name: "sunucu")
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 15) { model.mainBrowser.browser?.entries != nil })
        return (home, key, secret, server)
    }

    /// Sunucudaki bütün dosyaların içeriği (gizli baytlar hiçbirinde olmamalı).
    private static func serverContents(_ server: URL) -> [Data] {
        let enumerator = FileManager.default.enumerator(at: server, includingPropertiesForKeys: [.isRegularFileKey])
        return (enumerator?.allObjects as? [URL] ?? []).compactMap { try? Data(contentsOf: $0) }
    }

    /// Madde 90: yüklenen klasördeki, kişisel bir dosyanın ikinci adı (sabit bağlantı) gönderilmez: kum havuzu yolu
    /// denetler, eski kodda anahtarın baytları sunucuya giderdi. Aktarım dışarıda bıraktığını söyler; tek başına seçilen
    /// ikinci ad baştan reddedilir.
    @Test func hardLinksToPersonalFilesAreLeftOut() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let (_, key, secret, server) = try await protectedHome(fixture)
        let folder = fixture.root.appendingPathComponent("Proje", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Data("not".utf8).write(to: folder.appendingPathComponent("notlar.txt"))
        try FileManager.default.linkItem(at: key, to: folder.appendingPathComponent("alt/anahtar-kopya"))
        let single = fixture.root.appendingPathComponent("tek-kopya")
        try FileManager.default.linkItem(at: key, to: single)

        // Tek başına seçilen ikinci ad korunan yerlerin taranmasını gerektirir: denetim arka planda biter (madde 442).
        _ = await model.requestUpload([single])?.value
        #expect(await waitUntil(model, timeout: 10) { model.alert != nil })
        let alert = try #require(model.alert)
        #expect(alert.title == fixture.settings.t(.uploadProtectedTitle) && alert.message.contains("tek-kopya"))
        model.alert = nil

        _ = await model.requestUpload([folder])?.value
        #expect(await waitUntil(model, timeout: 30) { model.transfers.contains { $0.name.hasSuffix("Proje") && $0.status == .completed } })
        #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("Proje/notlar.txt").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("Proje/alt/anahtar-kopya").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("tek-kopya").path))
        #expect(!Self.serverContents(server).contains { $0.range(of: secret) != nil }, "anahtarın baytları sunucuya gitmemeli")
        let transfer = try #require(model.transfers.first { $0.name.hasSuffix("Proje") })
        #expect(transfer.leftOut == ["alt/anahtar-kopya"])
    }

    /// Madde 91: seçilen klasörün içindeki kişisel veri klasörleri (sahte ev klasöründe `.ssh` ve `Library/Keychains`)
    /// köke bağlı kurallarla dışarıda kalır: kum havuzu okuma hatası yerine yükleme biter ve aktarım bunu söyler.
    @Test func protectedSubfoldersOfAnUploadedFolderAreExcluded() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let (home, _, secret, server) = try await protectedHome(fixture)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Keychains"), withIntermediateDirectories: true)
        try secret.write(to: home.appendingPathComponent("Library/Keychains/login.keychain-db"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Fonts"), withIntermediateDirectories: true)
        try Data("yazı".utf8).write(to: home.appendingPathComponent("Library/Fonts/a.otf"))
        try Data("belge".utf8).write(to: home.appendingPathComponent("belge.txt"))

        _ = await model.requestUpload([home])?.value
        #expect(model.alert == nil)
        #expect(await waitUntil(model, timeout: 30) { model.transfers.contains { $0.name.hasSuffix("home") && ($0.status.isDone || $0.status == .failed) } })
        let transfer = try #require(model.transfers.first { $0.name.hasSuffix("home") })
        #expect(transfer.status == .completed, "\(transfer.errorMessage ?? "")")
        #expect(transfer.leftOut == [".ssh", "Library/Keychains"])
        #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("home/belge.txt").path))
        #expect(FileManager.default.fileExists(atPath: server.appendingPathComponent("home/Library/Fonts/a.otf").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("home/.ssh").path))
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("home/Library/Keychains").path))
        #expect(!Self.serverContents(server).contains { $0.range(of: secret) != nil })
    }

    /// Ana aktörde çalışırken sayan bir sayaç: ana aktör bir iş tarafından bekletilirse saymaz.
    @MainActor final class MainTicker {
        private(set) var ticks = 0
        private var task: Task<Void, Never>?

        func start() {
            task = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(10))
                    self?.ticks += 1
                }
            }
        }

        func stop() {
            task?.cancel()
            task = nil
        }
    }

    /// Kişisel veri taramasının okuduğu klasörler ve ana iş parçacığında okunup okunmadığı.
    final class ListerCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var onMain = 0
        private var all = 0

        func record() {
            let main = Thread.isMainThread
            lock.withLock {
                all += 1
                if main { onMain += 1 }
            }
        }

        var counts: (all: Int, onMain: Int) { lock.withLock { (all, onMain) } }
    }

    /// Madde 442: tek öğe denetimleri (`protectedUploads`, tek dosyalık Create Torrent) korunan yerlerin taramasını ana
    /// aktörün dışında yapar: yavaş bir tarama sürerken ana aktördeki sayaç saymayı sürdürür, sonuçlar arka plansız
    /// hesaplananla aynıdır. Motor başlatılmaz; ev klasörü sahtedir.
    @Test func personalDataChecksRunOffTheMainActor() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let home = fixture.root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        let key = home.appendingPathComponent(".ssh/id_test")
        try Data("gizli".utf8).write(to: key)
        let single = fixture.root.appendingPathComponent("tek-kopya")
        try FileManager.default.linkItem(at: key, to: single)
        let plain = fixture.root.appendingPathComponent("notlar.txt")
        try Data("not".utf8).write(to: plain)
        model.sandboxHome = home
        #expect(model.isSandboxed(.rclone) && model.isSandboxed(.transmission))
        let calls = ListerCalls()
        model.personalDataLister = { path in
            calls.record()
            Thread.sleep(forTimeInterval: 0.3)
            return DirectoryEntries.names(atPath: path)
        }
        let protectedFolder = EngineSandbox.resolved(home.appendingPathComponent(".ssh")).path

        let ticker = MainTicker()
        ticker.start()
        let uploads = await model.protectedUploads([single, plain])
        let uploadTicks = ticker.ticks
        let verdict = await model.checkTorrentSource(single)
        let allTicks = ticker.ticks
        ticker.stop()

        let counts = calls.counts
        #expect(counts.all >= 2, "\(counts)")
        #expect(counts.onMain == 0, "tarama ana iş parçacığında çalışmamalı: \(counts)")
        #expect(uploadTicks >= 10, "ana aktör beklememeli: \(uploadTicks)")
        #expect(allTicks - uploadTicks >= 10, "ana aktör beklememeli: \(allTicks - uploadTicks)")
        // Sonuçlar ana aktörde, okuyucu değiştirilmeden hesaplananla aynı.
        let links = PersonalDataLinks(home: home)
        let expected = AppModel.protectedUploads([single, plain], links: links, home: home, sandbox: nil)
        #expect(uploads.map(\.item) == [single] && uploads.map(\.folder) == [protectedFolder])
        #expect(expected.map(\.item) == uploads.map(\.item) && expected.map(\.folder) == uploads.map(\.folder))
        #expect(AppModel.torrentSourceVerdict(single, links: links, sandboxed: true)
            == .protected(item: "tek-kopya", original: protectedFolder))
        #expect(verdict.refusal == fixture.settings.t(.createTorrentProtectedItem, "tek-kopya", protectedFolder))
        // Tek adlı bir dosya taramaya hiç yol açmaz.
        #expect(await model.checkTorrentSource(plain).refusal == nil)
        #expect(calls.counts.all == counts.all)
    }
}

extension AppModelTests {
    /// Madde 360: korunan bir öğe (kişisel bir dosyanın ikinci adı) tutan klasörden torrent yine oluşturulur: öğe dışarıda
    /// bırakılır ve sonuç bunu söyler. Gerçek transmission-create kendi kum havuzunda bağlantılı hazırlık ağacını okur (ağaç
    /// sonra silinir); yalnızca korunan öğe tutan bir klasör reddedilir. Ev klasörü sahtedir, motor başlatılmaz.
    @Test func createTorrentLeavesProtectedItemsOutAndSaysSo() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let manager = FileManager.default
        let home = fixture.root.appendingPathComponent("home", isDirectory: true)
        try manager.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        let key = home.appendingPathComponent(".ssh/id_test")
        try Data("gizli".utf8).write(to: key)
        let source = fixture.root.appendingPathComponent("paylasim", isDirectory: true)
        try manager.createDirectory(at: source.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 40_000).write(to: source.appendingPathComponent("a.bin"))
        try Data("alt".utf8).write(to: source.appendingPathComponent("alt/b.txt"))
        try manager.linkItem(at: key, to: source.appendingPathComponent("alt/kopya"))
        model.sandboxHome = home
        #expect(model.isSandboxed(.transmission) && model.torrentCreatorTool != nil)

        model.beginCreateTorrent(source: source)
        let target = fixture.root.appendingPathComponent("paylasim.torrent")
        #expect(await model.createTorrent(saveTo: target), "\(String(describing: model.alert?.message))")
        let info = try TorrentMetainfo.parse(Data(contentsOf: target))
        #expect(info.files.map(\.path).sorted() == ["paylasim/a.bin", "paylasim/alt/b.txt"])
        #expect(model.shownToasts.last == fixture.settings.t(.createTorrentDoneLeftOut, "paylasim.torrent", 1))
        #expect(((try? manager.contentsOfDirectory(atPath: model.torrentCreationDirectory.path)) ?? []).isEmpty)

        let only = fixture.root.appendingPathComponent("yalnız", isDirectory: true)
        try manager.createDirectory(at: only, withIntermediateDirectories: true)
        try manager.linkItem(at: key, to: only.appendingPathComponent("kopya"))
        model.beginCreateTorrent(source: only)
        let refused = fixture.root.appendingPathComponent("yalnız.torrent")
        #expect(await model.createTorrent(saveTo: refused) == false)
        #expect(model.alert?.message == fixture.settings.t(.createTorrentOnlyProtected))
        #expect(!manager.fileExists(atPath: refused.path))
    }
}
