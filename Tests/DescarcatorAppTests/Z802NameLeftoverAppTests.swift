// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 82'nin ad artıkları (2026-11-07): exFAT'te yeniden başlatma, hızlı sunucunun bitince yeniden adlandırılan dosyası
/// ve rclone'un tırnağını (U+201B) taşıyan yüklemeler.
@Suite(.serialized) @MainActor struct Z802NameLeftoverAppTests {
    /// Madde 703'ün yeniden başlatması gerçek exFAT görüntüsünde: ad sorusu yalnızca HEAD gönderir ve boş döner, aria2
    /// "a:b?.txt" ile başlar (sunucu ilk gövdeyi bekletir), uygulama onu bir kez "a_b_.txt" ile yeniden ekler.
    @Test func z802AGetOnlyNameRestartsOnceUnderAPortableNameOnExfat() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                              fileSystem: "ExFAT", prefix: "DescFAT")
        defer { await disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 3) })
        let server = try Z703DispositionServer(payload: payload)
        try await server.start()
        defer { server.stop() }
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .exfat)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let link = try #require(LinkClassifier.classify(server.url))
        #expect(await model.add([link], directory: target).isEmpty)
        #expect(await waitUntil(model, timeout: 90) {
            model.transfers.count == 1 && model.transfers.allSatisfy { $0.status == .completed }
        }, "\(model.transfers.map { ($0.name, $0.status) }) \(server.requests)")
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["a_b_.txt"], "\(names)")
        #expect(try Data(contentsOf: target.appendingPathComponent("a_b_.txt")) == payload)
        // Ad sorusu tek HEAD; aria2'nin iki aralıksız GET'i (ilki bekletilen, ikincisi yeniden ekleme); `Range` GET yok.
        #expect(server.requests.filter { $0.hasPrefix("HEAD ") }.count == 1 && server.plainGets == 2
                    && !server.requests.contains { $0.hasSuffix(" range") }, "\(server.requests)")
        let record = try #require(model.transfers.first.flatMap { model.records[$0.id] })
        #expect(record.portableRestart == true)
        #expect(record.timeline?.filter { $0.kind == .restarted }.count == 1, "\(record.timeline ?? [])")
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Hızlı sunucu: 36 MiB ilk yenilemeden önce yazılır (yenileme döngüsü durdurulur, dosya diskte bitince yenilenir), bu yüzden
    /// yeniden başlatma olmaz. Bitince dosya aynı klasörde uygun ada taşınır; "a_b_.txt" doluysa "a_b_ 2.txt" olur ve var olan
    /// dosyaya dokunulmaz. Kayıt, liste ve geçmiş yeni adı ve yolu gösterir; bağlantı bir kez başlatılır (HEAD ve tek
    /// aralıksız GET).
    @Test func z802AFastServerDownloadIsRenamedToAFreePortableNameWhenItFinishesOnExfat() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true), megabytes: 100,
                                              fileSystem: "ExFAT", prefix: "DescFAT")
        defer { await disk.cleanUp() }
        let model = fixture.model
        await model.launch()
        await model.stopRefreshLoop()
        var payload = Data(capacity: 36 << 20)
        for index in 0..<36 { payload.append(Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ index) })) }
        let server = try Z604DispositionServer(payload: payload)
        try await server.start()
        defer { server.stop() }
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .exfat)
        let target = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let existing = target.appendingPathComponent("a_b_.txt")
        try Data("kullanıcının dosyası".utf8).write(to: existing)

        let link = try #require(LinkClassifier.classify(server.url("bare")))
        #expect(await model.add([link], directory: target).isEmpty)
        // aria2 dosyayı yenileme görmeden bitirir: ham adlı dosya tam boyda ve `.aria2` dosyası yok.
        let raw = target.appendingPathComponent("a:b?.txt")
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            let size = (try? FileManager.default.attributesOfItem(atPath: raw.path)[.size] as? Int) ?? -1
            if size == payload.count, !FileManager.default.fileExists(atPath: raw.path + ".aria2") { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(await waitUntil(model, timeout: 60) {
            model.transfers.count == 1 && model.transfers.allSatisfy { $0.status == .completed }
        }, "\(model.transfers.map { ($0.name, $0.status) }) \(server.requests)")
        let names = try FileManager.default.contentsOfDirectory(atPath: target.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["a_b_ 2.txt", "a_b_.txt"], "\(names)")
        #expect(try Data(contentsOf: existing) == Data("kullanıcının dosyası".utf8))
        let renamed = target.appendingPathComponent("a_b_ 2.txt")
        #expect(try Data(contentsOf: renamed) == payload)
        // Uygulamanın tek isteği HEAD'dir; aria2 bağlantıyı bir aralıksız GET ile başlatır (ad ondan gelir), öbür bağlantıları
        // aynı indirmenin parçalarıdır (`Range`; 36 MiB'ta ölçülen 7 tane).
        #expect(server.requests.filter { $0.hasPrefix("HEAD ") } == ["HEAD /z604/bare"]
                    && server.requests.filter { $0 == "GET /z604/bare" }.count == 1, "\(server.requests)")
        let transfer = try #require(model.transfers.first)
        #expect(transfer.name == "a_b_ 2.txt" && transfer.localPath?.path == renamed.path, "\(transfer.name)")
        let record = try #require(model.records[transfer.id])
        #expect(record.portableRestart != true && record.name == "a_b_ 2.txt" && record.localPath == renamed.path)
        let entry = try #require(model.transferHistory.last)
        #expect(entry.name == "a_b_ 2.txt" && entry.path == renamed.path && entry.result == .completed, "\(entry)")
        #expect(model.shownToasts.contains(fixture.settings.t(.toastDiskRenamed, OpenSafety.visibleName("a:b?.txt"),
                                                              OpenSafety.visibleName("a_b_ 2.txt"))), "\(model.shownToasts)")
        // Bir yenileme daha: aria2 sonucu unuttu, kayıt eski ada dönmez.
        await model.refresh()
        #expect(model.records[transfer.id]?.localPath == renamed.path)
        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// rclone v1.75.2 `x‛y.txt`'i bulamaz: böyle bir dosya ve içinde böyle bir dosya olan klasör yüklenmeden reddedilir,
    /// uyarı dosyayı adıyla söyler; aynı istekteki öbür dosya yüklenir.
    @Test func z802UploadsWithRclonesQuoteCharacterAreRefusedBeforeTheyStart() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let remoteRoot = fixture.root.appendingPathComponent("z802-sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": remoteRoot.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.mainBrowser.browser?.entries.isEmpty == true })

        let local = fixture.root.appendingPathComponent("z802-yerel", isDirectory: true)
        let folder = local.appendingPathComponent("klasor", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("alt"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appendingPathComponent("alt/x\u{201B}y.txt"))
        try Data("b".utf8).write(to: folder.appendingPathComponent("temiz.txt"))
        let quoted = local.appendingPathComponent("q\u{201B}a.txt")
        try Data("c".utf8).write(to: quoted)
        let plain = local.appendingPathComponent("duz.txt")
        try Data("d".utf8).write(to: plain)

        await model.requestUpload([folder, quoted, plain])?.value
        let alert = try #require(model.alert)
        #expect(alert.title == fixture.settings.t(.uploadQuoteNameTitle))
        #expect(alert.message == fixture.settings.t(.uploadQuoteNameMessage, OpenSafety.visibleName("klasor/alt/x\u{201B}y.txt")),
                "\(alert.message)")
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .upload && $0.status == .completed } })
        #expect(model.records.values.filter { $0.direction == .upload }.map(\.name) == ["duz.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: remoteRoot.path) == ["duz.txt"])
        await fixture.shutdown()
    }
}
