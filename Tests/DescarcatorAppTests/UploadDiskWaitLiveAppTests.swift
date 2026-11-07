// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 67, yükleme kaynağı, gerçek rclone ve testin kendi disk görüntüsüyle (`AppTestDiskImage`): kaynağı görüntüde
/// olan iki düz yükleme testin klasörüne bakan bir `alias` bağlantısına yavaşça gönderilirken disk "çıkarılmak üzere"
/// olur. İkisi de diski bekler, rclone işleri durur ve disk zorlanmadan çıkarılır. Görüntü geri takılınca değişmeyen dosya
/// bayt bayt aynı biter; disk yokken değişen dosya sürmez, nedeni söylenir, Yeniden Dene yeni hâlini yükler. Kullanıcının
/// disklerine ve bağlantılarına dokunulmaz; görüntü sonunda çıkarılır.
extension AppModelTests {
    @Test func z603UploadsFromADiskImageWaitForItAndResumeOnlyWithTheSameFile() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let disk = try await AppTestDiskImage(in: fixture.root.appendingPathComponent("images", isDirectory: true))
        defer { await disk.cleanUp() }
        let model = fixture.model
        fixture.settings.notifyOnFinish = true
        var titles: [String] = []
        model.notificationSink = { titles.append($0.title) }
        await model.launch()
        let mount = try #require(disk.mountPoint)
        let source = mount.appendingPathComponent("Kaynak", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let samePayload = Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 3) })
        let changedPayload = Data((0..<4_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let same = source.appendingPathComponent("ayni.bin")
        let changed = source.appendingPathComponent("degisen.bin")
        try samePayload.write(to: same)
        try changedPayload.write(to: changed)

        let server = fixture.root.appendingPathComponent("z603-sunucu", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let client = try #require(await model.rclone.client)
        try await client.createRemote(name: "z603-sunucu", type: "alias", parameters: ["remote": server.path])
        await model.refreshRemotes()
        model.sidebarSelection = .remote("z603-sunucu")
        model.selectRemote("z603-sunucu")
        #expect(await waitUntil(model, timeout: 15) {
            model.mainBrowser.browser?.remote.name == "z603-sunucu" && model.mainBrowser.browser?.isLoading == false
        })
        fixture.settings.uploadLimitKB = 300
        fixture.settings.downloadLimitKB = 300
        model.applyEngineSettings()

        _ = await model.requestUpload([same, changed])?.value
        func z603Uploads() -> [TransferRecord] { model.records.values.filter { $0.direction == .upload } }
        #expect(await waitUntil(model, timeout: 40) {
            z603Uploads().count == 2 && z603Uploads().allSatisfy { $0.status == .uploading && $0.completedBytes > 0 && $0.rclone?.jobID != nil }
        }, "\(z603Uploads().map { "\($0.name) \($0.status) \($0.completedBytes)" })")
        let sameID = try #require(z603Uploads().first { $0.localPath == same.path }?.id)
        let changedID = try #require(z603Uploads().first { $0.localPath == changed.path }?.id)
        #expect(z603Uploads().allSatisfy { $0.volume?.name == disk.name && $0.volume?.uuid != nil && $0.uploadSource != nil })

        // Finder çıkarmak üzere: iki yükleme de diski bekler, rclone işleri durur, disk zorlanmadan çıkarılır.
        model.volumeWillUnmount(mount.path)
        #expect(await waitUntil(model, timeout: 40) {
            [sameID, changedID].allSatisfy { model.transfer($0)?.status == .waitingForDisk && model.records[$0]?.rclone?.jobID == nil }
        }, "\(z603Uploads().map { "\($0.name) \($0.status) \($0.errorMessage ?? "")" })")
        for id in [sameID, changedID] {
            let wait = try #require(model.transfer(id)?.diskWait)
            #expect(wait.reason == .diskMissing && fixture.settings.diskWait(wait) == fixture.settings.t(.diskWaitMissing, disk.name))
        }
        #expect(await untilAwaiting(timeout: 30) { await disk.detach() }, "rclone closed the source files")
        model.volumeDidChange(mount.path)
        await model.refresh()
        #expect([sameID, changedID].allSatisfy { model.transfer($0)?.status == .waitingForDisk })
        #expect(!z603Uploads().contains { $0.status == .failed })
        #expect(titles.filter { $0.contains(disk.name) }.count == 1, "\(titles)")

        // Görüntü geri takılır; uygulama onu yenilemeden önce (hâlâ "çıkarılmak üzere") bir dosya değişir.
        model.stopObservingVolumes()
        model.volumeWillUnmount(mount.path)
        try await disk.attach()
        #expect(disk.mountPoint?.path == mount.path)
        let newPayload = Data((0..<4_500_000).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        try newPayload.write(to: changed)
        fixture.settings.uploadLimitKB = 0
        fixture.settings.downloadLimitKB = 0
        model.applyEngineSettings()
        model.observeVolumes()
        model.volumeDidChange(mount.path)

        #expect(await waitUntil(model, timeout: 60) { model.records[sameID]?.status == .completed },
                "\(model.records[sameID].map { "\($0.status) \($0.errorMessage ?? "")" } ?? "")")
        #expect(try Data(contentsOf: server.appendingPathComponent("ayni.bin")) == samePayload)
        let failed = try #require(model.transfer(changedID))
        #expect(failed.status == .failed && failed.noteKey == .uploadSourceChanged, "\(failed.status) \(String(describing: failed.noteKey))")
        #expect(!FileManager.default.fileExists(atPath: server.appendingPathComponent("degisen.bin").path))
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: server.path)).contains { $0.hasSuffix(".partial") })

        // Yeniden Dene yeni hâlini yükler.
        await model.resumeTransfers([changedID])
        #expect(await waitUntil(model, timeout: 60) { model.records[changedID]?.status == .completed },
                "\(model.records[changedID].map { "\($0.status) \($0.errorMessage ?? "")" } ?? "")")
        #expect(try Data(contentsOf: server.appendingPathComponent("degisen.bin")) == newPayload)
        #expect(try FileManager.default.contentsOfDirectory(atPath: server.path).sorted() == ["ayni.bin", "degisen.bin"])

        await fixture.shutdown()
        await disk.cleanUp()
        #expect(!(await AppTestDiskImage.attachedTestImages()).contains { $0.hasSuffix("/" + disk.image.lastPathComponent) })
    }
}
