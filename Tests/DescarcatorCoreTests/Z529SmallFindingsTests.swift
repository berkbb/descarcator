// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 529: `TorrentNames.conflict` her yolu en çok bir kez yoklar, bulunamayan klasörün içine bakmaz ve yanıtı eski
/// hesapla (aşağıda yalnızca karşılaştırma için tutulur) aynıdır: sabit tohumlu karışık ağaçlarda (klasörler, dosyalar,
/// ".part" dosyaları, kırık ve döngülü sembolik bağlantılar, büyük-küçük harf ve Unicode biçimi farkları). Geçici klasörler.
@Suite struct Z529TorrentConflictTests {
    /// Madde 529'dan önceki hesap: ad başına `fileExists` ve `destinationOfSymbolicLink`, dosya ve ".part" için ayrı ayrı.
    private static func oldConflict(paths: [String], in directory: URL, reserved: Set<String> = []) -> TorrentNameConflict? {
        func exists(_ url: URL) -> Bool {
            FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
        }
        guard let top = TorrentNames.topLevel(of: paths) else { return nil }
        let item = directory.appendingPathComponent(top.name)
        let topExists = exists(item)
        guard topExists || (top.isFile && exists(URL(fileURLWithPath: item.path + ".part"))) else {
            guard reserved.contains(TorrentNames.reservedKey(top.name)) else { return nil }
            return TorrentNameConflict(name: top.name, isFile: top.isFile, existingFiles: 0, totalFiles: paths.count)
        }
        let existing = paths.filter { path in
            let url = directory.appendingPathComponent(path)
            return exists(url) || exists(URL(fileURLWithPath: url.path + ".part"))
        }.count
        return TorrentNameConflict(name: top.name, isFile: top.isFile, existingFiles: existing, totalFiles: paths.count)
    }

    /// Harf büyüklüğü ve Unicode biçimi (é birleşik ve ayrışık) farklı adlar, nokta ve ".part" ile biten adlar.
    private static let names = ["a", "A", "b", "\u{E9}", "e\u{301}", "c.part", "d.bin", ".x"]

    /// Rastgele bir ağaç: klasörler (en çok iki düzey), dosyalar, ".part" dosyaları, kırık bağlantılar, bulunduğu klasörü
    /// gösteren (döngülü) bağlantılar ve var olmayabilen bir klasörü gösteren bağlantılar.
    private static func build(_ folder: URL, depth: Int, root: URL, _ generator: inout PerfEquivalenceTests.Generator) throws {
        for _ in 0..<Int.random(in: 0...4, using: &generator) {
            let name = names.randomElement(using: &generator)!
            let url = folder.appendingPathComponent(name)
            var info = stat()
            // Ad diskte (harf büyüklüğü ya da Unicode biçimi ayrımsız) zaten kullanılıyor.
            if lstat(url.path, &info) == 0 || lstat(url.path + ".part", &info) == 0 { continue }
            switch Int.random(in: 0..<7, using: &generator) {
            case 0 where depth < 2, 1 where depth < 2:
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                try build(url, depth: depth + 1, root: root, &generator)
            case 2:
                try Data("p".utf8).write(to: URL(fileURLWithPath: url.path + ".part"))
            case 3:
                try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: "/yok/z529/\(name)")
            case 4:
                try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: folder.path)
            case 5:
                try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: root.appendingPathComponent("a").path)
            default:
                try Data("f".utf8).write(to: url)
            }
        }
    }

    /// Torrentin dosya yolları: çoğunlukla ortak bir üst klasörün altında, bazen tek dosya, arada üst adı farklı yollar.
    private static func paths(_ generator: inout PerfEquivalenceTests.Generator) -> [String] {
        let top = names.randomElement(using: &generator)!
        if Int.random(in: 0..<5, using: &generator) == 0 { return [top] }
        return (0..<Int.random(in: 1...6, using: &generator)).map { _ in
            let head = Int.random(in: 0..<10, using: &generator) == 0 ? names.randomElement(using: &generator)! : top
            let rest = (0..<Int.random(in: 1...3, using: &generator)).map { _ in names.randomElement(using: &generator)! }
            return ([head] + rest).joined(separator: "/")
        }
    }

    @Test func z529ConflictMatchesTheOldLogicOnRandomTrees() throws {
        var generator = PerfEquivalenceTests.Generator(state: 529)
        for round in 0..<150 {
            let workspace = try Workspace("z529-conflict")
            try Self.build(workspace.root, depth: 0, root: workspace.root, &generator)
            let folders = [workspace.root, URL(fileURLWithPath: workspace.root.path + "/", isDirectory: true),
                           workspace.url("a"), workspace.url("yok")]
            for _ in 0..<40 {
                let paths = Self.paths(&generator)
                let reserved = Set(Self.names.filter { _ in Int.random(in: 0..<4, using: &generator) == 0 }.map(TorrentNames.reservedKey))
                let folder = folders.randomElement(using: &generator)!
                let expected = Self.oldConflict(paths: paths, in: folder, reserved: reserved)
                #expect(TorrentNames.conflict(paths: paths, in: folder, reserved: reserved) == expected,
                        "tur \(round): \(paths.debugDescription) \(folder.path)")
            }
        }
    }

    /// Üst klasör var, dosyaların hemen hiçbiri yok (ölçülen yavaş durum, 5 000 dosya): yalnızca üst klasör, var olan dosya
    /// ve 50 alt klasör yoklanır. Var olan klasördeki olmayan dosyalarda ad ve ".part" birer kez yoklanır; hiçbir yol iki kez
    /// yoklanmaz.
    @Test func z529EachPathIsProbedOnceAndNothingBelowAMissingFolder() throws {
        let workspace = try Workspace("z529-probes")
        try workspace.write("Albüm/var.bin", Data("x".utf8))
        var paths = ["Albüm/var.bin"]
        for folder in 0..<50 {
            for file in 0..<100 { paths.append("Albüm/alt\(folder)/dosya\(file).bin") }
        }
        var probes: [String] = []
        let deep = TorrentNames.conflict(paths: paths, in: workspace.root, reserved: [], probe: { path in
            probes.append(path)
            return TorrentNames.present(path)
        })
        #expect(deep == Self.oldConflict(paths: paths, in: workspace.root))
        #expect(deep == TorrentNameConflict(name: "Albüm", isFile: false, existingFiles: 1, totalFiles: 5_001))
        #expect(probes.count == 52, "üst klasör, var olan dosya ve 50 alt klasör")
        #expect(Set(probes).count == probes.count)

        let flat = ["Albüm/var.bin"] + (0..<100).map { "Albüm/yok\($0).bin" }
        probes = []
        let shallow = TorrentNames.conflict(paths: flat, in: workspace.root, reserved: [], probe: { path in
            probes.append(path)
            return TorrentNames.present(path)
        })
        #expect(shallow == Self.oldConflict(paths: flat, in: workspace.root))
        #expect(shallow?.existingFiles == 1)
        #expect(probes.count == 2 + 200 && Set(probes).count == probes.count)

        // Üst klasör yoksa içine hiç bakılmaz.
        probes = []
        #expect(TorrentNames.conflict(paths: paths, in: workspace.url("yok"), reserved: [], probe: { path in
            probes.append(path)
            return TorrentNames.present(path)
        }) == nil)
        #expect(probes.count == 1)
    }

    /// Tek `lstat`'lık yoklama `exists` ile aynı yanıtı verir: dosya, klasör, hedefi olan ve kırık bağlantı, olmayan ad.
    @Test func z529PresentAnswersLikeExists() throws {
        let workspace = try Workspace("z529-present")
        let file = try workspace.write("dosya", Data())
        let folder = try workspace.mkdir("klasör")
        let link = workspace.url("bağlantı")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: file.path)
        let broken = workspace.url("kırık")
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/yok/z529")
        for url in [file, folder, link, broken, workspace.url("yok"), workspace.url("dosya/alt"), workspace.url("kırık/alt"),
                    workspace.url("Klasö\u{0308}r"), workspace.url("klasör/../dosya")] {
            #expect(TorrentNames.present(url.path) == TorrentNames.exists(url), "\(url.path)")
        }
        #expect(!TorrentNames.present(""))
    }
}

/// Madde 529: Developer ID imzası sertleştirilmiş çalışma zamanıyla atılır; "Bitince Mac'i Kapat" loginwindow'a Apple olayı
/// gönderdiği için uygulamanın tek yetkisi `com.apple.security.automation.apple-events`'tir ve `build_app.sh` uygulamayı
/// onunla imzalar. Kullanım açıklaması Info.plist'tedir.
@Suite struct Z529ShutDownEntitlementTests {
    @Test func z529AppIsSignedWithOnlyTheAppleEventsEntitlement() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Descarcator.entitlements"))
        let entitlements = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(Set(entitlements.keys) == ["com.apple.security.automation.apple-events"])
        #expect(entitlements["com.apple.security.automation.apple-events"] as? Bool == true)

        let script = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/build_app.sh"), encoding: .utf8)
        let appSigning = script.split(separator: "\n").filter { $0.hasPrefix("codesign ") && $0.hasSuffix("\"$APP\"") }
        #expect(appSigning == [#"codesign "${SIGN_ARGS[@]}" --entitlements "$ROOT/Support/Descarcator.entitlements" "$APP""#])

        let infoData = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
        let info = try #require(try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any])
        #expect((info["NSAppleEventsUsageDescription"] as? String)?.isEmpty == false)
        #expect(MacShutDown.shutDownEventID == 0x7368_7574, "kAEShutDown, loginwindow'a")
    }
}
