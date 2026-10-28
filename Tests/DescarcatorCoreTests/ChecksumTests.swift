// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 69: bağlantıyla verilen özet. Alanın okunması (biçimler, kırpma, zayıf türler, birden çok satır), tek bağlantı
/// kuralı, kayıttaki saklanışı (eski, yeni, gelecekteki değerler) ve aria2'nin gerçekte bildirdiği durumların eşlemesi.
@Suite struct ChecksumTests {
    static let sha256 = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
    static let sha512 = String(repeating: "0123456789abcdef", count: 8)

    static func link(_ text: String) throws -> ClassifiedLink { try #require(LinkClassifier.classify(text)) }

    @Test func plainDigestsAreTrimmedAndLowercased() {
        let upper = "  \n\t" + Self.sha256.uppercased() + " \n "
        #expect(ChecksumInput.parse(upper, fileName: nil) == .valid(ExpectedChecksum(algorithm: .sha256, digest: Self.sha256)!))
        #expect(ChecksumInput.parse(upper, fileName: nil).checksum?.digest == Self.sha256)
        #expect(ChecksumInput.parse(Self.sha512, fileName: nil).checksum?.algorithm == .sha512)
        #expect(ChecksumInput.parse(Self.sha256, fileName: nil).checksum?.aria2Value == "sha-256=" + Self.sha256)
        #expect(ChecksumInput.parse("", fileName: "a.iso") == .empty)
        #expect(ChecksumInput.parse(" \n\t ", fileName: "a.iso") == .empty)
        #expect(!ChecksumInput.Outcome.empty.blocksAdding)
    }

    @Test func checksumLinesInTheUsualFormatsAreRead() {
        let expected = ExpectedChecksum(algorithm: .sha256, digest: Self.sha256)!
        for line in [
            "\(Self.sha256)  ubuntu-26.04-desktop-arm64.iso",
            "\(Self.sha256) *ubuntu-26.04-desktop-arm64.iso",
            "\(Self.sha256)\tbaşka bir ad.iso",
            "SHA256 (ubuntu-26.04-desktop-arm64.iso) = \(Self.sha256)",
            "sha256 (ad boşluklu (1).iso) = \(Self.sha256.uppercased())",
            "sha256:\(Self.sha256)",
            "SHA-256=\(Self.sha256)",
            "sha-256: \(Self.sha256)",
        ] {
            #expect(ChecksumInput.parse(line, fileName: "ubuntu-26.04-desktop-arm64.iso") == .valid(expected), "\(line)")
        }
        #expect(ChecksumInput.parse("SHA512 (x.bin) = \(Self.sha512)", fileName: nil).checksum?.algorithm == .sha512)
    }

    @Test func aWholeSumsFileChoosesTheLineForTheLinksFile() {
        let other = String(Self.sha256.reversed())
        let sums = """
        -----BEGIN PGP SIGNED MESSAGE-----
        Hash: SHA256

        \(other)  descarcator-1.0.dmg.sig
        \(Self.sha256) *descarcator-1.0.dmg
        \(other)  ./alt/notlar.txt
        -----BEGIN PGP SIGNATURE-----
        iQIzBAEBCAAdFiEE
        -----END PGP SIGNATURE-----
        """
        #expect(ChecksumInput.parse(sums, fileName: "descarcator-1.0.dmg").checksum?.digest == Self.sha256)
        #expect(ChecksumInput.parse(sums, fileName: "notlar.txt").checksum?.digest == other)
        #expect(ChecksumInput.parse(sums, fileName: "baska.dmg") == .invalid(.ambiguous))
        #expect(ChecksumInput.parse(sums, fileName: nil) == .invalid(.ambiguous))
        let twice = "\(Self.sha256)  a.iso\n\(other)  a.iso"
        #expect(ChecksumInput.parse(twice, fileName: "a.iso") == .invalid(.ambiguous))
        // Adsız iki özet: hangisinin bu dosyanın olduğu bilinmez.
        #expect(ChecksumInput.parse("\(Self.sha256)\n\(other)", fileName: "a.iso") == .invalid(.ambiguous))
    }

    @Test func wrongTextAndWeakAlgorithmsAreRefused() {
        #expect(ChecksumInput.parse(String(Self.sha256.dropLast()), fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse(Self.sha256 + "0", fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse(String(Self.sha256.dropLast()) + "g", fileName: nil) == .invalid(.notAChecksum))
        // Tam genişlikli rakamlar (Unicode "onaltılık rakam") özet değildir.
        #expect(ChecksumInput.parse(String(Self.sha256.dropLast()) + "１", fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse("9f86 d081 884c 7d65 9a2f eaa0 c55a d015 a3bf 4f1b 2b0b 822c d15d 6c15 b0f0 0a08", fileName: nil)
            == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse("https://example.com/file.iso", fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse(String(repeating: "a", count: 32), fileName: nil) == .invalid(.weakAlgorithm("MD5")))
        #expect(ChecksumInput.parse(String(repeating: "a", count: 40), fileName: nil) == .invalid(.weakAlgorithm("SHA-1")))
        #expect(ChecksumInput.parse("MD5 (a.iso) = \(String(repeating: "b", count: 32))", fileName: nil) == .invalid(.weakAlgorithm("MD5")))
        #expect(ChecksumInput.parse("sha1:\(String(repeating: "b", count: 40))", fileName: nil) == .invalid(.weakAlgorithm("SHA-1")))
        // Satırın türü uzunluğa uymuyor.
        #expect(ChecksumInput.parse("SHA256 (a.iso) = \(Self.sha512)", fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse("sha512:\(Self.sha256)", fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.parse(String(repeating: "a", count: ChecksumInput.maxLength + 1), fileName: nil) == .invalid(.notAChecksum))
        #expect(ChecksumInput.Outcome.invalid(.notAChecksum).blocksAdding)
        #expect(ExpectedChecksum(algorithm: .sha256, digest: Self.sha512) == nil)
        #expect(ExpectedChecksum(algorithm: .sha512, digest: Self.sha512)?.algorithm.displayName == "SHA-512")
    }

    /// Özet indirme başına bir aria2 seçeneğidir: yalnızca tek bir http, https ya da ftp bağlantısına verilir. Boş alan
    /// hiçbir zaman eklemeyi engellemez.
    @Test func aChecksumNeedsExactlyOneWebLink() throws {
        let iso = try Self.link("https://example.com/dosyalar/descarcator-1.0.dmg")
        let other = try Self.link("ftp://example.com/b.bin")
        let magnet = try Self.link("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
        #expect(ChecksumInput.evaluate(Self.sha256, links: [iso]).checksum?.digest == Self.sha256)
        #expect(ChecksumInput.evaluate("\(Self.sha256)  descarcator-1.0.dmg\n\(Self.sha512)  x", links: [iso]).checksum?.digest == Self.sha256)
        #expect(ChecksumInput.evaluate(Self.sha256, links: [iso, other]) == .invalid(.needsOneLink))
        #expect(ChecksumInput.evaluate(Self.sha256, links: [magnet]) == .invalid(.needsOneLink))
        #expect(ChecksumInput.evaluate(Self.sha256, links: []) == .invalid(.needsOneLink))
        #expect(ChecksumInput.evaluate("", links: [iso, other, magnet]) == .empty)
        // Geçersiz metin her durumda nedeniyle söylenir.
        #expect(ChecksumInput.evaluate("xyz", links: [iso, other]) == .invalid(.notAChecksum))
    }

    /// Kayıt özeti saklar; eski kayıtlarda alan yoktur, daha yeni bir sürümün bilinmeyen türü ya da bozuk özet kaydı
    /// bozmadan yok sayılır. Yeni doğrulama sonuçları ve not da saklanır; eski sürümler onları okuyamazsa yok sayar.
    @Test func recordsStoreTheChecksumBackwardCompatibly() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let checksum = try #require(ExpectedChecksum(algorithm: .sha256, digest: Self.sha256))
        var record = TransferRecord(id: TransferID(engine: .aria2, native: "a1"), name: "a.iso", status: .queued,
                                    source: "https://example.com/a.iso", addedAt: Date(timeIntervalSince1970: 1_792_800_000),
                                    expectedChecksum: checksum)
        #expect(try decoder.decode(TransferRecord.self, from: try encoder.encode(record)).expectedChecksum == checksum)
        let json = String(decoding: try encoder.encode(record), as: UTF8.self)
        #expect(json.contains(#""algorithm":"sha-256""#) && json.contains(Self.sha256))
        for value: TransferVerification in [.expectedChecksumMatched("sha-256"), .expectedChecksumMismatch("sha-512")] {
            record.verification = value
            #expect(try decoder.decode(TransferRecord.self, from: try encoder.encode(record)).verification == value)
        }
        record.status = .failed
        record.note = .checksumMismatch
        #expect(try decoder.decode(TransferRecord.self, from: try encoder.encode(record)).note == .checksumMismatch)

        let old = try decoder.decode(TransferRecord.self, from: Data(#"{"id":{"engine":"aria2","native":"a1"},"name":"a.iso","status":"failed"}"#.utf8))
        #expect(old.expectedChecksum == nil && old.name == "a.iso" && old.status == .failed)
        for future in [
            #"{"algorithm":"sha3-256","digest":"\#(Self.sha256)"}"#,
            #"{"algorithm":"sha-256","digest":"zz"}"#,
            #"{"algorithm":"sha-256","digest":"\#(Self.sha512)"}"#,
            #""sha-256=\#(Self.sha256)""#,
            #"{"digest":"\#(Self.sha256)"}"#,
        ] {
            let text = #"{"id":{"engine":"aria2","native":"a2"},"name":"b.iso","status":"queued","labels":["iş"],"#
                + #""expectedChecksum":\#(future),"note":"gelecekteNot","verification":{"gelecekteSonuc":{"_0":"x"}}}"#
            let decoded = try decoder.decode(TransferRecord.self, from: Data(text.utf8))
            #expect(decoded.expectedChecksum == nil && decoded.name == "b.iso" && decoded.labels == ["iş"], "\(future)")
            #expect(decoded.note == nil && decoded.verification == nil)
        }
        // Bir kayıt dosyasının tamamı da okunur.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("checksum-records-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = TransferRecordStore(url: url)
        try store.save([record])
        #expect(store.load() == .loaded([record]))
    }

    /// aria2 1.37.0'ın `tellStatus` biçimleri (2026-10-28'de paketteki aria2 ve yerel bir sunucuyla yakalandı, yollar
    /// kısaltıldı): özet uydu, uymadı (hata 32, metinsiz, `completedLength` "0"), denetleniyor (`verifiedLength`),
    /// bulunamadı (hata 3).
    @Test func aria2StatusShapesMapToTheModel() throws {
        let decode = { (text: String) throws -> Transfer in try #require(Aria2Mapper.transfer(from: try JSONValue.decode(Data(text.utf8)))) }
        let match = try decode(#"{"bitfield": "e0", "completedLength": "3000000", "connections": "0", "dir": "/d", "downloadSpeed": "0", "errorCode": "0", "errorMessage": "", "files": [{"completedLength": "3000000", "index": "1", "length": "3000000", "path": "/d/good.bin", "selected": "true", "uris": [{"status": "used", "uri": "http://127.0.0.1:1/good.bin"}]}], "gid": "2b1e0aec71c5f19f", "numPieces": "3", "pieceLength": "1048576", "status": "complete", "totalLength": "3000000", "uploadLength": "0", "uploadSpeed": "0"}"#)
        #expect(match.status == .completed && match.noteKey == nil && match.errorMessage == nil)
        let mismatch = try decode(#"{"bitfield": "00", "completedLength": "0", "connections": "0", "dir": "/d", "downloadSpeed": "0", "errorCode": "32", "errorMessage": "", "files": [{"completedLength": "0", "index": "1", "length": "3000000", "path": "/d/bad.bin", "selected": "true", "uris": [{"status": "used", "uri": "http://127.0.0.1:1/bad.bin"}]}], "gid": "5d6c50f4cf93c231", "numPieces": "3", "pieceLength": "1048576", "status": "error", "totalLength": "3000000", "uploadLength": "0", "uploadSpeed": "0"}"#)
        #expect(mismatch.status == .failed && mismatch.noteKey == .checksumMismatch && mismatch.errorMessage == nil)
        #expect(mismatch.localPath?.path == "/d/bad.bin" && mismatch.completedBytes == 0 && mismatch.totalBytes == 3_000_000)
        #expect(mismatch.diskProblem == nil, "özet hatası disk beklemesi değildir")
        let checking = try decode(#"{"completedLength": "400000000", "downloadSpeed": "422386483", "gid": "82df7710b835df23", "status": "active", "totalLength": "400000000", "verifiedLength": "696320"}"#)
        #expect(checking.status == .checking && checking.downloadSpeed == 0 && checking.etaSeconds == nil)
        let pending = try decode(#"{"completedLength": "400000000", "gid": "82df7710b835df24", "status": "active", "totalLength": "400000000", "verifyIntegrityPending": "true"}"#)
        #expect(pending.status == .checking)
        let downloading = try decode(#"{"completedLength": "3031040", "downloadSpeed": "233156923", "gid": "82df7710b835df23", "status": "active", "totalLength": "400000000"}"#)
        #expect(downloading.status == .downloading)
        let missing = try decode(#"{"completedLength": "0", "downloadSpeed": "0", "errorCode": "3", "errorMessage": "Resource not found", "gid": "357da25038a93a8b", "status": "error", "totalLength": "0"}"#)
        #expect(missing.status == .failed && missing.noteKey == nil && missing.errorMessage == "Resource not found")
        #expect(Aria2Client.statusKeys.contains("verifiedLength") && Aria2Client.statusKeys.contains("verifyIntegrityPending"))
    }

    /// `addUri` seçenekleri: özet yalnızca verilince ve aria2'nin biçiminde ("sha-256=<küçük harfli onaltılık>").
    @Test func addURIsSendsTheChecksumOption() async throws {
        let transport = FakeTransport([FakeTransport.json(["result": "aaaa"]), FakeTransport.json(["result": "bbbb"])])
        let client = Aria2Client(port: 6800, secret: "gizli", transport: transport)
        let checksum = try #require(ExpectedChecksum(algorithm: .sha256, digest: Self.sha256.uppercased()))
        #expect(try await client.addURIs(["https://example.com/a.iso"], directory: URL(fileURLWithPath: "/tmp/d"), checksum: checksum) == "aaaa")
        #expect(try await client.addURIs(["https://example.com/b.iso"], directory: URL(fileURLWithPath: "/tmp/d"), paused: true) == "bbbb")
        let first = try #require(transport.recorded.first?.body["params"]?.array?.last)
        #expect(first["checksum"]?.string == "sha-256=" + Self.sha256 && first["dir"]?.string == "/tmp/d" && first["pause"] == nil)
        let second = try #require(transport.recorded.last?.body["params"]?.array?.last)
        #expect(second["checksum"] == nil && second["pause"]?.string == "true")
    }
}
