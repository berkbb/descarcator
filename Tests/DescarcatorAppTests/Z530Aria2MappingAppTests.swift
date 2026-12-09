// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// aria2'nin yerine yanıtlayan ve çağrıları (yöntem ve GID) kaydeden taşıyıcı (madde 530). Gerçek motor başlatılmaz,
/// ağa çıkılmaz.
final class Z530Aria2Transport: RPCTransport, @unchecked Sendable {
    static let restartedGID = "45f0530000000099"
    private let lock = NSLock()
    private var seen: [(method: String, gid: String?)] = []

    func post(_ url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> HTTPResponse {
        let request = (try? JSONValue.decode(body)) ?? .null
        let method = request["method"]?.string ?? ""
        // İlk parametre gizli anahtardır ("token:…"); GID ondan sonra gelir.
        let gid = request["params"]?.array?.dropFirst().first?.string
        lock.withLock { seen.append((method, gid)) }
        let result: JSONValue = switch method {
        case "aria2.addUri": .string(Self.restartedGID)
        case "aria2.changePosition": 0
        default: "OK"
        }
        let reply: JSONValue = ["jsonrpc": "2.0", "id": request["id"] ?? .null, "result": result]
        return HTTPResponse(status: 200, headers: [:], body: try reply.data())
    }

    func gids(_ method: String) -> [String] { lock.withLock { seen.filter { $0.method == method }.compactMap(\.gid) } }
}

/// Madde 530: aria2'nin durumları yenileme başına bir kez eşlenir (`AppModel.mappedAria2`); iki ön geçiş (uygun ada
/// yeniden başlatma ve bitmiş indirmeyi uygun ada taşıma) ve birleştirme, durumları kendileri eşlediklerindeki aktarımların
/// aynısını görür: eşlenmeyen durumlar (kaldırılmış, Metalink üst kaydı) yok, `following` ve `errorCode` ham durumdan okunur.
@Suite @MainActor struct Z530Aria2MappingTests {
    @Test func z530Aria2StatusesAreMappedOnceAndThePrePassesSeeTheSameTransfers() async throws {
        let store = try TestDefaults("DescarcatorZ530")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(store.name, isDirectory: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("z530-exfat-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            store.remove()
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.notifyOnFinish = false
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.notificationSink = { _ in }
        // Sınamanın klasörü exFAT bir disk gibi görünür (adlar kısıtlı); dosyalar gerçekte geçici klasördedir.
        let probe = FakeDiskProbe()
        probe.attach(folder.path, name: "Z530 exFAT", uuid: "Z530-UUID", type: "exfat")
        model.diskProbe = probe
        let transport = Z530Aria2Transport()
        let client = Aria2Client(port: 9, secret: "test", transport: transport)

        func status(_ gid: String, _ state: String, name: String, total: Int, completed: Int, extra: [String: JSONValue] = [:]) -> JSONValue {
            var object: [String: JSONValue] = [
                "gid": .string(gid), "status": .string(state), "totalLength": .string("\(total)"),
                "completedLength": .string("\(completed)"), "downloadSpeed": "0", "dir": .string(folder.path),
                "files": [["path": .string(folder.appendingPathComponent(name).path), "length": .string("\(total)"),
                           "completedLength": .string("\(completed)"), "selected": "true",
                           "uris": [["uri": .string("http://127.0.0.1:9/\(gid).txt")]]]],
            ]
            object.merge(extra) { $1 }
            return .object(object)
        }
        func record(_ gid: String) {
            let id = TransferID(engine: .aria2, native: gid)
            model.records[id] = TransferRecord(id: id, name: "\(gid).txt", status: .downloading, source: "http://127.0.0.1:9/\(gid).txt",
                                               directory: folder.path, totalBytes: 5, completedBytes: 0, queueOrder: Double(model.records.count))
        }
        let finished = "45f0530000000001", follower = "45f0530000000002", nameFailure = "45f0530000000003",
            otherFailure = "45f0530000000004", removed = "45f0530000000005", parent = "45f0530000000006"
        for gid in [finished, follower, nameFailure, otherFailure] { record(gid) }
        try Data(repeating: 1, count: 5).write(to: folder.appendingPathComponent("a:b.txt"))
        try Data(repeating: 2, count: 5).write(to: folder.appendingPathComponent("x:y.txt"))
        let statuses: [JSONValue] = [
            status(finished, "complete", name: "a:b.txt", total: 5, completed: 5),
            status(follower, "complete", name: "x:y.txt", total: 5, completed: 5, extra: ["following": "45f05300000000ff"]),
            status(nameFailure, "error", name: "c?.txt", total: 100, completed: 0, extra: ["errorCode": "16"]),
            status(otherFailure, "error", name: "d?.txt", total: 100, completed: 0, extra: ["errorCode": "1"]),
            status(removed, "removed", name: "e?.txt", total: 5, completed: 0),
            status(parent, "active", name: "f.meta4", total: 5, completed: 0, extra: ["followedBy": ["45f0530000000007"]]),
        ]

        // Bir kez eşlenen liste, birleştirmenin eskiden eşlediğinin aynısıdır; her aktarım kendi ham durumuyla eşlidir.
        let mapped = AppModel.mappedAria2(statuses)
        #expect(mapped.map(\.transfer) == statuses.compactMap(Aria2Mapper.transfer))
        #expect(mapped.map(\.transfer.id.native) == [finished, follower, nameFailure, otherFailure])
        #expect(mapped.allSatisfy { $0.status["gid"]?.string == $0.transfer.id.native })

        // Yeniden başlatma: yalnızca adı yüzünden (16) hata veren; başka hata (1) ve `following` taşıyan durum kalır.
        #expect(await model.restartUnportableAria2Names(mapped, client: client))
        #expect(transport.gids("aria2.forceRemove") == [nameFailure])
        #expect(model.records[TransferID(engine: .aria2, native: nameFailure)] == nil)
        #expect(model.records[TransferID(engine: .aria2, native: Z530Aria2Transport.restartedGID)]?.portableRestart == true)
        #expect(model.records[TransferID(engine: .aria2, native: otherFailure)]?.status == .downloading)

        // Bitmiş indirme uygun ada taşınır ve biter; `following` taşıyan bitmiş indirmeye dokunulmaz.
        #expect(await model.renameFinishedUnportableAria2Names(mapped, client: client))
        #expect(transport.gids("aria2.removeDownloadResult").filter { $0 != nameFailure } == [finished])
        let done = try #require(model.records[TransferID(engine: .aria2, native: finished)])
        #expect(done.status == .completed && PortableName.isPortable(done.name))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(done.name).path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("a:b.txt").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("x:y.txt").path))
        #expect(model.records[TransferID(engine: .aria2, native: follower)]?.status == .downloading)
    }
}
