// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

extension AppModelTests {
    static func expectedSHA256(_ data: Data) -> ExpectedChecksum {
        ExpectedChecksum(algorithm: .sha256, digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())!
    }

    /// Madde 69, gerçek aria2 ve yerel sunucuyla: uyan özet "doğrulandı" gösterilir; uymayan dosya hatalı aktarımdır (not,
    /// doğrulama satırı, Yeniden Dene'li hata bildirimi), yerinde ve karantinada kalır, "İndirince aç" çalışmaz, aria2'den
    /// silinir; Yeniden Dene onu Çöp Sepeti'ne taşır ve aynı özetle yeniden indirir (dosyanın baytları karşılaştırılır);
    /// Çöp Sepeti'ne taşınamazsa yeniden denenmez; Başka Klasöre İndir özeti korur.
    @Test func checksumMatchMismatchRetryAndAnotherFolderThroughTheModel() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        settings.language = .en
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        var opened: [URL] = []
        model.openDownloaded = { opened.append($0) }
        // Çöp Sepeti yerine testin klasörü: kullanıcının Çöp Sepeti'ne dokunulmaz.
        let trash = fixture.root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        var trashed: [String] = []
        // Düştüğü yeri de verir (madde 454): Yeniden Dene'nin balonu Geri Al sunar.
        var retryUndo: [TrashedItem] = []
        model.toastObserver = { if $0.message == settings.t(.toastChecksumRetryTrashed, "kit.pdf") { retryUndo = $0.putBack } }
        model.trashItem = { url in
            trashed.append(url.lastPathComponent)
            let target = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let client = try #require(await model.aria2.client)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let good = Self.pseudoRandom(count: 1_500_000, seed: 691)
        let tampered = Self.pseudoRandom(count: 1_500_000, seed: 692)
        let genuine = Self.pseudoRandom(count: 1_400_000, seed: 693)
        try good.write(to: served.appendingPathComponent("good.iso"))
        try tampered.write(to: served.appendingPathComponent("kit.pdf"))
        try tampered.write(to: served.appendingPathComponent("stuck.iso"))
        // Klasör önbelleği yok: değişen dosya hemen sunulur.
        let (_, port) = try await fixture.serve(served, extra: ["--dir-cache-time", "0s"])
        let url = { (name: String) in "http://127.0.0.1:\(port)/\(name)" }

        // Uyan özet.
        #expect(await model.add([try #require(LinkClassifier.classify(url("good.iso")))], directory: fixture.downloads,
                                checksum: Self.expectedSHA256(good)).isEmpty)
        let goodID = try #require(model.transfers.first { $0.name == "good.iso" }?.id)
        #expect(model.records[goodID]?.expectedChecksum == Self.expectedSHA256(good))
        #expect(try await client.options(of: goodID.native)["checksum"] == Self.expectedSHA256(good).aria2Value)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(goodID)?.status == .completed })
        #expect(model.transfer(goodID)?.verification == .expectedChecksumMatched("sha-256"))
        #expect(model.verificationText(.expectedChecksumMatched("sha-256")) == "Verified: the SHA-256 checksum matches the one you entered")
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("good.iso")) == good)

        // Uymayan özet: "İndirince aç" istenmiş olsa da açılmaz.
        #expect(await model.add([try #require(LinkClassifier.classify(url("kit.pdf")))], directory: fixture.downloads,
                                checksum: Self.expectedSHA256(genuine)).isEmpty)
        let badID = try #require(model.transfers.first { $0.name == "kit.pdf" }?.id)
        model.records[badID]?.openWhenDone = true
        #expect(await waitUntil(model, timeout: 60) { model.transfer(badID)?.status == .failed })
        let failed = try #require(model.transfer(badID))
        #expect(failed.noteKey == .checksumMismatch && failed.errorMessage == nil)
        #expect(failed.verification == .expectedChecksumMismatch("sha-256"))
        #expect(settings.note(.checksumMismatch).contains("Trash"))
        let failure = try #require(notifications.last)
        #expect(failure == AppNotification(title: settings.t(.notifyFailedTitle), body: "kit.pdf", userInfo: ["transfer": badID.description],
                                           playsSound: false, category: NotificationActions.failedCategory))
        let kept = fixture.downloads.appendingPathComponent("kit.pdf")
        #expect(try Data(contentsOf: kept) == tampered, "uymayan dosya yerinde ve olduğu gibi")
        #expect(await waitUntil(model, timeout: 5) { DownloadQuarantine.value(of: kept) != nil }, "uymayan dosya karantinada")
        // aria2 sonucu bıraktı (oturum dosyasından açılışta yeniden başlamaz); kayıt hatalı kalır.
        #expect(await waitUntil(model, timeout: 10) {
            !model.transfers.isEmpty && model.records[badID]?.status == .failed && model.transfer(badID)?.status == .failed
        })
        var leftInAria2 = false
        for _ in 0..<100 where !leftInAria2 {
            leftInAria2 = !((try? await client.statuses()) ?? []).contains { $0["gid"]?.string == badID.native }
            if !leftInAria2 { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(leftInAria2)
        await model.refresh()
        #expect(model.transfer(badID)?.status == .failed && model.transfer(badID)?.noteKey == .checksumMismatch)
        #expect(opened.isEmpty, "uymayan dosya açılmadı")

        // Yeniden Dene: uymayan dosya Çöp Sepeti'ne, sonra aynı özetle yeniden iner.
        try genuine.write(to: served.appendingPathComponent("kit.pdf"))
        await model.resumeTransfers([badID])
        #expect(trashed == ["kit.pdf", "kit.pdf.aria2"])
        #expect(try Data(contentsOf: trash.appendingPathComponent("kit.pdf")) == tampered)
        #expect(model.shownToasts.last == settings.t(.toastChecksumRetryTrashed, "kit.pdf"))
        #expect(retryUndo.map { ($0.original as NSString).lastPathComponent } == ["kit.pdf", "kit.pdf.aria2"], "the toast offers Undo")
        #expect(model.transfer(badID) == nil)
        let retried = try #require(model.transfers.first { $0.name == "kit.pdf" })
        #expect(model.records[retried.id]?.expectedChecksum == Self.expectedSHA256(genuine))
        #expect(await waitUntil(model, timeout: 60) { model.transfer(retried.id)?.status == .completed })
        #expect(model.transfer(retried.id)?.verification == .expectedChecksumMatched("sha-256"))
        #expect(try Data(contentsOf: kept) == genuine)
        #expect(await waitUntil(model, timeout: 10) { opened == [kept.standardizedFileURL] }, "doğrulanan dosya istenince açılır")

        // Çöp Sepeti'ne taşınamayan uymayan dosya: yeniden denenmez, dosya yerinde kalır.
        #expect(await model.add([try #require(LinkClassifier.classify(url("stuck.iso")))], directory: fixture.downloads,
                                checksum: Self.expectedSHA256(genuine)).isEmpty)
        let stuckID = try #require(model.transfers.first { $0.name == "stuck.iso" }?.id)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(stuckID)?.noteKey == .checksumMismatch })
        model.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        await model.resumeTransfers([stuckID])
        #expect(model.transfer(stuckID)?.status == .failed)
        #expect(model.shownToasts.last == settings.t(.checksumRetryTrashFailed, "stuck.iso"))
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("stuck.iso")) == tampered)

        // Başka Klasöre İndir: diski takılı olmayan klasöre eklenen indirme diski bekler (sınamanın bağlama tablosu; gerçek
        // bir diske dokunulmaz) ve başka bir klasöre taşınınca özet orada da denetlenir. Yeni klasör kum havuzunda henüz
        // yazılabilir değil: aria2 boşta olduğu için yeniden başlatılır.
        let probe = FakeDiskProbe()
        let fakeDisk = "/Volumes/DescFakeChk-\(UUID().uuidString.prefix(6))"
        probe.attach(fakeDisk, name: "Chk Fake", uuid: "CHK-UUID-1")
        model.diskProbe = probe
        model.refreshDiskMounts()
        probe.eject(fakeDisk)
        try genuine.write(to: served.appendingPathComponent("later.pdf"))
        #expect(await model.add([try #require(LinkClassifier.classify(url("later.pdf")))],
                                directory: URL(fileURLWithPath: fakeDisk + "/In", isDirectory: true),
                                checksum: Self.expectedSHA256(genuine)).isEmpty)
        let laterID = try #require(model.transfers.first { $0.name == "later.pdf" }?.id)
        #expect(await waitUntil(model, timeout: 10) { model.transfer(laterID)?.status == .waitingForDisk })
        let elsewhere = fixture.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let pidBefore = await model.aria2.pid
        #expect(await model.downloadElsewhere(laterID, to: elsewhere))
        // aria2 yeni istemciyle sürdürüldü (eskiden "motora ulaşılamıyor" ile duraklatılmış kalıyordu).
        #expect(await model.aria2.pid != pidBefore, "kum havuzu yeni klasör için aria2'yi yeniden başlattı")
        #expect(model.shownToasts.last == settings.t(.toastDownloadElsewhere, "later.pdf"))
        let moved = try #require(model.transfers.first { $0.name == "later.pdf" })
        #expect(moved.id != laterID && model.records[moved.id]?.expectedChecksum == Self.expectedSHA256(genuine))
        let current = try #require(await model.aria2.client)
        #expect(try await current.options(of: moved.id.native)["checksum"] == Self.expectedSHA256(genuine).aria2Value)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(moved.id)?.status == .completed })
        #expect(model.transfer(moved.id)?.verification == .expectedChecksumMatched("sha-256"))
        #expect(try Data(contentsOf: elsewhere.appendingPathComponent("later.pdf")) == genuine)
    }

    /// Madde 507, gerçek aria2 ve yerel sunucuyla: Başka Klasöre İndir'in yeni klasörü için kum havuzu aria2'yi yeniden
    /// başlatır ve bu yeniden başlatma aria2'nin oturumunu kaybeder (kaydedilemeyen oturum: durdurmadan sonra silinir).
    /// İzin eklemeden önce istendiği için indirme yeni GID'iyle yeni klasörde sürer ve özetiyle biter ("GID … is not found" yok).
    @Test func z507DownloadElsewhereSurvivesARestartThatLosesTheSession() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)
        let served = fixture.root.appendingPathComponent("z507-served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let data = Self.pseudoRandom(count: 600_000, seed: 507)
        try data.write(to: served.appendingPathComponent("z507.bin"))
        let (_, port) = try await fixture.serve(served)

        // Diski takılı olmayan klasöre eklenen indirme diski bekler (sınamanın bağlama tablosu; gerçek bir diske dokunulmaz).
        let probe = FakeDiskProbe()
        let fakeDisk = "/Volumes/DescFakeZ507-\(UUID().uuidString.prefix(6))"
        probe.attach(fakeDisk, name: "Z507 Fake", uuid: "Z507-UUID-1")
        model.diskProbe = probe
        model.refreshDiskMounts()
        probe.eject(fakeDisk)
        #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/z507.bin"))],
                                directory: URL(fileURLWithPath: fakeDisk + "/In", isDirectory: true),
                                checksum: Self.expectedSHA256(data)).isEmpty)
        let waitingID = try #require(model.transfers.first { $0.name == "z507.bin" }?.id)
        #expect(await waitUntil(model, timeout: 10) { model.transfer(waitingID)?.status == .waitingForDisk })

        let session = fixture.root.appendingPathComponent("support/aria2/aria2.session")
        var restarts = 0
        model.engineStoppedForSandboxRestart = { kind in
            guard kind == .aria2 else { return }
            restarts += 1
            try? FileManager.default.removeItem(at: session)
        }
        let elsewhere = fixture.root.appendingPathComponent("z507-elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let pidBefore = await model.aria2.pid
        #expect(await model.downloadElsewhere(waitingID, to: elsewhere), "\(model.shownToasts)")
        #expect(restarts == 1, "kum havuzu yeni klasör için aria2'yi yeniden başlattı")
        #expect(await model.aria2.pid != pidBefore)
        #expect(model.shownToasts.last == fixture.settings.t(.toastDownloadElsewhere, "z507.bin"), "\(model.shownToasts)")
        let moved = try #require(model.transfers.first { $0.name == "z507.bin" })
        #expect(moved.id != waitingID && model.records[waitingID] == nil)
        #expect(await waitUntil(model, timeout: 60) { model.transfer(moved.id)?.status == .completed },
                "\(String(describing: model.transfer(moved.id)?.status)) \(model.shownToasts)")
        #expect(model.transfer(moved.id)?.verification == .expectedChecksumMatched("sha-256"))
        #expect(try Data(contentsOf: elsewhere.appendingPathComponent("z507.bin")) == data)
        await fixture.shutdown()
    }

    /// Madde 69: indirmeler sürerken çıkılıp yeniden açılınca aria2 özeti oturum dosyasından, uygulama kayıttan okur; uyan
    /// indirme doğrulanmış, uymayan hatalı biter (dosya yerinde).
    @Test func checksumSurvivesQuittingDuringTheDownload() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let www = fixture.root.appendingPathComponent("www", isDirectory: true)
        try FileManager.default.createDirectory(at: www, withIntermediateDirectories: true)
        let right = Self.pseudoRandom(count: 2_000_000, seed: 694)
        let wrong = Self.pseudoRandom(count: 2_000_000, seed: 695)
        try right.write(to: www.appendingPathComponent("right.bin"))
        try wrong.write(to: www.appendingPathComponent("wrong.bin"))
        let (server, port) = try await Self.slowServer(www, bwlimit: "300k")
        defer { Task { await server.terminate(gracePeriod: 2) } }
        for (name, checksum) in [("right.bin", Self.expectedSHA256(right)), ("wrong.bin", Self.expectedSHA256(right))] {
            #expect(await model.add([try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/\(name)"))], directory: fixture.downloads,
                                    checksum: checksum).isEmpty)
        }
        let rightID = try #require(model.transfers.first { $0.name == "right.bin" }?.id)
        let wrongID = try #require(model.transfers.first { $0.name == "wrong.bin" }?.id)
        #expect(await waitUntil(model, timeout: 30) {
            [rightID, wrongID].allSatisfy { model.transfer($0)?.status == .downloading && (model.transfer($0)?.completedBytes ?? 0) > 50_000 }
        })
        await model.prepareForTermination()
        let session = try String(contentsOf: fixture.root.appendingPathComponent("support/aria2/aria2.session"), encoding: .utf8)
        #expect(session.components(separatedBy: "checksum=" + Self.expectedSHA256(right).aria2Value).count == 3, "\(session)")

        let reopened = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        let second = reopened.model
        await second.launch()
        #expect(second.records[rightID]?.expectedChecksum == Self.expectedSHA256(right))
        #expect(second.records[wrongID]?.expectedChecksum == Self.expectedSHA256(right))
        let client = try #require(await second.aria2.client)
        #expect(try await client.options(of: rightID.native)["checksum"] == Self.expectedSHA256(right).aria2Value)
        #expect(await waitUntil(second, timeout: 90) {
            second.transfer(rightID)?.status == .completed && second.transfer(wrongID)?.status == .failed
        })
        #expect(second.transfer(rightID)?.verification == .expectedChecksumMatched("sha-256"))
        #expect(second.transfer(wrongID)?.verification == .expectedChecksumMismatch("sha-256"))
        #expect(second.transfer(wrongID)?.noteKey == .checksumMismatch)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("right.bin")) == right)
        #expect(try Data(contentsOf: fixture.downloads.appendingPathComponent("wrong.bin")) == wrong)
    }

    /// Madde 75, gerçek aria2 ve istekleri sayan yerel sunucuyla: aria2 hatalı indirmeleri (404, özet uyuşmazlığı) oturumuna
    /// yazar ve açılışta yeniden başlatırdı. Kaydı hatalı yazılan sonuç aria2'den silinir (çıkışta yazılan oturumda yoktur);
    /// uygulama bu ikisinin arasında kapandıysa (oturum aria2'nin kendi kaydıyla geri konur) aria2 başlamadan oturumdan
    /// çıkarılır. İki yeniden açılışta da sunucuya istek gitmez, satırlar hatalı kalır, bildirim gelmez, uymayan dosyanın
    /// baytları ve değişiklik tarihi aynı kalır; Yeniden Dene isteği yine gönderir.
    @Test func failedDownloadsAreNotRestartedFromTheSessionAtRelaunch() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let client = try #require(await model.aria2.client)
        let tampered = Self.pseudoRandom(count: 600_000, seed: 751)
        let server = try NamingHTTPServer(files: ["kit.bin": tampered], redirects: [:], dispositions: [:])
        // Hata eklemeden sonra gelsin: eklemenin kendi yenilemesi onu görmez.
        server.responseDelay = 1.5
        try await server.start()
        defer { server.stop() }
        // Uygulama hataları yalnızca test yenileyince görür; önce aria2 oturumunu kaydeder (15 sn'de bir yaptığı gibi).
        await model.stopRefreshLoop()
        #expect(await model.add([try #require(LinkClassifier.classify(server.url("files/gone.bin")))], directory: fixture.downloads).isEmpty)
        #expect(await model.add([try #require(LinkClassifier.classify(server.url("files/kit.bin")))], directory: fixture.downloads,
                                checksum: Self.expectedSHA256(Self.pseudoRandom(count: 600_000, seed: 752))).isEmpty)
        let goneID = try #require(model.transfers.first { $0.name == "gone.bin" }?.id)
        let kitID = try #require(model.transfers.first { $0.name == "kit.bin" }?.id)
        var errors: Set<String> = []
        for _ in 0..<200 where errors.count < 2 {
            errors = Set(((try? await client.statuses()) ?? []).filter { $0["status"]?.string == "error" }.compactMap { $0["gid"]?.string })
            if errors.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(errors == [goneID.native, kitID.native])
        try await client.saveSession()
        let sessionURL = fixture.root.appendingPathComponent("support/aria2/aria2.session")
        let savedByAria2 = try String(contentsOf: sessionURL, encoding: .utf8)
        #expect(savedByAria2.contains("gid=\(goneID.native)") && savedByAria2.contains("gid=\(kitID.native)"), "\(savedByAria2)")

        // Uygulama hataları görür: kayıtlar hatalı yazılır, sonuçlar aria2'den silinir; çıkışta yazılan oturumda yoktur.
        await model.refresh()
        let goneNote = model.transfer(goneID)?.noteKey
        #expect(model.transfer(goneID)?.status == .failed && model.transfer(kitID)?.noteKey == .checksumMismatch)
        let listed = Set(((try? await client.statuses()) ?? []).compactMap { $0["gid"]?.string })
        #expect(listed.isDisjoint(with: [goneID.native, kitID.native]), "aria2 hatalı sonuçları bıraktı: \(listed)")
        await model.prepareForTermination()
        let atQuit = try String(contentsOf: sessionURL, encoding: .utf8)
        #expect(!atQuit.contains(goneID.native) && !atQuit.contains(kitID.native), "\(atQuit)")
        let kept = fixture.downloads.appendingPathComponent("kit.bin")
        #expect(try Data(contentsOf: kept) == tampered)
        // Değişiklik tarihi geçmişe alınır: aria2 dosyaya yazarsa değişir.
        let stamp = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: kept.path)
        let requests = server.requestCount
        var notifications: [AppNotification] = []

        func expectNothingRestarted(_ model: AppModel, _ label: Comment) async throws {
            for _ in 0..<12 {
                await model.refresh()
                try await Task.sleep(for: .milliseconds(300))
            }
            #expect(server.requestCount == requests, "\(label): \(server.requestCount) istek, çıkışta \(requests)")
            #expect(model.transfer(goneID)?.status == .failed && model.transfer(goneID)?.noteKey == goneNote, label)
            #expect(model.transfer(kitID)?.status == .failed && model.transfer(kitID)?.noteKey == .checksumMismatch, label)
            #expect(try Data(contentsOf: kept) == tampered, label)
            #expect(try FileManager.default.attributesOfItem(atPath: kept.path)[.modificationDate] as? Date == stamp, label)
            #expect(notifications.isEmpty, label)
            let live = Set(((try? await model.aria2.client?.statuses()) ?? []).compactMap { $0["gid"]?.string })
            #expect(live.isDisjoint(with: [goneID.native, kitID.native]), label)
        }

        // 1) Olağan çıkıştan sonra.
        let first = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await first.shutdown() }
        first.settings.notifyOnFinish = true
        first.model.notificationSink = { notifications.append($0) }
        await first.model.launch()
        try await expectNothingRestarted(first.model, "olağan çıkıştan sonra")
        await first.shutdown()

        // 2) Kayıtlar yazıldıktan sonra, sonuçlar aria2'den silinmeden kapanmış uygulama: oturum aria2'nin kaydıyla geri konur.
        try Data(savedByAria2.utf8).write(to: sessionURL)
        let second = try await Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await second.cleanUp() }
        second.settings.notifyOnFinish = true
        second.model.notificationSink = { notifications.append($0) }
        await second.model.launch()
        try await expectNothingRestarted(second.model, "aria2'nin kaydettiği oturumla")

        // Yeniden Dene yine sunucuya gider (ve yine hata verir).
        await second.model.resumeTransfers([goneID])
        #expect(await waitUntil(second.model, timeout: 20) {
            server.requestCount > requests && second.model.transfers.first { $0.name == "gone.bin" }?.status == .failed
        })
    }
}

/// Madde 69, motorsuz: doğrulama ve not metinleri üç dilde, Yeniden Dene'den önce uymayan dosyanın Çöp Sepeti'ne taşınması
/// (yalnızca özeti uymamış aktarımda, yalnızca indirme klasörünün içinde; taşınamazsa hata).
@Suite @MainActor struct ChecksumModelTests {
    @Test func textsAndTheTrashStepBeforeARetry() throws {
        let store = try TestDefaults("DescarcatorChecksum")
        let defaults = store.defaults
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        }
        let settings = AppSettings(defaults: defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        var notes: Set<String> = []
        for language in [AppLanguage.tr, .en, .ro] {
            settings.language = language
            #expect(model.verificationText(.expectedChecksumMatched("sha-256")).contains("SHA-256"))
            #expect(model.verificationText(.expectedChecksumMismatch("sha-512")).contains("SHA-512"))
            notes.insert(settings.note(.checksumMismatch))
            #expect(settings.engineError(ChecksumRetryError.notMovedToTrash("a\u{202E}fdp.command")).contains("⟦U+202E⟧"))
        }
        #expect(notes.count == 3)

        let folder = support.appendingPathComponent("İndirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("kit.pdf")
        try Data("uymayan".utf8).write(to: file)
        try Data("denetim".utf8).write(to: URL(fileURLWithPath: file.path + ".aria2"))
        var record = TransferRecord(id: TransferID(engine: .aria2, native: "g1"), name: "kit.pdf", status: .failed,
                                    source: "https://example.com/kit.pdf", directory: folder.path, localPath: file.path)
        model.records[record.id] = record
        var trashed: [String] = []
        model.moveToTrash = { trashed.append($0.lastPathComponent) }
        // Başka bir nedenle hatalı indirme: hiçbir şey taşınmaz (aria2 `.aria2` dosyasıyla kaldığı yerden sürer).
        #expect(try model.trashChecksumMismatch(record.transfer, directory: folder) == nil)
        #expect(trashed.isEmpty)
        record.note = .checksumMismatch
        model.records[record.id] = record
        #expect(try model.trashChecksumMismatch(record.transfer, directory: folder) == "kit.pdf")
        #expect(trashed == ["kit.pdf", "kit.pdf.aria2"])
        model.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        #expect(throws: ChecksumRetryError.notMovedToTrash("kit.pdf")) { try model.trashChecksumMismatch(record.transfer, directory: folder) }
        // İndirme klasörünün dışındaki bir yol hiçbir zaman taşınmaz.
        record.localPath = support.appendingPathComponent("kit.pdf").path
        model.records[record.id] = record
        model.moveToTrash = { trashed.append($0.lastPathComponent) }
        #expect(throws: ChecksumRetryError.notMovedToTrash("kit.pdf")) { try model.trashChecksumMismatch(record.transfer, directory: folder) }
        #expect(trashed.count == 2)
    }
}
