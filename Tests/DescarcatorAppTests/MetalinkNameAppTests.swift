// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 441, gerçek aria2 ve 127.0.0.1'deki bir sunucuyla: dosyaları "Project/" altında olan çok dosyalı Metalink, var olan
/// "Project/" klasörüne yazmaz; dosyalar "Project 2/" klasörüne iner ve balon bunu söyler. Kullanıcının klasörü ve Metalink
/// dosyası bayt bayt aynı kalır.
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct MetalinkNameAppTests {
    /// Klasördeki her dosyanın göreli yolu ve içeriği ("._" dosyaları dahil).
    static func snapshot(_ folder: URL) -> [String: Data] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return Dictionary(uniqueKeysWithValues: paths.compactMap { path in
            (try? Data(contentsOf: folder.appendingPathComponent(path))).map { (path, $0) }
        })
    }

    static func metalink(_ files: [(name: String, served: String, size: Int)], port: UInt16) -> Data {
        let entries = files.map {
            "  <file name=\"\($0.name)\"><size>\($0.size)</size><url>http://127.0.0.1:\(port)/\($0.served)</url></file>"
        }
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
        \(entries.joined(separator: "\n"))
        </metalink>
        """.utf8)
    }

    @Test func aMultiFileMetalinkNeverWritesIntoAnExistingFolder() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        // Kullanıcının klasörü: Metalink'teki bir dosyayla aynı adlı "a.txt" ve başka bir dosya.
        let project = fixture.downloads.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("kullanıcının a.txt dosyası".utf8).write(to: project.appendingPathComponent("a.txt"))
        try Data("kullanıcının başka dosyası".utf8).write(to: project.appendingPathComponent("other.txt"))
        let before = Self.snapshot(project)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let a = Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let b = Data((0..<90_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let c = Data((0..<60_000).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 11) })
        try a.write(to: served.appendingPathComponent("a.bin"))
        try b.write(to: served.appendingPathComponent("b.bin"))
        try c.write(to: served.appendingPathComponent("c.bin"))
        let (_, port) = try await fixture.serve(served)
        let document = Self.metalink([("Project/a.txt", "a.bin", a.count), ("Project/sub/b.txt", "b.bin", b.count)], port: port)
        let file = fixture.root.appendingPathComponent("project.meta4")
        try document.write(to: file)

        let link = try #require(LinkClassifier.classify(file.path))
        #expect(link.kind == .metalinkFile)
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        let kept = fixture.downloads.appendingPathComponent("Project 2", isDirectory: true)
        let landed = await waitUntil(model, timeout: 30) {
            model.transfers.filter { $0.status == .completed && $0.localPath?.path.contains("/downloads/Project 2/") == true }.count == 2
                && Self.snapshot(kept) == ["a.txt": a, "sub/b.txt": b]
        }
        #expect(landed, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") }) \(Self.snapshot(project).keys.sorted())")
        #expect(Self.snapshot(project) == before, "var olan klasör bayt bayt aynı kalır")
        #expect(Set(FileManager.default.subpaths(atPath: project.path) ?? []) == ["a.txt", "other.txt"])
        let toast = fixture.settings.t(.toastMetalinkKeptBoth, "Project", "Project 2")
        #expect(await waitUntil(model) { toasts.contains(toast) }, "\(toasts)")
        #expect(try Data(contentsOf: file) == document, "Metalink dosyasının kendisi değişmez")

        // Yalnızca büyük küçük harfi farklı ad ("PROJECT"): "Project" ve "Project 2" artık var, dosya "PROJECT 3/" klasörüne iner.
        let upper = fixture.root.appendingPathComponent("upper.meta4")
        try Self.metalink([("PROJECT/c.txt", "c.bin", c.count)], port: port).write(to: upper)
        #expect(await model.add([try #require(LinkClassifier.classify(upper.path))], directory: fixture.downloads).isEmpty)
        let third = fixture.downloads.appendingPathComponent("PROJECT 3", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) {
            model.transfers.contains { $0.status == .completed && $0.localPath?.path.contains("/downloads/PROJECT 3/") == true }
                && Self.snapshot(third) == ["c.txt": c]
        }, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") })")
        #expect(await waitUntil(model) { toasts.contains(fixture.settings.t(.toastMetalinkKeptBoth, "PROJECT", "PROJECT 3")) }, "\(toasts)")
        #expect(Self.snapshot(project) == before && Self.snapshot(kept) == ["a.txt": a, "sub/b.txt": b])
        // aria2 her yüklenen Metalink'i indirmenin klasörüne "<sha1>.meta4" olarak saklar (`rpc-save-upload-metadata`
        // varsayılanı) ve oturumu ondan geri yükler: kopyada yeni adlar vardır, yeniden açılış da onları kullanır.
        let listing = (try? FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path)) ?? []
        #expect(Set(listing.filter { !$0.hasSuffix(".meta4") }) == ["Project", "Project 2", "PROJECT 3"], "\(listing)")
        let copies = listing.filter { $0.hasSuffix(".meta4") }.map {
            MetalinkFiles.parse((try? Data(contentsOf: fixture.downloads.appendingPathComponent($0))) ?? Data()).map(\.name)
        }
        #expect(Set(copies) == [["Project 2/a.txt", "Project 2/sub/b.txt"], ["PROJECT 3/c.txt"]], "\(listing)")
    }

    /// Madde 470, 471 ve 472. aria2 1.37.0 `follow-metalink=true` ile bir `.meta4` bağlantısını kendisi açar ve var olan
    /// "Project/" klasörüne yazar (ölçüldü); belgeyi artık uygulama indirir ve yerel Metalink gibi ekler. Okuyucunun okumadığı
    /// belge eklenmez; aria2'de duraklatılmış bir Metalink'in diskte henüz olmayan klasörü de kullanılmış sayılır.
    @Test func aMetalinkLinkIsDownloadedByTheAppAndCheckedLikeALocalOne() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let project = fixture.downloads.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("kullanıcının a.txt dosyası".utf8).write(to: project.appendingPathComponent("a.txt"))
        try Data("kullanıcının başka dosyası".utf8).write(to: project.appendingPathComponent("other.txt"))
        let before = Self.snapshot(project)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let a = Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let b = Data((0..<90_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        try a.write(to: served.appendingPathComponent("a.bin"))
        try b.write(to: served.appendingPathComponent("b.bin"))
        // Belgeler sunucunun kapısını adlandırır, sunucu başladıktan sonra yazılır: klasör önbelleği tutulmaz.
        let (_, port) = try await fixture.serve(served, extra: ["--dir-cache-time", "0s"])
        try Self.metalink([("Project/a.txt", "a.bin", a.count), ("Project/sub/b.txt", "b.bin", b.count)], port: port)
            .write(to: served.appendingPathComponent("project.meta4"))
        try Data("<?xml version=\"1.0\"?><!DOCTYPE metalink><metalink><file name=\"Project/x\"/></metalink>".utf8)
            .write(to: served.appendingPathComponent("dtd.meta4"))

        // Madde 470: bağlantının belgesi uygulamaca indirilir; dosyalar "Project 2/" klasörüne iner.
        let link = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/project.meta4"))
        #expect(link.kind == .web)
        #expect(await model.add([link], directory: fixture.downloads).isEmpty, "\(model.alert?.message ?? "-")")
        let kept = fixture.downloads.appendingPathComponent("Project 2", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) {
            model.transfers.filter { $0.status == .completed && $0.localPath?.path.contains("/downloads/Project 2/") == true }.count == 2
                && Self.snapshot(kept) == ["a.txt": a, "sub/b.txt": b]
        }, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") })")
        #expect(Self.snapshot(project) == before, "var olan klasör bayt bayt aynı kalır")
        #expect(await waitUntil(model) { toasts.contains(fixture.settings.t(.toastMetalinkKeptBoth, "Project", "Project 2")) }, "\(toasts)")
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("project.meta4").path))
        #expect(model.records.values.filter { $0.source == link.text }.count == 2)

        // Madde 471: okuyucunun okumadığı belge aria2'ye verilmez; ileti söyler.
        let dtd = try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/dtd.meta4"))
        let aria2 = try #require(await model.aria2.client)
        let countBefore = try await aria2.statuses().count
        #expect(await model.add([dtd], directory: fixture.downloads).map(\.text) == [dtd.text])
        #expect(model.alert?.message == fixture.settings.t(.errorMetalinkRefused, "dtd.meta4", MetalinkDocument.maxFiles))
        #expect(try await aria2.statuses().count == countBefore)

        // Madde 472: aria2'de duraklatılmış bir Metalink'in "Queued/" klasörü diskte yok; sonraki Metalink onu kullanmaz.
        _ = try await aria2.addMetalink(Self.metalink([("Queued/q.txt", "a.bin", a.count)], port: port), directory: fixture.downloads,
                                        paused: true)
        // Tek bir `refresh()` yetmez: zamanlayıcının süren yenilemesi (durumları ekleme öncesinde okumuş olabilir) varken
        // çağrı hemen döner; yük altında satır o yüzden görünmüyordu. Satır görünene dek beklenir.
        #expect(await waitUntil(model) {
            model.transfers.contains { $0.status == .paused && $0.localPath?.path.hasSuffix("/downloads/Queued/q.txt") == true }
        }, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") })")
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("Queued").path))
        let second = fixture.root.appendingPathComponent("second.meta4")
        try Self.metalink([("Queued/r.txt", "b.bin", b.count)], port: port).write(to: second)
        #expect(await model.add([try #require(LinkClassifier.classify(second.path))], directory: fixture.downloads).isEmpty)
        let queuedKept = fixture.downloads.appendingPathComponent("Queued 2", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) { Self.snapshot(queuedKept) == ["r.txt": b] }, "\(Self.snapshot(fixture.downloads).keys.sorted())")
        #expect(await waitUntil(model) { toasts.contains(fixture.settings.t(.toastMetalinkKeptBoth, "Queued", "Queued 2")) }, "\(toasts)")
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("Queued").path))
    }

    /// Madde 482 ve 483. Adresi `.meta4` ile bitmeyen, Metalink'i `Content-Type: application/metalink4+xml` ile veren
    /// bağlantıyı aria2 kendisi açar; `pause-metadata=true` ile belgenin indirmeleri duraklatılmış oluşur ve uygulama adlarını
    /// denetler: "Project/" kullanılıyor, belge "Project 2" adıyla yeniden eklenir; "Fresh/" boş, indirmeler sürdürülür.
    /// Böyle bir dosyanın Yeniden Dene'si bağlantıyı yeniden eklemez, kendi iletisini verir.
    @Test func aMetalinkThatAria2OpensFromALinkIsCheckedBeforeItWrites() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let project = fixture.downloads.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("kullanıcının a.txt dosyası".utf8).write(to: project.appendingPathComponent("a.txt"))
        try Data("kullanıcının başka dosyası".utf8).write(to: project.appendingPathComponent("other.txt"))
        let before = Self.snapshot(project)
        let a = Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let b = Data((0..<90_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let server = try NamingHTTPServer(files: ["a.bin": a, "b.bin": b], redirects: [:], dispositions: [:])
        try await server.start()
        defer { server.stop() }
        // aria2 belgeyi adresin son bileşeniyle klasöre kaydeder ("list1"): üst öğelerden başka bir ad.
        server.metalinks = [
            "list1": Self.metalink([("Project/a.txt", "files/a.bin", a.count), ("Project/b.txt", "files/b.bin", b.count)], port: server.port),
            "list2": Self.metalink([("Fresh/a.txt", "files/a.bin", a.count)], port: server.port),
        ]

        let link = try #require(LinkClassifier.classify(server.url("ml/list1")))
        #expect(!RemoteMetalink.isMetalinkURL(link.text))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty, "\(model.alert?.message ?? "-")")
        let kept = fixture.downloads.appendingPathComponent("Project 2", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) {
            Self.snapshot(kept) == ["a.txt": a, "b.txt": b]
                && model.transfers.filter { $0.status == .completed && $0.localPath?.path.contains("/downloads/Project 2/") == true }.count == 2
        }, "\(Self.snapshot(fixture.downloads).keys.sorted())")
        #expect(Self.snapshot(project) == before, "var olan klasör bayt bayt aynı kalır")
        #expect(model.shownToasts.contains(fixture.settings.t(.toastMetalinkKeptBoth, "Project", "Project 2")), "\(model.shownToasts)")
        #expect(model.records.values.filter { $0.source == link.text }.count == 2)

        let fresh = try #require(LinkClassifier.classify(server.url("ml/list2")))
        #expect(await model.add([fresh], directory: fixture.downloads).isEmpty)
        let freshFolder = fixture.downloads.appendingPathComponent("Fresh", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) { Self.snapshot(freshFolder) == ["a.txt": a] },
                "\(Self.snapshot(fixture.downloads).keys.sorted())")
        let follower = try #require(model.transfers.first { $0.localPath?.path.hasSuffix("/downloads/Fresh/a.txt") == true })
        #expect(model.records[follower.id]?.source == fresh.text)

        // Madde 483: aria2'nin açtığı belgenin dosyası yeniden eklenmez (kayıt bilir); ileti kendisinindir.
        #expect(model.records[follower.id]?.fromMetalink == true)
        let aria2 = try #require(await model.aria2.client)
        let statusesBefore = try await aria2.statuses().count
        var failed = follower
        failed.status = .failed
        await #expect(throws: MetalinkAddError.retryRefused(name: follower.name)) { try await model.retryAria2(failed) }
        #expect(try await aria2.statuses().count == statusesBefore, "bağlantı yeniden eklenmedi")
        #expect(fixture.settings.engineError(MetalinkAddError.retryRefused(name: "a.txt"))
                == fixture.settings.t(.errorMetalinkRetry, "a.txt"))
        await fixture.shutdown()
    }

    /// Madde 498, gerçek aria2 ile: bağlantının açtığı Metalink'in dosyaları yarım veriyle inerken aria2 yeniden başlar.
    /// aria2 oturumundaki bağlantıdan belgeyi yeniden indirir ("list.1") ve yeni duraklatılmış indirmeler açar; uygulama
    /// onları yoluyla eski kayıtlara eşler: kayıtlar (eklenme zamanı, etiket) kalır, "motorda yok" olmaz, dosyalar
    /// `.aria2` denetim dosyasıyla aynı yere tamamlanır ("Proj 2" ya da "a.1.txt" yok) ve belgenin kopyası Çöp Sepeti'ne gider.
    @Test func metalinkFilesAria2MakesAgainAfterARestartKeepTheirRecords() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let a = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let b = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 9) })
        let server = try NamingHTTPServer(files: ["a.bin": a, "b.bin": b], redirects: [:], dispositions: [:])
        server.heldBytes = ["a.bin": 100_000, "b.bin": 50_000]
        try await server.start()
        defer { server.stop() }
        server.metalinks = ["list": Self.metalink([("Proj/a.txt", "files/a.bin", a.count), ("Proj/b.txt", "files/b.bin", b.count)],
                                                  port: server.port)]
        let link = try #require(LinkClassifier.classify(server.url("ml/list")))
        #expect(await model.add([link], directory: fixture.downloads, labels: ["iş"]).isEmpty, "\(model.alert?.message ?? "-")")
        let project = fixture.downloads.appendingPathComponent("Proj", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) {
            let rows = model.records.values.filter { $0.fromMetalink == true }
            return rows.count == 2 && rows.allSatisfy { $0.completedBytes > 0 && $0.localPath != nil }
        }, "\(model.records.values.map { ($0.name, $0.completedBytes) })")
        let before = Dictionary(uniqueKeysWithValues: model.records.values.filter { $0.fromMetalink == true }.map { ($0.localPath ?? "", $0) })
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("a.txt.aria2").path))

        await model.stopEngine(.aria2)
        server.heldBytes = [:]
        await model.startEngine(.aria2)
        #expect(await waitUntil(model, timeout: 60) {
            Self.snapshot(project) == ["a.txt": a, "b.txt": b]
                && model.records.values.filter { $0.fromMetalink == true && $0.status == .completed }.count == 2
        }, "\(Self.snapshot(fixture.downloads).keys.sorted()) \(model.records.values.map { ($0.name, $0.status, $0.note as Any) })")
        let after = model.records.values.filter { $0.fromMetalink == true }
        #expect(after.count == 2 && model.records.count == 2, "düz satır ya da bağlantı satırı kalmaz: \(model.records.values.map(\.name))")
        for record in after {
            let old = try #require(before[record.localPath ?? ""])
            #expect(record.id != old.id && record.addedAt == old.addedAt && record.labels == ["iş"] && record.source == link.text)
        }
        #expect(model.records.values.allSatisfy { $0.note != .missingInEngine })
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path)) ?? [])
        #expect(names == ["list", "Proj"], "list.1 Çöp Sepeti'nde, Proj 2 yok: \(names.sorted())")
        let trash = (try? FileManager.default.contentsOfDirectory(atPath: fixture.root.appendingPathComponent("Trash.test").path)) ?? []
        #expect(trash.count == 1 && trash.first?.hasSuffix("-list.1") == true, "\(trash)")
        await fixture.shutdown()
    }

    /// Madde 498: dosyaları çıkışta duraklatılmış Metalink bağlantısı (aria2 oturuma `pause=true` ile yazar) yeniden
    /// başlayınca düz bir duraklatılmış satır olmaz: eski kayıtlar duraklatılmış kalır, sürdürülünce yollarıyla eşlenir.
    @Test func z410PausedMetalinkFilesComeBackAsTheirOwnRecords() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let a = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 1) })
        let b = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 7) })
        let server = try NamingHTTPServer(files: ["a.bin": a, "b.bin": b], redirects: [:], dispositions: [:])
        server.heldBytes = ["a.bin": 100_000, "b.bin": 50_000]
        try await server.start()
        defer { server.stop() }
        server.metalinks = ["list": Self.metalink([("Proj/a.txt", "files/a.bin", a.count), ("Proj/b.txt", "files/b.bin", b.count)],
                                                  port: server.port)]
        let link = try #require(LinkClassifier.classify(server.url("ml/list")))
        #expect(await model.add([link], directory: fixture.downloads, labels: ["z410"]).isEmpty, "\(model.alert?.message ?? "-")")
        let project = fixture.downloads.appendingPathComponent("Proj", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) {
            let rows = model.records.values.filter { $0.fromMetalink == true }
            return rows.count == 2 && rows.allSatisfy { $0.completedBytes > 0 && $0.localPath != nil }
        }, "\(model.records.values.map { ($0.name, $0.completedBytes) })")
        let before = Dictionary(uniqueKeysWithValues: model.records.values.filter { $0.fromMetalink == true }.map { ($0.localPath ?? "", $0) })
        await model.pauseTransfers(Set(before.values.map(\.id)))
        #expect(await waitUntil(model, timeout: 15) { model.records.values.filter { $0.fromMetalink == true }.allSatisfy { $0.status == .paused } })

        await model.stopEngine(.aria2)
        let session = (try? String(contentsOf: fixture.root.appendingPathComponent("support/aria2/aria2.session"), encoding: .utf8)) ?? ""
        #expect(session.contains("pause=true"), "\(session)")
        server.heldBytes = [:]
        await model.startEngine(.aria2)
        // Yeniden başlayınca: düz bağlantı satırı yok, iki eski kayıt duraklatılmış ve "motorda yok" değil.
        #expect(await waitUntil(model, timeout: 30) {
            let rows = model.records.values
            return rows.count == 2 && rows.allSatisfy { $0.fromMetalink == true && $0.status == .paused && $0.note != .missingInEngine }
        }, "\(session)\n\(model.records.values.map { ($0.id.native, $0.name, $0.status, $0.note as Any, $0.localPath as Any) })")
        try await Task.sleep(for: .seconds(2))
        await model.refresh()
        #expect(model.records.count == 2 && model.transfers.count == 2,
                "\(model.records.values.map { ($0.id.native, $0.name, $0.status, $0.note as Any) })")
        for record in model.records.values {
            let old = try #require(before[record.localPath ?? ""])
            #expect(record.addedAt == old.addedAt && record.labels == ["z410"] && record.source == link.text)
        }
        // Sürdürülünce aria2 belgeyi yeniden indirir; dosyalar yollarıyla eski kayıtlara eşlenir ve biter.
        await model.resumeTransfers(Set(model.records.keys))
        #expect(await waitUntil(model, timeout: 60) {
            Self.snapshot(project) == ["a.txt": a, "b.txt": b]
                && model.records.values.filter { $0.fromMetalink == true && $0.status == .completed }.count == 2
        }, "\(Self.snapshot(fixture.downloads).keys.sorted()) \(model.records.values.map { ($0.id.native, $0.name, $0.status, $0.note as Any) })")
        #expect(model.records.count == 2, "\(model.records.values.map(\.name))")
        for record in model.records.values {
            let old = try #require(before[record.localPath ?? ""])
            #expect(record.addedAt == old.addedAt && record.labels == ["z410"])
        }
        await fixture.shutdown()
    }

    /// Madde 498'in artığı (madde 507 ile): duraklatılmış Metalink bağlantısını bekleyen kayıtların hepsi kaldırılınca bağlantı
    /// da aria2'den kalkar; biri kalırken bağlantı onun için durur. Bir sonraki açılışta düz bir satır olmaz ve hiçbir dosyaya
    /// (belge, yarım dosyalar, `.aria2` denetim dosyaları) dokunulmaz.
    @Test func z507RemovingEveryHeldRecordRemovesThePausedMetalinkLink() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        let a = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 7) })
        let b = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 1) })
        let server = try NamingHTTPServer(files: ["a.bin": a, "b.bin": b], redirects: [:], dispositions: [:])
        server.heldBytes = ["a.bin": 100_000, "b.bin": 50_000]
        try await server.start()
        defer { server.stop() }
        server.metalinks = ["list": Self.metalink([("Proj/a.txt", "files/a.bin", a.count), ("Proj/b.txt", "files/b.bin", b.count)],
                                                  port: server.port)]
        let link = try #require(LinkClassifier.classify(server.url("ml/list")))
        #expect(await model.add([link], directory: fixture.downloads).isEmpty, "\(model.alert?.message ?? "-")")
        #expect(await waitUntil(model, timeout: 30) {
            let rows = model.records.values.filter { $0.fromMetalink == true }
            return rows.count == 2 && rows.allSatisfy { $0.completedBytes > 0 && $0.localPath != nil }
        }, "\(model.records.values.map { ($0.name, $0.completedBytes) })")
        await model.pauseTransfers(Set(model.records.keys))
        #expect(await waitUntil(model, timeout: 15) { model.records.values.allSatisfy { $0.status == .paused } })
        await model.stopEngine(.aria2)
        await model.startEngine(.aria2)
        #expect(await waitUntil(model, timeout: 30) { model.records.count == 2 && model.metalinkLinkWaits.count == 2 },
                "\(model.records.values.map { ($0.id.native, $0.name, $0.status, $0.note as Any) })")
        let links = Set(model.metalinkLinkWaits.values)
        let linkGID = try #require(links.first)
        #expect(links.count == 1)
        let client = try #require(await model.aria2.client)
        #expect(try await client.statuses().contains { $0["gid"]?.string == linkGID })
        let before = Self.snapshot(fixture.downloads)
        #expect(before.keys.contains("list") && before.keys.contains("Proj/a.txt.aria2"), "\(before.keys.sorted())")

        // İlk kayıt kalkar: bağlantı öbürü için durur.
        let ids = model.records.keys.sorted()
        model.requestRemoveFromList([ids[0]])
        let removeFirst = try #require(model.alert?.action)
        removeFirst()
        model.alert = nil
        #expect(await waitUntil(model, timeout: 15) { model.records.count == 1 })
        #expect(try await client.statuses().contains { $0["gid"]?.string == linkGID }, "bir kayıt bekliyor")
        // Son kayıt kalkar: bağlantı da aria2'den kalkar.
        model.requestRemoveFromList([ids[1]])
        let removeLast = try #require(model.alert?.action)
        removeLast()
        model.alert = nil
        #expect(await waitUntil(model, timeout: 15) { model.records.isEmpty && model.transfers.isEmpty })
        #expect(await waitUntilAwaiting(model, timeout: 15) {
            !((try? await client.statuses()) ?? []).contains { $0["gid"]?.string == linkGID }
        })
        #expect(model.metalinkLinkWaits.isEmpty)
        #expect(Self.snapshot(fixture.downloads) == before, "hiçbir dosyaya dokunulmadı")

        // Bir sonraki açılış: bağlantı oturumda yok, düz bir satır olmaz.
        await model.stopEngine(.aria2)
        let session = (try? String(contentsOf: fixture.root.appendingPathComponent("support/aria2/aria2.session"), encoding: .utf8)) ?? ""
        #expect(!session.contains("ml/list"), "\(session)")
        await model.startEngine(.aria2)
        try await Task.sleep(for: .seconds(2))
        await model.refresh()
        #expect(model.records.isEmpty && model.transfers.isEmpty, "\(model.records.values.map(\.name))")
        #expect(Self.snapshot(fixture.downloads) == before)
        await fixture.shutdown()
    }

    /// Madde 498: aria2'nin yeniden adlandırdığı belge adından ilk ad.
    @Test func aria2RenamedDocumentNamesPointToTheirOriginal() {
        #expect(AppModel.aria2RenamedOriginals(of: "list.1") == ["list"])
        #expect(AppModel.aria2RenamedOriginals(of: "m.2.meta4") == ["m.meta4"])
        #expect(AppModel.aria2RenamedOriginals(of: "a.tar.1.gz") == ["a.tar.gz"])
        #expect(AppModel.aria2RenamedOriginals(of: "list").isEmpty && AppModel.aria2RenamedOriginals(of: "m.meta4").isEmpty)
        #expect(AppModel.aria2RenamedOriginals(of: ".1").isEmpty && AppModel.aria2RenamedOriginals(of: "x.0").isEmpty)
        #expect(AppModel.aria2RenamedOriginals(of: "x.١").isEmpty, "yalnızca ASCII rakamlar")
    }
}

/// Madde 483: `.meta4` bağlantısından gelen dosyanın Yeniden Dene'si (motor gerekmez: ileti aria2'ye sorulmadan verilir).
@Suite @MainActor struct MetalinkRetryModelTests {
    @Test func retryOfAFileFromAMetalinkLinkSaysWhy() async throws {
        let store = try TestDefaults("DescarcatorMetalinkRetry")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        let id = TransferID(engine: .aria2, native: "m1")
        model.records[id] = TransferRecord(id: id, name: "a.txt", status: .failed, source: "http://127.0.0.1:9/project.meta4",
                                           directory: support.path, queueOrder: 0)
        model.rebuildTransfers()
        #expect(model.transfers.first.map(AppModel.canResume) == true)
        await model.resumeTransfers([id])
        #expect(model.shownToasts.contains(settings.t(.errorMetalinkRetry, "a.txt")), "\(model.shownToasts)")
        #expect(!model.shownToasts.contains(settings.t(.errorInvalidResponse)))
        #expect(settings.t(.errorMetalinkRetry, "a.txt").hasPrefix("“a.txt” comes from a Metalink"))
    }
}
