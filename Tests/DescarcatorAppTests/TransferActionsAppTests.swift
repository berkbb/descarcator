// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Satırdaki düğmelerin durumlara göre gösterimi (motor gerekmez).
@Suite @MainActor struct TransferRowActionTests {
    private func transfer(_ status: TransferStatus, _ engine: EngineKind = .aria2, direction: TransferDirection = .download) -> Transfer {
        Transfer(id: TransferID(engine: engine, native: "x"), name: "x", status: status, direction: direction)
    }

    @Test func rowActionsFollowTheStatus() {
        let running = TransferRowActions(toggle: .pause, stop: .cancel, removeAsks: true)
        for (status, engine) in [(TransferStatus.downloading, EngineKind.aria2), (.queued, .aria2), (.queued, .transmission),
                                 (.fetchingMetadata, .transmission), (.checking, .transmission), (.downloading, .rclone)] {
            #expect(AppModel.rowActions(for: transfer(status, engine)) == running, "\(engine) \(status)")
        }
        #expect(AppModel.rowActions(for: transfer(.uploading, .rclone, direction: .upload)) == running)
        // Gönderilen torrent: yalnızca Göndermeyi Durdur (duraklatmak aynı işi yapardı); bitmemiş sayılır, ✕ sorar.
        #expect(AppModel.rowActions(for: transfer(.seeding, .transmission)) == TransferRowActions(toggle: nil, stop: .stopSeeding, removeAsks: true))
        #expect(AppModel.rowActions(for: transfer(.paused)) == TransferRowActions(toggle: .resume, stop: nil, removeAsks: true))
        #expect(AppModel.rowActions(for: transfer(.failed)) == TransferRowActions(toggle: .retry, stop: nil, removeAsks: false))
        #expect(AppModel.rowActions(for: transfer(.completed)) == TransferRowActions(toggle: nil, stop: nil, removeAsks: false))
        // Biten torrent yeniden gönderilebilir.
        #expect(AppModel.rowActions(for: transfer(.completed, .transmission)) == TransferRowActions(toggle: .resume, stop: nil, removeAsks: false))
        for engine in EngineKind.allCases {
            #expect(AppModel.rowActions(for: transfer(.stopped, engine)) == TransferRowActions(toggle: nil, stop: nil, removeAsks: false))
        }
    }
}

/// Aktarım listesinin işleri, gerçek motorlarla ve yalnızca bu Mac'te: HTTP yerel `rclone serve http`'den, torrentler
/// izleyicisiz (eş yok), sunucu bağlantısı yerel bir klasörü gösteren alias. Çöp Sepeti yerine testin klasörü kullanılır.
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct TransferActionsAppTests {
    /// Verilen boyutlarda dosyalarla bir klasör.
    static func folder(_ fixture: Fixture, _ name: String, files: [String: Int]) throws -> URL {
        let folder = fixture.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (file, size) in files { try Data(repeating: 7, count: size).write(to: folder.appendingPathComponent(file)) }
        return folder
    }

    /// `folder`'ı gösteren "sunucu" bağlantısını tarayıcıda açar ve `count` öğe listelenene kadar bekler.
    static func browse(_ fixture: Fixture, _ folder: URL, count: Int) async throws {
        let model = fixture.model
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "sunucu", type: "alias", parameters: ["remote": folder.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("sunucu")
        model.selectRemote("sunucu")
        #expect(await waitUntil(model, timeout: 10) { model.browser?.entries.count == count })
    }

    static func link(_ port: UInt16, _ name: String) throws -> ClassifiedLink {
        try #require(LinkClassifier.classify("http://127.0.0.1:\(port)/\(name)"))
    }

    /// Verisi diskte olmayan (indirilecek) ya da olan (gönderilecek) izleyicisiz torrent.
    static func torrent(_ fixture: Fixture, _ name: String, seeded: Bool) throws -> ClassifiedLink {
        let payload = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ name.count) })
        if seeded { try payload.write(to: fixture.downloads.appendingPathComponent(name)) }
        let file = fixture.root.appendingPathComponent("\(name).torrent")
        try makeTorrent(name: name, data: payload).write(to: file)
        return try #require(LinkClassifier.classify(file.path))
    }

    /// Aktarım motorun listesinde mi (aria2: kaldırılmamış GID, Transmission: torrent).
    static func engineHas(_ model: AppModel, _ id: TransferID) async -> Bool {
        switch id.engine {
        case .aria2:
            let statuses = (try? await model.aria2.client?.statuses()) ?? []
            return statuses.contains { $0["gid"]?.string == id.native && $0["status"]?.string != "removed" }
        case .transmission:
            let torrents = (try? await model.transmission.client?.torrents()) ?? []
            return torrents.contains { $0["hashString"]?.string == id.native }
        case .rclone:
            return false
        }
    }

    /// Motor aktarımı bırakana kadar bekler (en çok 15 sn).
    static func engineDropped(_ model: AppModel, _ id: TransferID) async -> Bool {
        for _ in 0..<60 {
            if await !engineHas(model, id) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// rclone hiçbir dosya aktarmıyor (`core/stats` → `transferring` boş; durdurulan iş en çok 30 sn beklenir).
    /// `job/list`'in `runningIds`'i kendi çağrısını da (rc çağrıları birer iştir) içerdiği için kullanılmaz.
    static func rcloneBecomesIdle(_ model: AppModel) async -> Bool {
        var transferring: [JSONValue] = []
        for _ in 0..<120 {
            guard let client = await model.rclone.client, let stats = try? await client.call("core/stats") else { return false }
            transferring = stats["transferring"]?.array ?? []
            if transferring.isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("rclone hâlâ aktarıyor: \(transferring)")
        return false
    }

    static func id(_ model: AppModel, _ name: String) throws -> TransferID {
        try #require(model.transfers.first { $0.name == name }?.id, "\(name) listede yok")
    }

    static func status(_ model: AppModel, _ name: String) -> TransferStatus? {
        model.transfers.first { $0.name == name }?.status
    }

    /// Durdur: her motorda sıradaki ve etkin aktarım önce sorulup iptal edilir ve "durduruldu" olarak listede kalır;
    /// motor bırakır, sıradaki hiç başlamaz, yarım veri yerinde kalır (ya da seçilirse Çöp Sepeti'ne taşınır). Gönderilen
    /// torrent sorulmadan durur ve "bitti" olur. Durdurulanlar uygulama yeniden açılınca da durdurulmuş kalır.
    @Test func stopCancelsQueuedAndActiveTransfersOfEveryEngine() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        // Her motorda tek etkin aktarım (ikincisi sırada); yavaş aktarım (yerelden yerele rclone iki yönü de sınırlar).
        settings.maxActiveDownloads = 1
        settings.downloadLimitKB = 100
        settings.uploadLimitKB = 100
        let model = fixture.model
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        for kind in EngineKind.allCases {
            try #require(model.engineStates[kind]?.isRunning == true, "\(kind): \(String(describing: model.engineStates[kind]))")
        }

        let www = try Self.folder(fixture, "www", files: ["a1.bin": 20_000_000, "a2.bin": 20_000_000, "a3.bin": 20_000_000])
        let (_, port) = try await fixture.serve(www)
        for name in ["a1.bin", "a2.bin", "a3.bin"] { _ = await model.add([try Self.link(port, name)], directory: fixture.downloads) }
        _ = await model.add([try Self.torrent(fixture, "seed.bin", seeded: true)], directory: fixture.downloads)
        for name in ["t1.bin", "t2.bin"] { _ = await model.add([try Self.torrent(fixture, name, seeded: false)], directory: fixture.downloads) }
        let served = try Self.folder(fixture, "server", files: ["r1.bin": 12_000_000, "r2.bin": 12_000_000])
        try await Self.browse(fixture, served, count: 2)
        model.download(try #require(model.browser?.entries))

        let ready = await waitUntil(model, timeout: 40) {
            Self.status(model, "a1.bin") == .downloading && (model.transfers.first { $0.name == "a1.bin" }?.completedBytes ?? 0) > 0
                && Self.status(model, "a2.bin") == .queued && Self.status(model, "a3.bin") == .queued
                && Self.status(model, "t1.bin") == .downloading && Self.status(model, "t2.bin") == .queued
                && Self.status(model, "r1.bin") == .downloading && Self.status(model, "r2.bin") == .queued
                && Self.status(model, "seed.bin") == .seeding
        }
        try #require(ready)
        for name in ["a1.bin", "a2.bin", "t1.bin", "t2.bin", "r1.bin", "r2.bin"] {
            let transfer = try #require(model.transfers.first { $0.name == name })
            #expect(AppModel.rowActions(for: transfer) == TransferRowActions(toggle: .pause, stop: .cancel, removeAsks: true), "\(name)")
        }

        // Gönderilen torrent sorulmadan durur, "bitti" olur; veri yerinde, yeniden gönderilebilir.
        let seed = try Self.id(model, "seed.bin")
        model.requestStop([seed])
        #expect(model.alert == nil)
        #expect(await waitUntil(model) { model.transfer(seed)?.status == .completed })
        #expect(await Self.engineHas(model, seed), "torrent Transmission'da kalır")
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("seed.bin").path))
        #expect(AppModel.rowActions(for: try #require(model.transfer(seed))) == TransferRowActions(toggle: .resume, stop: nil, removeAsks: false))

        // Sıradakiler: önce sorulur, onaydan hemen sonra "durduruldu"; motor bırakır, hiç başlamaz.
        for name in ["a2.bin", "t2.bin", "r2.bin"] {
            let id = try Self.id(model, name)
            model.requestStop([id])
            let alert = try #require(model.alert, "\(name): önce sorulmalı")
            #expect(alert.title == settings.t(.stopTitleOne, name) && alert.actionTitle == settings.t(.stopButton))
            #expect(alert.secondaryTitle == settings.t(.stopAndTrashButton) && alert.secondaryIsDestructive && !alert.isDestructive)
            #expect(alert.message.contains(settings.t(.stopMessageRclone)) == (id.engine == .rclone))
            model.alert = nil
            let action = try #require(alert.action)
            action()
            #expect(model.transfer(id)?.status == .stopped, "\(name): liste beklemeden güncellenir")
            #expect(await Self.engineDropped(model, id), "\(name): motor bırakmalı")
        }

        // Etkinler: aria2 ve Transmission veriyi bırakır; rclone işi durur.
        for name in ["a1.bin", "t1.bin", "r1.bin"] {
            let id = try Self.id(model, name)
            model.requestStop([id])
            let action = try #require(model.alert?.action)
            model.alert = nil
            action()
            #expect(await waitUntil(model) { model.transfer(id)?.status == .stopped }, "\(name)")
            #expect(await Self.engineDropped(model, id), "\(name): motor bırakmalı")
        }
        #expect(await Self.rcloneBecomesIdle(model), "durdurulan rclone işi kalmamalı")
        let partial = fixture.downloads.appendingPathComponent("a1.bin")
        #expect(FileManager.default.fileExists(atPath: partial.path), "yarım veri yerinde kalır")
        #expect(trash.items.isEmpty)

        // a1 durunca sıradaki a3 başlar; "Durdur ve Yarım Verileri Çöp Sepeti'ne Taşı" yalnızca onun öğelerini taşır.
        #expect(await waitUntil(model) { (model.transfers.first { $0.name == "a3.bin" }?.completedBytes ?? 0) > 0 })
        let a3 = try Self.id(model, "a3.bin")
        model.requestStop([a3])
        let trashAction = try #require(model.alert?.secondaryAction)
        model.alert = nil
        trashAction()
        #expect(await waitUntil(model) { model.transfer(a3)?.status == .stopped && !trash.items.isEmpty })
        #expect(trash.items.map(\.lastPathComponent).contains("a3.bin"))
        #expect(trash.items.allSatisfy { $0.lastPathComponent.hasPrefix("a3.bin") }, "\(trash.items)")
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("a3.bin").path))
        #expect(FileManager.default.fileExists(atPath: partial.path))

        // Yenilemeler durdurulanları geri çevirmez; sıradaki rclone aktarımı başlatılmaz.
        let stopped = ["a1.bin", "a2.bin", "a3.bin", "t1.bin", "t2.bin", "r1.bin", "r2.bin"]
        for _ in 0..<4 {
            await model.refresh()
            try await Task.sleep(for: .milliseconds(300))
        }
        for name in stopped { #expect(Self.status(model, name) == .stopped, "\(name)") }
        #expect(!FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("r2.bin").path), "hiç başlamadı")
        #expect(model.count(for: .all) == 8 && model.count(for: .downloading) == 0 && model.count(for: .failed) == 0)

        // Uygulama yeniden açılınca durdurulanlar listede ve durdurulmuş kalır (motorda yokları "hata" sayılmaz).
        await fixture.shutdown()
        let reopened = try Fixture(root: fixture.root, suite: fixture.suite, keychain: fixture.keychain)
        defer { await reopened.cleanUp() }
        await reopened.model.launch()
        #expect(await waitUntil(reopened.model) { reopened.model.transfers.count == 8 && Self.status(reopened.model, "seed.bin") == .completed })
        for _ in 0..<3 { await reopened.model.refresh() }
        for name in stopped { #expect(Self.status(reopened.model, name) == .stopped, "\(name) yeniden açılınca") }
        #expect(FileManager.default.fileExists(atPath: partial.path))
    }

    /// Satırdaki ✕: biten aktarımlar sorulmadan listeden kalkar; bitmemişler (etkin, duraklatılmış, gönderilen) önce
    /// sorulur. "Kaldır" motoru durdurur ve veriyi bırakır; "Kaldır ve Verileri Çöp Sepeti'ne Taşı" yalnızca indirmenin
    /// kendi öğelerini taşır; yüklemelerde Çöp Sepeti seçeneği yoktur ve yerel dosyaya dokunulmaz.
    @Test func inlineRemoveAsksOnlyForUnfinishedTransfers() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let settings = fixture.settings
        settings.downloadLimitKB = 100
        settings.uploadLimitKB = 100
        let model = fixture.model
        let trash = AppModelTests.FakeTrash(fixture.root.appendingPathComponent("cop", isDirectory: true))
        model.moveToTrash = { try trash.move($0) }
        await model.launch()
        for kind in EngineKind.allCases {
            try #require(model.engineStates[kind]?.isRunning == true, "\(kind): \(String(describing: model.engineStates[kind]))")
        }
        let www = try Self.folder(fixture, "www", files: ["kucuk.bin": 50_000, "b1.bin": 20_000_000, "b2.bin": 20_000_000,
                                                          "b3.bin": 20_000_000])
        let (_, port) = try await fixture.serve(www)

        // Biten aktarım: sorulmadan kalkar, dosya yerinde.
        _ = await model.add([try Self.link(port, "kucuk.bin")], directory: fixture.downloads)
        #expect(await waitUntil(model) { Self.status(model, "kucuk.bin") == .completed })
        model.requestRemoveFromList([try Self.id(model, "kucuk.bin")])
        #expect(model.alert == nil)
        #expect(await waitUntil(model) { Self.status(model, "kucuk.bin") == nil })
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("kucuk.bin").path))

        // Etkin indirmeler: önce sorulur. aria2'nin toplam hız sınırı paylaşılmaz; indirmeler sırayla veri alır.
        func receiving(_ name: String) async -> Bool {
            await waitUntil(model) { (model.transfers.first { $0.name == name }?.completedBytes ?? 0) > 0 }
        }
        _ = await model.add([try Self.link(port, "b1.bin")], directory: fixture.downloads)
        #expect(await receiving("b1.bin"))
        let b1 = try Self.id(model, "b1.bin")
        model.requestRemoveFromList([b1])
        let alert = try #require(model.alert)
        #expect(alert.title == settings.t(.removeAskTitleOne, "b1.bin") && alert.actionTitle == settings.t(.removeAskButton))
        #expect(alert.secondaryTitle == settings.t(.removeAskTrashButton) && alert.secondaryIsDestructive)
        #expect(model.transfer(b1) != nil, "sormadan kaldırılmaz")
        model.alert = nil
        let keep = try #require(alert.action)
        keep()
        #expect(await waitUntil(model) { model.transfer(b1) == nil })
        #expect(await Self.engineDropped(model, b1))
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("b1.bin").path), "veri yerinde kalır")
        #expect(trash.items.isEmpty)

        _ = await model.add([try Self.link(port, "b2.bin")], directory: fixture.downloads)
        #expect(await receiving("b2.bin"))
        let b2 = try Self.id(model, "b2.bin")
        model.requestRemoveFromList([b2])
        let toTrash = try #require(model.alert?.secondaryAction)
        model.alert = nil
        toTrash()
        #expect(await waitUntil(model) { model.transfer(b2) == nil && !trash.items.isEmpty })
        #expect(trash.items.allSatisfy { $0.lastPathComponent.hasPrefix("b2.bin") } && trash.items.map(\.lastPathComponent).contains("b2.bin"))
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("b1.bin").path))

        // Duraklatılan aktarım bitmemiş iştir: sorulur; vazgeçilince listede kalır.
        _ = await model.add([try Self.link(port, "b3.bin")], directory: fixture.downloads)
        #expect(await receiving("b3.bin"))
        let b3 = try Self.id(model, "b3.bin")
        model.pause([b3])
        #expect(await waitUntil(model) { model.transfer(b3)?.status == .paused })
        model.requestRemoveFromList([b3])
        #expect(model.alert != nil)
        model.alert = nil
        // Durdurulan aktarım bitmiştir: sorulmadan kalkar.
        model.resume([b3])
        #expect(await waitUntil(model) { model.transfer(b3)?.status == .downloading })
        model.requestStop([b3])
        let stop = try #require(model.alert?.action)
        model.alert = nil
        stop()
        #expect(await waitUntil(model) { model.transfer(b3)?.status == .stopped })
        model.requestRemoveFromList([b3])
        #expect(model.alert == nil)
        #expect(await waitUntil(model) { model.transfer(b3) == nil })
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("b3.bin").path))

        // Gönderilen torrent: sorulur; "Kaldır" Transmission'dan kaldırır, veri yerinde.
        _ = await model.add([try Self.torrent(fixture, "paylasim.bin", seeded: true)], directory: fixture.downloads)
        #expect(await waitUntil(model) { Self.status(model, "paylasim.bin") == .seeding })
        let seed = try Self.id(model, "paylasim.bin")
        model.requestRemoveFromList([seed])
        let removeSeed = try #require(model.alert?.action)
        model.alert = nil
        removeSeed()
        #expect(await waitUntil(model) { model.transfer(seed) == nil })
        #expect(await Self.engineDropped(model, seed))
        #expect(FileManager.default.fileExists(atPath: fixture.downloads.appendingPathComponent("paylasim.bin").path))

        // Etkin yükleme: sorulur, Çöp Sepeti seçeneği yoktur; yerel dosyaya dokunulmaz.
        let server = try Self.folder(fixture, "server", files: [:])
        try await Self.browse(fixture, server, count: 0)
        let local = fixture.root.appendingPathComponent("yukle.bin")
        try Data(repeating: 4, count: 12_000_000).write(to: local)
        model.requestUpload([local])
        #expect(await waitUntil(model) { model.transfers.contains { $0.direction == .upload && $0.status == .uploading } })
        let upload = try #require(model.transfers.first { $0.direction == .upload }?.id)
        model.requestRemoveFromList([upload])
        let uploadAlert = try #require(model.alert)
        #expect(uploadAlert.secondaryTitle == nil && uploadAlert.secondaryAction == nil)
        model.alert = nil
        let removeUpload = try #require(uploadAlert.action)
        removeUpload()
        #expect(await waitUntil(model) { model.transfer(upload) == nil })
        #expect(await Self.rcloneBecomesIdle(model))
        #expect((try? local.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 12_000_000)
    }
}
