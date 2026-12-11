// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 535: birlikte başlatılan aktarımların bitişi tek bildirimle haber verilir. `AppModelTests` ile aynı sırada çalışır.
extension AppModelTests {
    /// Tek seferde yüklenen üç dosya bitince tek bildirim gelir ("Biten öğe: 3"); tek başına yüklenen dosya eskisi gibi kendi
    /// adıyla bildirilir. Eskiden üç dosya üç bildirim gönderirdi. Gerçek rclone ve yerel `rclone serve ftp`.
    @Test func itemsStartedTogetherSendOneFinishNotification() async throws {
        try #require(allEnginesAvailable)
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }
        await model.launch()

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let port = try await fixture.serveFTP(served, keepsFolderCache: true).port
        try await model.saveConnection(ConnectionDraft(name: "sunucu", profile: .ftp, values: [.host: "127.0.0.1", .port: String(port)],
                                                       isAnonymous: true), mode: .new)
        #expect(await Self.browse(model, "sunucu", path: "") { model.mainBrowser.browser != nil })

        let files = try ["bir.txt", "iki.txt", "uc.txt"].map { name -> URL in
            let url = fixture.root.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
        _ = await model.requestUpload(files)?.value
        #expect(await waitUntil(model, timeout: 60) { model.transfers.filter { $0.direction == .upload && $0.status == .completed }.count == 3 })
        #expect(await waitUntil(model, timeout: 10) { !notifications.isEmpty })
        #expect(notifications.map(\.body) == [settings.t(.notifyBatchItems, 3)])
        #expect(notifications.first?.title == settings.t(.notifyUploadedTitle))
        for name in ["bir.txt", "iki.txt", "uc.txt"] { #expect(FileManager.default.fileExists(atPath: served.appendingPathComponent(name).path)) }

        // Tek başına yüklenen dosya kendi adıyla bildirilir.
        let single = fixture.root.appendingPathComponent("tek.txt")
        try Data("tek".utf8).write(to: single)
        _ = await model.requestUpload([single])?.value
        #expect(await waitUntil(model, timeout: 60) { notifications.count == 2 })
        #expect(notifications.last?.body == "tek.txt" && notifications.last?.title == settings.t(.notifyUploadedTitle))
    }

    /// Öbeğin kuralları, motorsuz: süren ya da sunucusunda yer bekleyen aktarım varken bildirim bekler; hata veren ve
    /// duraklatılan aktarım öbeği bekletmez; çıkışta bekleyenler gönderilir.
    @Test func aBatchWaitsOnlyForTransfersThatCanStillFinish() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        let settings = fixture.settings
        settings.notifyOnFinish = true
        var notifications: [AppNotification] = []
        model.notificationSink = { notifications.append($0) }

        func record(_ name: String, _ status: TransferStatus, note: TransferNote? = nil) -> TransferRecord {
            TransferRecord(id: TransferID(engine: .aria2, native: name), name: name, status: status, note: note)
        }
        func set(_ name: String, _ status: TransferStatus, note: TransferNote? = nil) {
            model.insertRecord(record(name, status, note: note))
        }
        func finish(_ name: String) {
            set(name, .completed)
            let batch = model.transferBatches[TransferID(engine: .aria2, native: name)]!
            model.heldBatchFinishes[batch, default: []].append(record(name, .completed))
        }

        model.currentTransferBatch = UUID()
        for name in ["a", "b", "c", "d"] { set(name, .downloading) }
        model.currentTransferBatch = nil
        #expect(Set(model.transferBatches.values).count == 1 && model.transferBatches.count == 4)

        // a bitti, ötekiler sürüyor: bildirim bekler.
        finish("a")
        model.flushFinishedBatches()
        #expect(notifications.isEmpty)
        // b hata verdi, c duraklatıldı; d sunucusunda yer bekliyor (kendiliğinden sürer): hâlâ bekler.
        set("b", .failed)
        set("c", .paused)
        set("d", .paused, note: .waitingForServer)
        model.flushFinishedBatches()
        #expect(notifications.isEmpty)
        // d de bitti: tek bildirim, iki öğe.
        finish("d")
        model.flushFinishedBatches()
        #expect(notifications.map(\.body) == [settings.t(.notifyBatchItems, 2)])
        #expect(notifications.first?.title == settings.t(.notifyFinishedTitle))
        #expect(model.heldBatchFinishes.isEmpty)

        // Sonradan sürdürülen c tek başına biter: kendi adıyla bildirilir.
        set("c", .downloading)
        finish("c")
        model.flushFinishedBatches()
        #expect(notifications.count == 2 && notifications.last?.body == "c")

        // Çıkışta: öbekte süren aktarım olsa da bekleyen bitiş gönderilir.
        model.currentTransferBatch = UUID()
        for name in ["e", "f"] { set(name, .downloading) }
        model.currentTransferBatch = nil
        finish("e")
        model.flushFinishedBatches()
        #expect(notifications.count == 2)
        model.flushFinishedBatches(force: true)
        #expect(notifications.count == 3 && notifications.last?.body == "e")
    }
}
