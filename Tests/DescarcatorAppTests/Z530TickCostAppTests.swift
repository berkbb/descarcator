// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Birim kimliği sorularını sayan sahte sondaj (madde 530): klasör başına bir kez sorulduğu denetlenir.
final class Z530CountingDiskProbe: DiskProbing, @unchecked Sendable {
    let base: FakeDiskProbe
    private let lock = NSLock()
    private var identities = 0
    init(_ base: FakeDiskProbe) { self.base = base }
    func takeIdentityCount() -> Int { lock.withLock { defer { identities = 0 }; return identities } }
    func mounts() -> [MountEntry] { base.mounts() }
    func identity(ofVolumeAt mountPath: String) -> (uuid: String?, name: String?) {
        lock.withLock { identities += 1 }
        return base.identity(ofVolumeAt: mountPath)
    }
    func capacity(ofVolumeAt mountPath: String) -> DiskCapacity? { base.capacity(ofVolumeAt: mountPath) }
    func ejectInfo(ofVolumeAt mountPath: String) -> VolumeEjectInfo? { base.ejectInfo(ofVolumeAt: mountPath) }
}

/// Madde 530: yenilemenin ve listenin büyük listelerdeki işi. Önbelleklenen ya da bir kez hesaplanan her sonuç, girdisi
/// değiştikten sonra da önbelleksiz hesaplamayla aynıdır: liste sırası, disk denetimi (aynı klasörde farklı kayıtlı birim de),
/// FAT32 sınırı, kum havuzunun eksik izinleri (klasör sembolik bağa dönünce de) ve karşılama ekranı. Motor başlatılmaz.
@Suite @MainActor struct Z530TickCostTests {
    struct Setup {
        let model: AppModel
        let settings: AppSettings
        let store: TestDefaults
        let root: URL
        func cleanUp() {
            store.remove()
            try? FileManager.default.removeItem(at: root)
        }
        func folder(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    private func makeSetup() throws -> Setup {
        let store = try TestDefaults("DescarcatorZ530Tick")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home/Library", isDirectory: true), withIntermediateDirectories: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        settings.notifyOnFinish = false
        settings.downloadDirectory = root.appendingPathComponent("Downloads", isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: root.appendingPathComponent("support", isDirectory: true),
                             keychain: RcloneKeychain(keychain: root.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.sandboxHome = root.appendingPathComponent("home", isDirectory: true)
        model.notificationSink = { _ in }
        return Setup(model: model, settings: settings, store: store, root: root)
    }

    /// Liste sırası: anahtar satır başına bir kez okunsa da sıra eski karşılaştırmanınkiyle aynıdır (eşit anahtarlarda kimlik).
    @Test func z530ListOrderMatchesTheComparatorAfterEveryChange() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        for index in 0..<40 {
            let engine: EngineKind = [.aria2, .transmission, .rclone][index % 3]
            let id = TransferID(engine: engine, native: String(format: "z530-%04d", (index * 17) % 40))
            model.records[id] = TransferRecord(id: id, name: "t\(index)", status: index % 7 == 0 ? .stopped : .paused,
                                               addedAt: Date(timeIntervalSince1970: Double(1_790_000_000 + (index * 7) % 13)),
                                               queueOrder: index % 4 == 0 ? nil : Double(index % 5))
        }
        func expected() -> [TransferID] {
            let key = { (transfer: Transfer) in model.records[transfer.id]?.queueKey ?? (transfer.addedAt ?? .distantPast).timeIntervalSince1970 }
            return model.transfers.sorted { (key($0), $0.id) < (key($1), $1.id) }.map(\.id)
        }
        model.rebuildTransfers()
        #expect(model.transfers.count == 40)
        #expect(model.transfers.map(\.id) == expected())
        // Sıra yeri değişen, eklenme zamanına düşen ve yeni eklenen kayıtlar.
        let first = model.transfers[0].id
        model.records[first]?.queueOrder = 99
        let second = model.transfers[1].id
        model.records[second]?.queueOrder = nil
        let added = TransferID(engine: .aria2, native: "z530-new")
        model.records[added] = TransferRecord(id: added, name: "new", status: .queued, queueOrder: 2)
        model.rebuildTransfers()
        #expect(model.transfers.count == 41)
        #expect(model.transfers.map(\.id) == expected())
        #expect(model.transfers.last?.id != first || model.records[first]?.queueKey == 99)
    }

    /// Disk denetimi: klasörün durumu (klasör, kayıtlı birim) başına bir kez hesaplanır; birim kimliği klasör başına bir kez
    /// sorulur. Aynı klasörde başka bir diskin UUID'siyle kaydedilmiş aktarım yine bekler; disk çıkınca sonuç önbelleksiz
    /// hesaplamayla aynıdır.
    @Test func z530DiskChecksAreOncePerFolderAndMatchTheUncachedState() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let usb = try setup.folder("usb")
        let fake = FakeDiskProbe()
        fake.attach(usb.path, name: "Z530USB", uuid: "Z530-USB")
        let probe = Z530CountingDiskProbe(fake)
        model.diskProbe = probe
        let folderA = try setup.folder("usb/a"), folderB = try setup.folder("usb/b"), local = try setup.folder("local")
        let usbVolume = DiskVolume(mountPath: usb.path, name: "Z530USB", uuid: "Z530-USB")
        let otherVolume = DiskVolume(mountPath: usb.path, name: "Z530USB", uuid: "Z530-OTHER")
        var live: [TransferID: Transfer] = [:]
        func add(_ native: String, _ folder: URL, volume: DiskVolume?, order: Double) -> TransferID {
            let id = TransferID(engine: .aria2, native: native)
            var record = TransferRecord(id: id, name: "\(native).bin", status: .downloading, directory: folder.path, totalBytes: 1_000,
                                        completedBytes: 10, queueOrder: order)
            record.volume = volume
            model.records[id] = record
            live[id] = record.transfer
            return id
        }
        let a1 = add("a1", folderA, volume: nil, order: 0)
        let a2 = add("a2", folderA, volume: nil, order: 1)
        let b1 = add("b1", folderB, volume: usbVolume, order: 2)
        let b2 = add("b2", folderB, volume: otherVolume, order: 3)
        let l1 = add("l1", local, volume: nil, order: 4)
        model.rebuildTransfers(live: live)

        func expectedMissing() -> Set<TransferID> {
            Set(model.records.values.filter { record in
                record.diskWait == nil && model.diskState(for: record).map { $0.isRemovable && !$0.isMounted } == true
            }.map(\.id))
        }
        model.refreshDiskMounts()
        let missingBefore = expectedMissing()
        #expect(missingBefore == [b2], "başka bir diskin UUID'si: takılı sayılmaz")
        _ = probe.takeIdentityCount()
        await model.checkDisks(live: live)
        #expect(probe.takeIdentityCount() == 3, "kimlik (klasör, kayıtlı birim) başına bir kez: a, b + USB, b + başka disk")
        #expect(Set(model.records.values.filter { $0.status == .waitingForDisk }.map(\.id)) == missingBefore)
        #expect(model.records[b2]?.diskWait?.reason == .diskMissing)
        #expect(model.records[a1]?.volume == usbVolume && model.records[a2]?.volume == usbVolume, "disk ilk görüldüğünde kayda yazılır")
        #expect(model.records[l1]?.volume == nil && model.records[l1]?.status == .downloading)

        // Disk çıktı: bekleyenler önbelleksiz hesaplamanınkiyle aynıdır.
        fake.eject(usb.path)
        model.refreshDiskMounts()
        let missingAfter = expectedMissing()
        #expect(missingAfter == [a1, a2, b1])
        await model.checkDisks(live: live)
        #expect(Set(model.records.values.filter { $0.status == .waitingForDisk }.map(\.id)) == missingAfter.union([b2]))
        #expect(model.records[l1]?.status == .downloading)
    }

    /// FAT32 sınırı: dosya sistemi klasör başına bir kez aranır; durdurulanlar indirme başına aramanın seçtikleridir.
    @Test func z530TooLargeForFatIsDecidedPerFolderAsBefore() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let fat = try setup.folder("fat")
        let fake = FakeDiskProbe()
        fake.attach(fat.path, name: "Z530FAT", uuid: "Z530-FAT", type: "msdos")
        model.diskProbe = fake
        var trashed: [URL] = []
        model.moveToTrash = { trashed.append($0) }
        let fatA = try setup.folder("fat/a"), fatB = try setup.folder("fat/b"), local = try setup.folder("local")
        var live: [TransferID: Transfer] = [:]
        func add(_ native: String, _ folder: URL, size: Int64) -> TransferID {
            let id = TransferID(engine: .aria2, native: native)
            let record = TransferRecord(id: id, name: "\(native).bin", status: .downloading, directory: folder.path, totalBytes: size)
            model.records[id] = record
            live[id] = record.transfer
            return id
        }
        let big1 = add("big1", fatA, size: 5 << 30), big2 = add("big2", fatA, size: 5 << 30), small = add("small", fatA, size: 1 << 30)
        let big3 = add("big3", fatB, size: 5 << 30), bigLocal = add("bigLocal", local, size: 5 << 30)
        let mounts = fake.mounts()
        let expected = Set(live.values.filter { transfer in
            DestinationFileSystem.of(folder: transfer.directory!.path, mounts: mounts).maxFileSize.map { (transfer.totalBytes ?? 0) > $0 } == true
        }.map(\.id))
        #expect(expected == [big1, big2, big3])
        await model.stopLinksTooLargeForDisk(live: &live)
        #expect(Set(model.records.values.filter { $0.note == .tooLargeForFat && $0.status == .failed }.map(\.id)) == expected)
        #expect(Set(live.keys) == [small, bigLocal])
        #expect(trashed.isEmpty, "dosyası olmayan indirme için Çöp Sepeti'ne bir şey taşınmaz")
    }

    /// Kum havuzunun eksik izinleri: kuralların yanıtı kum havuzu başına saklansa da sonuç her girdi değişiminden sonra
    /// önbelleksiz hesaplamayla aynıdır: yeni klasör, başka bir kum havuzu ve sembolik bağa dönen klasör (yol her
    /// çağrıda çözülür, eski yanıt geçmez).
    @Test func z530MissingGrantsMatchTheUncachedVerdicts() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let folderA = try setup.folder("A"), folderB = try setup.folder("B"), folderD = try setup.folder("D")
        let folderC = setup.root.appendingPathComponent("C", isDirectory: true)
        func add(_ native: String, _ folder: URL) {
            let id = TransferID(engine: .aria2, native: native)
            model.records[id] = TransferRecord(id: id, name: "\(native).bin", status: .paused, directory: folder.path)
        }
        add("a", folderA)
        add("b", folderB)
        func sandbox() throws -> EngineSandbox {
            EngineSandbox.make(executable: URL(fileURLWithPath: "/usr/bin/true"), writableFolders: [], setup: try #require(model.sandboxSetup(for: .aria2)))
        }
        func uncached(_ sandbox: EngineSandbox) -> [String] {
            Set(model.requiredWritableFolders(for: .aria2).map { $0.standardizedFileURL.path })
                .filter { !sandbox.allowsWriting(into: URL(fileURLWithPath: $0, isDirectory: true)) }.map { "w:" + $0 }.sorted()
        }
        let first = try sandbox()
        #expect(model.missingGrants(.aria2, in: first).isEmpty && uncached(first).isEmpty)
        #expect(model.missingGrants(.aria2, in: first).isEmpty, "saklanan yanıtla da")

        add("c", folderC)
        #expect(model.missingGrants(.aria2, in: first) == uncached(first))
        #expect(model.missingGrants(.aria2, in: first) == ["w:" + folderC.standardizedFileURL.path])

        let second = try sandbox()
        #expect(model.missingGrants(.aria2, in: second).isEmpty && uncached(second).isEmpty)
        #expect(model.missingGrants(.aria2, in: first) == uncached(first), "başka bir kum havuzunun yanıtı geçmez")
        #expect(model.missingGrants(.aria2, in: second).isEmpty)

        // A, kum havuzunun bilmediği bir klasöre giden sembolik bağ oldu: gerçek yolu yeniden çözülür.
        try FileManager.default.removeItem(at: folderA)
        try FileManager.default.createSymbolicLink(at: folderA, withDestinationURL: folderD)
        #expect(model.missingGrants(.aria2, in: second) == uncached(second))
        #expect(model.missingGrants(.aria2, in: second).contains("w:" + folderA.standardizedFileURL.path))
        // Bağ kalkıp klasör geri gelince yine verilir.
        try FileManager.default.removeItem(at: folderA)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        #expect(model.missingGrants(.aria2, in: second).isEmpty && uncached(second).isEmpty)
    }

    /// Karşılama ekranı: `showsWelcome` her süzgeçte, etikette, sunucuda ve aramada boş hâlin `.welcome` olmasıyla aynıdır.
    @Test func z530WelcomeMatchesTheEmptyState() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let selections: [SidebarItem] = [.home, .filter(.all), .filter(.downloading), .filter(.waitingForDisk), .label("z530"), .remote("z530-nas")]
        func check(_ note: String) {
            for selection in selections {
                model.sidebarSelection = selection
                for query in ["", "file", "yok"] {
                    model.searchText = query
                    #expect(model.showsWelcome == (model.transferListEmptyState == .welcome), "\(note) \(selection) '\(query)'")
                }
            }
        }
        check("empty")
        model.sidebarSelection = .filter(.all)
        model.searchText = ""
        #expect(model.showsWelcome)
        let id = TransferID(engine: .aria2, native: "z530-file")
        model.records[id] = TransferRecord(id: id, name: "file.bin", status: .paused, labels: ["z530"])
        model.rebuildTransfers()
        check("one transfer")
        model.sidebarSelection = .filter(.all)
        model.searchText = ""
        #expect(!model.showsWelcome)
    }

    /// Ana sayfa (Arhivar'daki gibi): aktarım varken de karşılama ekranı gösterilir, liste istenmez; ana sayfadayken eklenen
    /// yeni aktarım listeye ("Tümü") geçirir, var olan kaydın güncellenmesi geçirmez.
    @Test func theHomePageShowsWelcomeAndLeavesForANewTransfer() throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let id = TransferID(engine: .aria2, native: "home-file")
        model.insertRecord(TransferRecord(id: id, name: "file.bin", status: .paused))
        model.rebuildTransfers()
        #expect(!model.showsWelcome)
        model.sidebarSelection = .home
        #expect(model.showsWelcome && model.visibleTransfers.isEmpty && !model.isBrowsingRemote)
        model.insertRecord(TransferRecord(id: id, name: "file.bin", status: .paused))
        #expect(model.sidebarSelection == .home)
        model.insertRecord(TransferRecord(id: TransferID(engine: .aria2, native: "home-new"), name: "new.bin", status: .paused))
        #expect(model.sidebarSelection == .filter(.all))
    }

    /// ⌫ (Kaldır komutu) tarayıcıda seçili öğelerin silinmesini sorar ve listenin görünmeyen seçimini kaldırmaz; seçim yokken,
    /// ad değiştirilirken ve metin düzenlenirken bir şey yapmaz; listede eskisi gibi seçili aktarımı kaldırır.
    @Test func theRemoveCommandDeletesInTheBrowserAndNeverTheHiddenListSelection() async throws {
        let setup = try makeSetup()
        defer { setup.cleanUp() }
        let model = setup.model
        let id = TransferID(engine: .aria2, native: "remove-file")
        model.insertRecord(TransferRecord(id: id, name: "file.bin", status: .completed))
        model.rebuildTransfers()
        model.selection = [id]
        let remote = RemoteConnection(name: "remove-nas", type: "ftp")
        let entries = ["a.txt", "b.txt"].map { RemoteEntry(path: $0, name: $0, size: 1, modified: nil, isDirectory: false) }
        let session = model.mainBrowser
        session.browser = RemoteBrowserState(remote: remote, path: "", entries: entries)
        model.sidebarSelection = .remote(remote.name)

        #expect(!model.canRemoveSelection(in: session))
        model.removeSelectionCommand(in: session, editingText: false)
        #expect(model.alert == nil && model.transfers.count == 1)

        session.selection = [entries[0].id]
        #expect(model.canRemoveSelection(in: session))
        model.removeSelectionCommand(in: session, editingText: true)
        #expect(model.alert == nil)
        session.renamingEntry = entries[0].id
        #expect(!model.canRemoveSelection(in: session))
        model.removeSelectionCommand(in: session, editingText: false)
        #expect(model.alert == nil)
        session.renamingEntry = nil
        model.removeSelectionCommand(in: session, editingText: false)
        // Ana pencerenin tarayıcısının sorusu pencerenin uyarısıdır.
        #expect(model.alert?.isDestructive == true && model.transfers.count == 1)
        model.alert = nil

        model.sidebarSelection = .filter(.all)
        #expect(model.canRemoveSelection(in: nil))
        model.removeSelectionCommand(in: nil, editingText: false)
        // Kaldırma motoru bekler; liste kısa süre sonra boşalır.
        for _ in 0..<100 where !model.transfers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.transfers.isEmpty)
    }
}
