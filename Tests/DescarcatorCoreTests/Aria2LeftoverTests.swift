// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 59: aria2'nin listelemediği, kaydı bitmemiş indirme yalnızca güçlü kanıtla "bitti" sayılır: kayıtta yol ve boyut,
/// o yolda tam o boyutta düzenli bir dosya, yanında `.aria2` denetim dosyası yok, beklenen özet varsa uyuyor. Her eksik
/// kanıtın nedeni ayrı ayrı; özet SHA-256 ve SHA-512 ile parça parça okunur, yarıda bırakılabilir.
@Suite struct Aria2LeftoverTests {
    final class Folder {
        let url: URL
        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("Aria2Leftover-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            url = base.resolvingSymlinksInPath()
        }
        deinit { try? FileManager.default.removeItem(at: url) }

        @discardableResult
        func write(_ name: String, _ data: Data, control: Bool = false) throws -> URL {
            let file = url.appendingPathComponent(name)
            try data.write(to: file)
            if control { try Data([1, 2, 3]).write(to: Aria2Leftover.controlFile(for: file)) }
            return file
        }
    }

    static func bytes(_ count: Int, seed: UInt8 = 7) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }

    static func expected(_ data: Data, _ algorithm: ExpectedChecksum.Algorithm = .sha256) -> ExpectedChecksum {
        let hex: String = switch algorithm {
        case .sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        case .sha512: SHA512.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return ExpectedChecksum(algorithm: algorithm, digest: hex)!
    }

    @Test func aCompleteFileWithoutItsControlFileIsFinished() throws {
        let folder = try Folder()
        let data = Self.bytes(300_000)
        let file = try folder.write("rapor.pdf", data)
        let before = Date()
        guard case .finished(let url, let changedAt) = Aria2Leftover.decide(localPath: file.path, totalBytes: 300_000, expected: nil) else {
            Issue.record("bitti sayılmadı")
            return
        }
        #expect(url == file)
        // Dosyanın son durum değişikliği (yazıldığı an), eklenme ile şimdi arasına sıkıştırılır.
        let changed = try #require(changedAt)
        #expect(abs(changed.timeIntervalSince(before)) < 5)
        #expect(Aria2Leftover.finishDate(changedAt: changed, addedAt: before.addingTimeInterval(-60), now: Date()) == changed)
        #expect(Aria2Leftover.finishDate(changedAt: before.addingTimeInterval(-600), addedAt: before.addingTimeInterval(-60), now: Date())
                == before.addingTimeInterval(-60))
        let now = Date()
        #expect(Aria2Leftover.finishDate(changedAt: now.addingTimeInterval(600), addedAt: before, now: now) == now)
        #expect(Aria2Leftover.finishDate(changedAt: nil, addedAt: before, now: now) == now)
    }

    @Test func everyMissingPieceOfEvidenceKeepsItUnfinished() throws {
        let folder = try Folder()
        let full = Self.bytes(300_000)
        // Yarım dosya, denetim dosyasıyla (süren ya da yarıda kalan indirme).
        let partial = try folder.write("yarim.bin", full.prefix(100_000), control: true)
        #expect(Aria2Leftover.decide(localPath: partial.path, totalBytes: 300_000, expected: nil) == .unfinished(.sizeDiffers))
        // Önceden ayrılmış ya da son parçası önce yazılmış yarım dosya: tam boyutta, denetim dosyasıyla.
        let preallocated = try folder.write("ayrilmis.bin", Data(count: 300_000), control: true)
        #expect(Aria2Leftover.decide(localPath: preallocated.path, totalBytes: 300_000, expected: nil) == .unfinished(.controlFile))
        // Denetim dosyası bağlantı olsa da (kırık bile) sayılır.
        let linked = try folder.write("bagli.bin", full)
        try FileManager.default.createSymbolicLink(atPath: linked.path + ".aria2", withDestinationPath: "/nonexistent/x.aria2")
        #expect(Aria2Leftover.decide(localPath: linked.path, totalBytes: 300_000, expected: nil) == .unfinished(.controlFile))
        // Boyut ya da yol yok, dosya yok, klasör, bağlantı, mutlak olmayan yol.
        let complete = try folder.write("tam.bin", full)
        #expect(Aria2Leftover.decide(localPath: complete.path, totalBytes: nil, expected: nil) == .unfinished(.sizeUnknown))
        #expect(Aria2Leftover.decide(localPath: complete.path, totalBytes: 0, expected: nil) == .unfinished(.sizeUnknown))
        #expect(Aria2Leftover.decide(localPath: nil, totalBytes: 300_000, expected: nil) == .unfinished(.noPath))
        #expect(Aria2Leftover.decide(localPath: "tam.bin", totalBytes: 300_000, expected: nil) == .unfinished(.noPath))
        #expect(Aria2Leftover.decide(localPath: folder.url.appendingPathComponent("yok.bin").path, totalBytes: 300_000, expected: nil)
                == .unfinished(.missing))
        #expect(Aria2Leftover.decide(localPath: complete.path, totalBytes: 300_001, expected: nil) == .unfinished(.sizeDiffers))
        let directory = folder.url.appendingPathComponent("klasor", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(Aria2Leftover.decide(localPath: directory.path, totalBytes: 300_000, expected: nil) == .unfinished(.notAFile))
        let symlink = folder.url.appendingPathComponent("baglanti.bin")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: complete)
        #expect(Aria2Leftover.decide(localPath: symlink.path, totalBytes: 300_000, expected: nil) == .unfinished(.notAFile))
        // Hiçbir karar dosyaya dokunmaz.
        #expect(try Data(contentsOf: partial) == full.prefix(100_000) && FileManager.default.fileExists(atPath: partial.path + ".aria2"))
        #expect(try Data(contentsOf: complete) == full)
    }

    @Test func anExpectedChecksumIsVerifiedBeforeItCountsAsFinished() throws {
        let folder = try Folder()
        let data = Self.bytes(2_500_000, seed: 3)
        let other = Self.bytes(2_500_000, seed: 4)
        let file = try folder.write("kalip.iso", data)
        for algorithm in [ExpectedChecksum.Algorithm.sha256, .sha512] {
            #expect(Self.expected(data, algorithm).matches(fileAt: file) == true)
            #expect(Self.expected(other, algorithm).matches(fileAt: file) == false)
            guard case .finished(let url, _) = Aria2Leftover.decide(localPath: file.path, totalBytes: 2_500_000,
                                                                     expected: Self.expected(data, algorithm)) else {
                Issue.record("\(algorithm): özeti uyan dosya bitti sayılmadı")
                continue
            }
            #expect(url == file)
            #expect(Aria2Leftover.decide(localPath: file.path, totalBytes: 2_500_000, expected: Self.expected(other, algorithm))
                    == .checksumMismatch(file))
        }
        // Okunamayan dosya ve yarıda bırakılan okuma: bitti sayılmaz, uymadı da denmez.
        #expect(Self.expected(data).matches(fileAt: folder.url.appendingPathComponent("yok.iso")) == nil)
        #expect(Self.expected(data).matches(fileAt: file) { true } == nil)
        var asked = 0
        #expect(Aria2Leftover.decide(localPath: file.path, totalBytes: 2_500_000, expected: Self.expected(data)) {
            asked += 1
            return asked > 1
        } == .unfinished(.cancelled))
        // Denetim dosyası varken özet hiç okunmaz.
        try Data([0]).write(to: Aria2Leftover.controlFile(for: file))
        #expect(Aria2Leftover.decide(localPath: file.path, totalBytes: 2_500_000, expected: Self.expected(data)) {
            Issue.record("okunmamalıydı")
            return true
        } == .unfinished(.controlFile))
    }
}
