// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 501: geçmişin tuzlu adres özeti. Tuz geçici klasörde (uygulamanın gerçek destek klasörüne hiç dokunulmaz) 0600
/// ve 32 bayt yazılır, yeniden okununca aynı özeti verir; özet adresi içermez; eski `history.json` kayıtları özetsiz okunur;
/// özeti olan kayıt bağlantıyla tam eşleşir, eski kayıt sunucu ve adla. Geri Koy'un yeniden ekleme koşulu da burada.
@Suite struct LinkDigestTests {
    static func z501rFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("z501r-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func theSaltIsPrivateStableAndTheDigestIsExact() throws {
        let folder = try Self.z501rFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let digest = try #require(LinkDigest.load(in: folder))
        let salt = folder.appendingPathComponent(LinkDigest.fileName)
        let attributes = try FileManager.default.attributesOfItem(atPath: salt.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600 && attributes[.size] as? Int == 32)
        #expect(LinkDigest.load(in: folder) == digest, "the same salt is read back")
        #expect(digest.description == "LinkDigest(•••)" && !String(reflecting: digest).contains("salt"))

        let link = "https://Files.Example/dl/report.pdf?token=abc"
        let value = try #require(digest.digest(of: link))
        #expect(LinkDigest.isValid(value) && !value.contains("token") && !value.contains("dl/"), "the digest carries no part of the link (it is 64 hex characters, so a hex run like \"abc\" can appear by chance)")
        #expect(digest.digest(of: "HTTPS://files.example/dl/report.pdf?token=abc#page=2") == value, "scheme, host case and fragment do not count")
        #expect(digest.digest(of: "https://files.example/dl/report.pdf?token=xyz") != value)
        #expect(digest.digest(of: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567") == nil)
        let other = try Self.z501rFolder()
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(LinkDigest.load(in: other)?.digest(of: link) != value, "another install's salt gives another digest")
    }

    @Test func oldHistoryEntriesDecodeAndOnlyDigestedEntriesMatchExactly() throws {
        let old = #"{"transferID":"aria2:1","name":"report.pdf","kind":"link","result":"completed","startedAt":"2026-11-01T10:00:00Z","endedAt":"2026-11-01T10:01:00Z","host":"files.example"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(TransferHistoryEntry.self, from: Data(old.utf8)).urlDigest == nil)
        let bad = old.replacingOccurrences(of: #""host""#, with: #""urlDigest":"https://files.example/x","host""#)
        #expect(try decoder.decode(TransferHistoryEntry.self, from: Data(bad.utf8)).urlDigest == nil, "only a 64-character hex digest is kept")

        let folder = try Self.z501rFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let digester = try #require(LinkDigest.load(in: folder))
        let exact = "https://files.example/dl/report.pdf?v=2"
        var entry = TransferHistoryEntry(transferID: "aria2:2", name: "report.pdf", kind: .link, result: .completed,
                                         startedAt: Date(timeIntervalSince1970: 1_792_900_000), endedAt: Date(timeIntervalSince1970: 1_792_900_060),
                                         host: "files.example", urlDigest: digester.digest(of: exact))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        entry = try decoder.decode(TransferHistoryEntry.self, from: encoder.encode(entry))
        #expect(entry.urlDigest == digester.digest(of: exact), "round trip")

        let downloads = [DuplicateLinks.Download(host: "files.example", name: "report.pdf", path: "/new/report.pdf", digest: entry.urlDigest),
                         DuplicateLinks.Download(host: "old.example", name: "notes.txt", path: "/old/notes.txt")]
        let index = DuplicateLinks.Index(listed: [], downloads: downloads, digester: digester)
        let links = LinkClassifier.classify(text: [exact, "https://files.example/dl/report.pdf?v=3", "https://old.example/any/notes.txt"]
            .joined(separator: "\n"))
        #expect(links.map(\.line) == [1, 2, 3])
        let marks = DuplicateLinks.marks(for: links, index: index) { _ in true }
        #expect(marks == [1: .downloaded, 3: .downloaded], "same host and name with another query is not the same download: \(marks)")
        let withoutSalt = DuplicateLinks.marks(for: links, index: DuplicateLinks.Index(listed: [], downloads: downloads)) { _ in true }
        #expect(withoutSalt == [1: .downloaded, 2: .downloaded, 3: .downloaded], "no salt: host and name, as before")
    }

    @Test func putBackReaddsOnlyWhenEveryItemIsBackInItsOwnPlace() {
        let file = TrashedItem(original: "/d/a.bin", trashed: "/t/a.bin")
        let control = TrashedItem(original: "/d/a.bin.aria2", trashed: "/t/a.bin.aria2")
        var outcome = TrashPutBack.Outcome()
        outcome.placed = [.init(original: file.original, placed: file.original, trashed: file.trashed),
                          .init(original: control.original, placed: control.original, trashed: control.trashed)]
        #expect(outcome.putBackInPlace([file, control]))
        outcome.placed[0].placed = "/d/a 2.bin"
        #expect(!outcome.putBackInPlace([file, control]), "renamed: only the data comes back")
        outcome.placed.removeFirst()
        #expect(!outcome.putBackInPlace([file, control]) && !outcome.putBackInPlace([]))
    }
}
