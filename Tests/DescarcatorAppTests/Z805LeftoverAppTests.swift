// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// 2026-11-07 artıkları: son yenilemeden sonra exFAT'e uygun olmayan adıyla biten indirme bir sonraki açılışta uygun ada
/// taşınır; adı `‛` içeren yerel dosya iki yönlü eşitlemenin dışında kalır, adıyla söylenir ve öbür dosyalar eşitlenir.
@Suite(.serialized) @MainActor struct Z805LeftoverAppTests {
    /// aria2'nin listelemediği, kaydı "iniyor" olan indirme (`Aria2Leftover`): dosyası tam, `.aria2` yok, adı "a:b?.txt".
    /// "a_b_.txt" dolu olduğundan "a_b_ 2.txt" olur; var olan dosyaya dokunulmaz, kayıt yeni adla ve yolla biter.
    @Test func z805ADownloadFinishedAfterTheLastRefreshGetsAPortableNameAtTheNextLaunchOnExfat() async throws {
        let fixture = try UnlistedDownloadFixture()
        defer { fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.support.appendingPathComponent("images", isDirectory: true), megabytes: 40,
                                              fileSystem: "ExFAT", prefix: "DescFAT")
        defer { Task { await disk.cleanUp() } }
        let model = fixture.model
        let mount = try #require(disk.mountPoint)
        #expect(model.destinationFileSystem(of: mount) == .exfat)
        let folder = mount.appendingPathComponent("Indirilenler", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload = UnlistedDownloadModelTests.bytes(200_000, seed: 8051)
        let raw = folder.appendingPathComponent("a:b?.txt")
        try payload.write(to: raw)
        let taken = folder.appendingPathComponent("a_b_.txt")
        try Data("kullanici".utf8).write(to: taken)
        let id = TransferID(engine: .aria2, native: "z805-gid")
        model.records[id] = TransferRecord(id: id, name: raw.lastPathComponent, status: .downloading,
                                           source: "https://example.invalid/a%3Ab%3F.txt", directory: folder.path, localPath: raw.path,
                                           totalBytes: 200_000, completedBytes: 150_000, addedAt: Date().addingTimeInterval(-120),
                                           sawIncomplete: true)

        await fixture.refreshWithoutTheRecord()
        let record = try #require(model.records[id])
        let renamed = folder.appendingPathComponent("a_b_ 2.txt")
        #expect(record.status == .completed && record.note == nil, "\(record.status) \(String(describing: record.note))")
        #expect(record.name == "a_b_ 2.txt" && record.localPath == renamed.path, "\(record.name) \(record.localPath ?? "")")
        #expect(record.quarantined)
        #expect(try Data(contentsOf: renamed) == payload)
        #expect(try String(contentsOf: taken, encoding: .utf8) == "kullanici", "never overwritten")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix("._") }.sorted()
        #expect(names == ["a_b_ 2.txt", "a_b_.txt"], "\(names)")
        #expect(model.toast?.message.contains("a_b_ 2.txt") == true, "\(model.toast?.message ?? "")")
        #expect(fixture.finished(id).count == 1)
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }

    /// Gerçek rclone ve `alias` bağlantısı: karşılaştırma `‛` adlı dosyayı ve klasörü planın dışında tutar, sayfadaki not
    /// ilkini adıyla söyler; taban çizgisi çalışması tamamlanır, öbür dosyalar iki yönde eşitlenir, `‛` adlılar gitmez ve
    /// çalışma başlarken bildirim adı söyler.
    @Test func z805TwoWaySyncLeavesQuoteNamesOutNamesThemAndSyncsTheRest() async throws {
        let fixture = try await AppModelTests.shortFixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        await model.launch()
        let server = try await AppModelTests.localServer(fixture, files: [:])
        let site = server.appendingPathComponent("site", isDirectory: true)
        let local = fixture.root.appendingPathComponent("z805", isDirectory: true)
        try AppModelTests.write("a", to: local.appendingPathComponent("a.txt"))
        try AppModelTests.write("x", to: local.appendingPathComponent("x\u{201B}y.txt"))
        try AppModelTests.write("i", to: local.appendingPathComponent("d\u{201B}ir/inner.txt"))
        try AppModelTests.write("s", to: local.appendingPathComponent("sub/s.txt"))
        try AppModelTests.write("sunucu", to: site.appendingPathComponent("sunucu.txt"))

        model.beginSyncPair(remote: "yerel", path: "site")
        model.updateSyncDraft {
            $0.localPath = local.path
            $0.mode = .twoWay
        }
        let plan = try #require(await AppModelTests.compare(model))
        #expect(!plan.items.contains { $0.path.contains("\u{201B}") }, "\(plan.items)")
        #expect(plan.items.contains(.init(action: .copyToRemote, path: "a.txt")), "\(plan.items)")
        let request = try #require(model.syncPairRequest)
        #expect(request.quoteNames.map(\.path) == ["d\u{201B}ir", "x\u{201B}y.txt"])

        model.saveSyncDraft(runNow: true)
        #expect(await waitUntil(model, timeout: 60) { AppModelTests.syncRun(model)?.status.isFinished == true })
        let run = try #require(AppModelTests.syncRun(model))
        #expect(run.status == .completed, "\(run.errorMessage ?? "")")
        #expect(run.rclone?.sync?.quoteNames?.count == 2)
        #expect(AppModelTests.text(site.appendingPathComponent("a.txt")) == "a")
        #expect(AppModelTests.text(site.appendingPathComponent("sub/s.txt")) == "s")
        #expect(AppModelTests.text(local.appendingPathComponent("sunucu.txt")) == "sunucu")
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("x\u{201B}y.txt").path))
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("d\u{201B}ir").path))
        #expect(AppModelTests.text(local.appendingPathComponent("x\u{201B}y.txt")) == "x", "the local file stays")
        let note = fixture.settings.t(.syncQuoteNameNote, OpenSafety.visibleName("d\u{201B}ir"), 2)
        #expect(model.toast?.message == note || model.announcedSyncQuoteNames.values.contains { $0.count == 2 }, "\(model.toast?.message ?? "")")
        await fixture.shutdown()
    }
}
