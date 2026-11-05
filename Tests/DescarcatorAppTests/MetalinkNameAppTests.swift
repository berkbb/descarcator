// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 441, gerçek aria2 ve 127.0.0.1'deki bir sunucuyla: dosyaları "Project/" altında olan çok dosyalı Metalink, var olan
/// "Project/" klasörüne yazmaz; dosyalar "Project 2/" klasörüne iner ve balon bunu söyler. Kullanıcının klasörü ve Metalink
/// dosyası bayt bayt aynı kalır.
@Suite(.serialized, .enabled(if: allEnginesAvailable))
@MainActor
struct MetalinkNameAppTests {
    /// Klasördeki her dosyanın göreli yolu ve içeriği ("._" dosyaları dahil).
    static func snapshot(_ folder: URL) -> [String: Data] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return Dictionary(uniqueKeysWithValues: paths.compactMap { path in
            (try? Data(contentsOf: folder.appendingPathComponent(path))).map { (path, $0) }
        })
    }

    static func metalink(_ files: [(name: String, served: String, size: Int)], port: UInt16) -> Data {
        let entries = files.map {
            "  <file name=\"\($0.name)\"><size>\($0.size)</size><url>http://127.0.0.1:\(port)/\($0.served)</url></file>"
        }
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
        \(entries.joined(separator: "\n"))
        </metalink>
        """.utf8)
    }

    @Test func aMultiFileMetalinkNeverWritesIntoAnExistingFolder() async throws {
        let fixture = try Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var toasts: [String] = []
        model.toastObserver = { toasts.append($0.message) }
        await model.launch()
        #expect(model.engineStates[.aria2]?.isRunning == true)

        // Kullanıcının klasörü: Metalink'teki bir dosyayla aynı adlı "a.txt" ve başka bir dosya.
        let project = fixture.downloads.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("kullanıcının a.txt dosyası".utf8).write(to: project.appendingPathComponent("a.txt"))
        try Data("kullanıcının başka dosyası".utf8).write(to: project.appendingPathComponent("other.txt"))
        let before = Self.snapshot(project)

        let served = fixture.root.appendingPathComponent("served", isDirectory: true)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let a = Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        let b = Data((0..<90_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let c = Data((0..<60_000).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 11) })
        try a.write(to: served.appendingPathComponent("a.bin"))
        try b.write(to: served.appendingPathComponent("b.bin"))
        try c.write(to: served.appendingPathComponent("c.bin"))
        let (_, port) = try await fixture.serve(served)
        let document = Self.metalink([("Project/a.txt", "a.bin", a.count), ("Project/sub/b.txt", "b.bin", b.count)], port: port)
        let file = fixture.root.appendingPathComponent("project.meta4")
        try document.write(to: file)

        let link = try #require(LinkClassifier.classify(file.path))
        #expect(link.kind == .metalinkFile)
        #expect(await model.add([link], directory: fixture.downloads).isEmpty)
        let kept = fixture.downloads.appendingPathComponent("Project 2", isDirectory: true)
        let landed = await waitUntil(model, timeout: 30) {
            model.transfers.filter { $0.status == .completed && $0.localPath?.path.contains("/downloads/Project 2/") == true }.count == 2
                && Self.snapshot(kept) == ["a.txt": a, "sub/b.txt": b]
        }
        #expect(landed, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") }) \(Self.snapshot(project).keys.sorted())")
        #expect(Self.snapshot(project) == before, "var olan klasör bayt bayt aynı kalır")
        #expect(Set(FileManager.default.subpaths(atPath: project.path) ?? []) == ["a.txt", "other.txt"])
        let toast = fixture.settings.t(.toastMetalinkKeptBoth, "Project", "Project 2")
        #expect(await waitUntil(model) { toasts.contains(toast) }, "\(toasts)")
        #expect(try Data(contentsOf: file) == document, "Metalink dosyasının kendisi değişmez")

        // Yalnızca büyük küçük harfi farklı ad ("PROJECT"): "Project" ve "Project 2" artık var, dosya "PROJECT 3/" klasörüne iner.
        let upper = fixture.root.appendingPathComponent("upper.meta4")
        try Self.metalink([("PROJECT/c.txt", "c.bin", c.count)], port: port).write(to: upper)
        #expect(await model.add([try #require(LinkClassifier.classify(upper.path))], directory: fixture.downloads).isEmpty)
        let third = fixture.downloads.appendingPathComponent("PROJECT 3", isDirectory: true)
        #expect(await waitUntil(model, timeout: 30) {
            model.transfers.contains { $0.status == .completed && $0.localPath?.path.contains("/downloads/PROJECT 3/") == true }
                && Self.snapshot(third) == ["c.txt": c]
        }, "\(model.transfers.map { ($0.name, $0.status, $0.localPath?.path ?? "-") })")
        #expect(await waitUntil(model) { toasts.contains(fixture.settings.t(.toastMetalinkKeptBoth, "PROJECT", "PROJECT 3")) }, "\(toasts)")
        #expect(Self.snapshot(project) == before && Self.snapshot(kept) == ["a.txt": a, "sub/b.txt": b])
        // aria2 her yüklenen Metalink'i indirmenin klasörüne "<sha1>.meta4" olarak saklar (`rpc-save-upload-metadata`
        // varsayılanı) ve oturumu ondan geri yükler: kopyada yeni adlar vardır, yeniden açılış da onları kullanır.
        let listing = (try? FileManager.default.contentsOfDirectory(atPath: fixture.downloads.path)) ?? []
        #expect(Set(listing.filter { !$0.hasSuffix(".meta4") }) == ["Project", "Project 2", "PROJECT 3"], "\(listing)")
        let copies = listing.filter { $0.hasSuffix(".meta4") }.map {
            MetalinkFiles.parse((try? Data(contentsOf: fixture.downloads.appendingPathComponent($0))) ?? Data()).map(\.name)
        }
        #expect(Set(copies) == [["Project 2/a.txt", "Project 2/sub/b.txt"], ["PROJECT 3/c.txt"]], "\(listing)")
    }
}
