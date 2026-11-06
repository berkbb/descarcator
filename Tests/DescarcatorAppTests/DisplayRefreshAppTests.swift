// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Motorun yerine yanıtlayan ve istekleri sayan taşıyıcı (madde 459): Transmission'ın `torrent-get`'i ile rclone'un
/// `core/transferred` ve `core/stats`'ı gerçek biçimli hazır yanıtlarla. Gerçek motor başlatılmaz, ağa çıkılmaz.
final class RecordingEngineTransport: RPCTransport, @unchecked Sendable {
    static let hash = "45a9d1c2b3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8"
    private let lock = NSLock()
    private var names: [String] = []

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> HTTPResponse {
        let request = (try? JSONValue.decode(body)) ?? .null
        let name = request["method"]?.string ?? url.path
        lock.withLock { names.append(name) }
        return HTTPResponse(status: 200, headers: [:], body: try Self.reply(to: name).data())
    }

    var calls: [String] { lock.withLock { names } }
    func reset() { lock.withLock { names = [] } }

    private static func reply(to name: String) -> JSONValue {
        if name == "torrent-get" {
            return ["result": "success", "arguments": ["torrents": [[
                "hashString": .string(hash), "pieces": "8A==", "pieceCount": 8, "availability": [1, 1, 1, 1, 2, 2, 2, 2],
                "files": [["name": "paket/a.bin", "length": 16, "bytesCompleted": 4]],
                "fileStats": [["wanted": true, "priority": 0, "bytesCompleted": 4]],
            ]]]]
        }
        if name.hasSuffix("core/transferred") { return ["transferred": [["name": "a.bin", "size": 16, "bytes": 16]]] }
        return ["transferring": [["name": "b.bin", "size": 16, "bytes": 4]]]
    }
}

/// Yalnızca gösterilen veriler (madde 459): parça çubukları, Ayrıntılar'daki torrentin ayrıntıları ve rclone klasör
/// aktarımının dosyaları yalnızca ana pencere görünürken ve aktarım listesini gösterirken (madde 486) istenir
/// (`isMainWindowVisible`, görünümün yazdığı seam; `sidebarSelection`). Görünmeyen
/// pencerenin dakikada kazandırdığı RPC çağrıları sayılır; pencere yeniden görününce yenileme beklemeden çalışır.
@Suite @MainActor struct DisplayRefreshTests {
    static func makeModel() throws -> (AppModel, AppSettings, () -> Void) {
        let store = try TestDefaults("DescarcatorDisplay")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.notifyOnFinish = false
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.notificationSink = { _ in }
        return (model, settings, {
            store.remove()
            try? FileManager.default.removeItem(at: support)
        })
    }

    @Test func aHiddenWindowSavesThePieceDetailAndFolderFileCallsOfEveryRefresh() async throws {
        let (model, settings, cleanUp) = try Self.makeModel()
        defer { cleanUp() }
        settings.showPieceBar = true
        settings.compactRows = false
        let transport = RecordingEngineTransport()
        let transmission = TransmissionClient(port: 9, user: "descarcator", password: "test", transport: transport)
        let rclone = RcloneClient(port: 9, user: "descarcator", password: "test", transport: transport)
        // İnen bir torrent ve sunucudan inen bir klasör (rclone işi 7).
        let torrent = Transfer(id: TransferID(engine: .transmission, native: RecordingEngineTransport.hash), name: "paket",
                               status: .downloading, totalBytes: 16, completedBytes: 4, downloadSpeed: 100)
        let folder = TransferID(engine: .rclone, native: "45F0D1E2-0A1B-4C2D-8E3F-405162738495")
        model.records[folder] = TransferRecord(id: folder, name: "klasor", status: .downloading,
                                               rclone: RcloneSpec(srcFs: "sunucu:", srcRemote: "klasor", dstFs: "/tmp", dstRemote: "klasor",
                                                                  isDirectory: true, jobID: 7))
        model.injectForPreview([torrent, Transfer(id: folder, name: "klasor", status: .downloading, totalBytes: 32, completedBytes: 20)])

        // Bir dakika etkin aralıkla (1 s): her adımda motorların durumu okunduktan sonraki gösterim istekleri.
        let steps = Int(Duration.seconds(60) / AppModel.activeInterval)
        func minute() async -> (transmission: Int, rclone: Int, pieces: PieceSummary?) {
            transport.reset()
            var pieces: PieceSummary?
            for _ in 0..<steps {
                var live = [torrent.id: torrent]
                await model.refreshDisplayData(live: &live, transmission: transmission, rclone: rclone)
                pieces = live[torrent.id]?.pieces
            }
            let calls = transport.calls
            return (calls.filter { $0 == "torrent-get" }.count, calls.filter { $0.hasPrefix("/core/") }.count, pieces)
        }

        // Görünen pencere, Ayrıntılar kapalı: yalnızca parça çubuğu.
        model.isMainWindowVisible = true
        let list = await minute()
        #expect(list.transmission == steps && list.rclone == 0)
        #expect(list.pieces?.pieceCount == 8, "yanıt gerçekten parça çubuğu oldu")
        // Ayrıntılar'da torrent: parçalar ve ayrıntılar.
        model.isInspectorVisible = true
        model.selection = [torrent.id]
        let torrentDetails = await minute()
        #expect(torrentDetails.transmission == 2 * steps && torrentDetails.rclone == 0)
        #expect(model.torrentDetails[torrent.id]?.files.map(\.path) == ["paket/a.bin"])
        // Ayrıntılar'da sunucu klasörü: parçalar ve klasörün dosyaları (biten ve süren, iki çağrı).
        model.selection = [folder]
        let folderFiles = await minute()
        #expect(folderFiles.transmission == steps && folderFiles.rclone == 2 * steps)
        #expect(model.detailFiles[folder]?.map(\.path) == ["a.bin", "b.bin"])

        // Madde 486: pencere görünür ama aktarım listesi yerine bir sunucuyu gösteriyor: hiçbiri istenmez; listeye dönülünce
        // yeniden istenir.
        model.sidebarSelection = .remote("sunucu")
        let server = await minute()
        #expect(server.transmission + server.rclone == 0 && server.pieces == nil)
        model.sidebarSelection = .filter(.all)
        let back = await minute()
        #expect(back.transmission == steps && back.rclone == 2 * steps)

        // Pencere görünmez (menü çubuğu kipinde kapalı, küçültülmüş ya da örtülü): hiçbiri istenmez.
        model.isMainWindowVisible = false
        let hiddenFolder = await minute()
        model.selection = [torrent.id]
        let hiddenTorrent = await minute()
        #expect(hiddenFolder.transmission + hiddenFolder.rclone == 0 && hiddenTorrent.transmission + hiddenTorrent.rclone == 0)
        #expect(hiddenTorrent.pieces == nil)
        // Ölçülen kazanç (dakikada, 1 s aralıkla): yalnızca liste 60, Ayrıntılar'da torrent 120, sunucu klasörü 180 çağrı.
        #expect([list, torrentDetails, folderFiles].map { $0.transmission + $0.rclone } == [steps, 2 * steps, 3 * steps])
    }

    @Test func showingTheWindowRefreshesWithoutWaitingForTheNextStep() async throws {
        let (model, _, cleanUp) = try Self.makeModel()
        defer { cleanUp() }
        // Motorsuz model: yenileme kayıtları listeye taşır (aria2 çalışmıyor, kayıt gösterilir).
        func waitForTransfer(_ id: TransferID, within limit: Duration) async -> Bool {
            let start = ContinuousClock.now
            while ContinuousClock.now - start < limit {
                if model.transfer(id) != nil { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return model.transfer(id) != nil
        }
        // Madde 495: boştaki bekleme 120 s'ye uzatılır. Tam koşuda ana aktör saniyelerce meşgul kalabildiğinden "3 s içinde"
        // denetimi yükü ölçüyordu; ikinci kayıt 60 s içinde görünürse bekleme erken bitmiştir (sonraki adım 120 s'de olurdu).
        model.idleRefreshInterval = .seconds(120)
        let first = TransferID(engine: .aria2, native: "45a1b2c3d4e5f601")
        model.records[first] = TransferRecord(id: first, name: "bir.bin", status: .paused)
        model.startRefreshing()
        #expect(await waitForTransfer(first, within: .seconds(30)), "ilk yenileme")

        // Hiçbir aktarım sürmüyor: döngü bir sonraki yenilemeyi bekler. Pencere görününce beklemez.
        let second = TransferID(engine: .aria2, native: "45a1b2c3d4e5f602")
        model.records[second] = TransferRecord(id: second, name: "iki.bin", status: .paused)
        model.isMainWindowVisible = true
        #expect(await waitForTransfer(second, within: .seconds(60)), "beklemeden yenilendi")
        await model.stopRefreshLoop()
    }
}
