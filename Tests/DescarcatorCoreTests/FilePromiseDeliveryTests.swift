// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 457: Finder dışındaki uygulamaya sürüklenen dosyanın sözü, sahte bir aktarımla (motor gerekmez).
@Suite struct FilePromiseDeliveryTests {
    /// Sözün tamamlama çağrıları (tam bir kez beklenir).
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [Error?] = []

        func record(_ error: Error?) { lock.withLock { errors.append(error) } }
        var all: [Error?] { lock.withLock { errors } }
        var first: Error? { all.first ?? nil }
    }

    @Test func completionFiresOnlyAfterTheCopyFinishesAndTheFileIsQuarantined() async throws {
        let workspace = try Workspace("promise-wait")
        try workspace.mkdir("Mail")
        let destination = workspace.url("Mail/rapor.pdf")
        let staging = workspace.url("drag-out/1")
        let payload = pseudoRandomData(count: 300_000, seed: 457)
        let (started, startedGate) = AsyncStream<Void>.makeStream()
        let (finish, finishGate) = AsyncStream<Void>.makeStream()
        let calls = Calls()
        let task = FilePromiseDelivery.fulfil(to: destination, staging: staging, origin: "sunucu:belgeler/rapor.pdf", transfer: { file in
            // Yarım dosya: alan uygulama bunu görmemeli.
            try payload.prefix(1_000).write(to: file)
            startedGate.yield()
            for await _ in finish { break }
            try payload.write(to: file)
        }, completion: { calls.record($0) })
        for await _ in started { break }
        try await Task.sleep(for: .milliseconds(300))
        #expect(calls.all.isEmpty, "söz kopya bitmeden tamamlanmadı")
        #expect(!FileManager.default.fileExists(atPath: destination.path), "yarım dosya sözün yerinde görünmez")
        finishGate.yield()
        finishGate.finish()
        await task.value
        #expect(calls.all.count == 1 && calls.all.first.map { $0 == nil } == true, "\(calls.all)")
        #expect(try Data(contentsOf: destination) == payload)
        // Launch Services kendi biçimini yazar (test sürecinde uygulama adı boş: "0081;…;;<UUID>").
        #expect(DownloadQuarantine.value(of: destination)?.hasPrefix("0081;") == true)
        #expect(!FileManager.default.fileExists(atPath: staging.path), "özel kopya silindi")
    }

    @Test func completionCarriesTheErrorWhenTheCopyFails() async throws {
        let workspace = try Workspace("promise-fail")
        try workspace.mkdir("Mail")
        let destination = workspace.url("Mail/rapor.pdf")
        let staging = workspace.url("drag-out/2")
        let calls = Calls()
        await FilePromiseDelivery.fulfil(to: destination, staging: staging, origin: nil, transfer: { file in
            try Data("yarım".utf8).write(to: file)
            throw RPCError.engine("connection reset")
        }, completion: { calls.record($0) }).value
        #expect(calls.all.count == 1)
        #expect(calls.first as? RPCError == .engine("connection reset"))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func completionTimesOutAndTheCopyIsCancelled() async throws {
        let workspace = try Workspace("promise-timeout")
        try workspace.mkdir("Mail")
        let destination = workspace.url("Mail/buyuk.mov")
        let staging = workspace.url("drag-out/3")
        let calls = Calls()
        let cancelled = Calls()
        let began = Date()
        await FilePromiseDelivery.fulfil(to: destination, staging: staging, origin: nil, timeout: .milliseconds(300), transfer: { file in
            try Data("başlangıç".utf8).write(to: file)
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                cancelled.record(error)
                throw error
            }
        }, completion: { calls.record($0) }).value
        #expect(Date().timeIntervalSince(began) < 30)
        #expect(calls.all.count == 1)
        #expect(calls.first as? FilePromiseError == .timedOut(0))
        #expect(cancelled.all.count == 1 && cancelled.first is CancellationError, "aktarım iptal edildi")
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func anExistingFileAtThePromisedPlaceIsNeverOverwritten() async throws {
        let workspace = try Workspace("promise-exists")
        let destination = try workspace.write("Mail/rapor.pdf", Data("kullanıcının".utf8))
        let calls = Calls()
        let transfers = Calls()
        await FilePromiseDelivery.fulfil(to: destination, staging: workspace.url("drag-out/4"), origin: nil, transfer: { file in
            transfers.record(nil)
            try Data("sunucudaki".utf8).write(to: file)
        }, completion: { calls.record($0) }).value
        #expect(calls.first as? RemoteFileError == .exists("rapor.pdf"))
        #expect(transfers.all.isEmpty)
        #expect(try Data(contentsOf: destination) == Data("kullanıcının".utf8))
    }

    /// Bırakılan yerin sahibi: en öndeki, noktayı içeren, görünür ve Descarcator'ın olmayan pencere.
    @Test func dropTargetIsTheFrontmostOtherWindowUnderThePoint() {
        let finder: Int32 = 100, mail: Int32 = 200, own: Int32 = 300, server: Int32 = 400
        let windows = [
            DropTarget.Window(ownerPID: server, ownerName: "Window Server", bounds: CGRect(x: 0, y: 0, width: 2000, height: 2000)),
            DropTarget.Window(ownerPID: own, bounds: CGRect(x: 90, y: 90, width: 40, height: 40)),
            DropTarget.Window(ownerPID: 500, bounds: CGRect(x: 0, y: 0, width: 2000, height: 2000), alpha: 0),
            DropTarget.Window(ownerPID: mail, bounds: CGRect(x: 100, y: 100, width: 600, height: 400)),
            DropTarget.Window(ownerPID: finder, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900)),
        ]
        #expect(DropTarget.owner(at: CGPoint(x: 110, y: 110), in: windows, excluding: own) == mail)
        #expect(DropTarget.owner(at: CGPoint(x: 800, y: 600), in: windows, excluding: own) == finder)
        #expect(DropTarget.owner(at: CGPoint(x: 1500, y: 950), in: windows, excluding: own) == nil)
        let parsed = DropTarget.windows([[
            kCGWindowOwnerPID as String: NSNumber(value: mail), kCGWindowOwnerName as String: "Mail",
            kCGWindowBounds as String: CGRect(x: 10, y: 20, width: 30, height: 40).dictionaryRepresentation, kCGWindowAlpha as String: 1.0,
        ], [kCGWindowOwnerName as String: "eksik"]])
        #expect(parsed == [DropTarget.Window(ownerPID: mail, ownerName: "Mail", bounds: CGRect(x: 10, y: 20, width: 30, height: 40))])
    }
}
