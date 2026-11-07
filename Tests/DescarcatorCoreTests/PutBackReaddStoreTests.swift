// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 501: kaldırılan aktarımların diskteki kopyası. En çok 50 kayıt; .torrent'i 2 MB'tan büyük (ya da hiç olmayan)
/// torrent yazılmaz; geçmişte öğesi kalmayan kayıt düşer; dosya 0600; okunamayan dosya kenara alınır.
@Suite struct PutBackReaddStoreTests {
    static func z702Kept(_ name: String, engine: EngineKind = .aria2, metainfo: Data? = nil) -> PutBackKeptRecord {
        let record = TransferRecord(id: TransferID(engine: engine, native: name), name: name, status: .paused,
                                    source: "https://files.example/" + name, directory: "/tmp/z702", localPath: "/tmp/z702/" + name)
        return PutBackKeptRecord(record: record, items: [TrashedItem(original: "/tmp/z702/" + name, trashed: "/tmp/z702-trash/" + name)],
                                 metainfo: metainfo)
    }

    @Test func z702KeptRecordsAreCappedPrunedByHistoryAndPrivate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("z702store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PutBackReaddStore(url: folder.appendingPathComponent(PutBackReaddStore.fileName))
        try store.save([])
        #expect(!FileManager.default.fileExists(atPath: store.url.path), "nothing kept, no file")

        let big = Data(repeating: 7, count: PutBackReaddStore.maxMetainfoBytes + 1)
        let kept = (0..<55).map { Self.z702Kept("f\($0).bin") }
            + [Self.z702Kept("buyuk", engine: .transmission, metainfo: big), Self.z702Kept("bilgisiz", engine: .transmission),
               Self.z702Kept("kucuk", engine: .transmission, metainfo: Data("d4:infoe".utf8))]
        try store.save(kept)
        #expect(try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int == 0o600)
        let loaded = store.load()
        #expect(loaded.count == PutBackReaddStore.limit)
        #expect(loaded.last?.record.name == "kucuk" && loaded.last?.metainfo == Data("d4:infoe".utf8))
        #expect(!loaded.contains { $0.record.name == "buyuk" || $0.record.name == "bilgisiz" }, "no .torrent or too large: not kept")
        #expect(loaded.first?.record.name == "f6.bin", "the oldest go first")

        // Geçmişte öğesi duran kayıtlar kalır.
        var entry = TransferHistoryEntry(record: loaded[0].record, result: .removed, endedAt: Date(), dataTrashed: true)
        entry.trashedItems = loaded[0].items
        #expect(PutBackReaddStore.pruned(loaded, history: [entry]).map(\.record.name) == ["f6.bin"])
        #expect(PutBackReaddStore.pruned(loaded, history: []).isEmpty)

        try Data("{bozuk".utf8).write(to: store.url)
        #expect(store.load().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains { $0.hasPrefix(PutBackReaddStore.fileName + ".corrupt-") }, "set aside, not deleted: \(names)")
    }
}
