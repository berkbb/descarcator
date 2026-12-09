// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// rclone'un uygulama içinden kurulumu: iki özetle doğrulama, arşivden tek dosya, Mach-O ve sürüm denetimi, uygulama
/// paketinin içine kurulum (gerçek `codesign` ile, geçici klasördeki sahte bir pakette) ve yönetilen klasöre geri düşüş.
/// Ağa çıkmaz; kullanıcının Library'sine, /Applications'a ya da deponun derlenmiş uygulamasına dokunmaz.
@Suite struct EngineInstallTests {
    static let version = "1.76.0"
    static let entitlement = "com.apple.security.automation.apple-events"

    /// Geçici çalışma klasörü; sınama bitince silinir.
    final class Workspace {
        let root: URL
        var managed: URL { root.appendingPathComponent("support/engine", isDirectory: true) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorEngineInstall-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit {
            // Yazılamaz yapılan klasörler silinebilsin.
            if let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let url as URL in items { chmod(url.path, 0o755) }
            }
            try? FileManager.default.removeItem(at: root)
        }

        func folder(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    /// İsteklerin kaydı (kapanışlar başka iş parçacıklarında çalışır).
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
    }

    // MARK: Yardımcılar

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], in directory: URL? = nil) throws -> (status: Int32, text: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Bir sistem aracının (evrensel ikili) arm64 dilimi: küçük, gerçek, imzalanabilir bir Mach-O programı. Çalıştırılmaz.
    static func thinProgram(from tool: String) throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: tool))
        func big(_ offset: Int) -> Int { data.subdata(in: offset..<offset + 4).reduce(0) { $0 << 8 | Int($1) } }
        try #require(data.count > 8 && big(0) == 0xcafe_babe, "\(tool) evrensel bir ikili değil")
        for index in 0..<big(4) {
            let entry = 8 + index * 20
            if big(entry) == 0x0100_000c { return data.subdata(in: big(entry + 8)..<big(entry + 8) + big(entry + 12)) }
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    /// Programın LC_UUID değeri: imzalama değiştirmez, iki ayrı programı birbirinden ayırır.
    static func programID(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count > 32 else { return nil }
        func little(_ offset: Int) -> Int { data.subdata(in: offset..<offset + 4).reversed().reduce(0) { $0 << 8 | Int($1) } }
        var offset = 32
        for _ in 0..<little(16) {
            guard offset + 24 <= data.count else { return nil }
            if little(offset) == 0x1b { return data.subdata(in: offset + 8..<offset + 24).map { String(format: "%02x", $0) }.joined() }
            offset += little(offset + 4)
        }
        return nil
    }

    static func write(_ data: Data, to url: URL, mode: mode_t = 0o755) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        chmod(url.path, mode)
    }

    /// Resmî arşivin biçiminde bir zip: `rclone-v<sürüm>-osx-arm64/<member>`.
    static func archive(_ program: Data, member: String = "rclone", in folder: URL) throws -> URL {
        let name = "rclone-v\(version)-osx-arm64"
        try write(program, to: folder.appendingPathComponent(name).appendingPathComponent(member))
        let zip = folder.appendingPathComponent(name + ".zip")
        #expect(try run("/usr/bin/zip", ["-q", "-r", zip.lastPathComponent, name], in: folder).status == 0)
        return zip
    }

    static func releaseReply(digest: String?, assetURL: String = "https://api.github.com/repos/rclone/rclone/releases/assets/4242") -> Data {
        var asset: [String: Any] = ["name": RcloneUpdateInstaller.archiveName(version: version), "url": assetURL]
        if let digest { asset["digest"] = "sha256:" + digest }
        return (try? JSONSerialization.data(withJSONObject: ["tag_name": "v" + version, "assets": [asset]])) ?? Data()
    }

    /// Ağ yerine yanıt veren adımlar; arşiv gerçek `unzip` ile açılır (kum havuzsuz, yerel dosya).
    static func steps(archive: URL, release: Data? = nil, sums: String? = nil, reported: String? = "v" + version,
                      pageStatus: Int = 200, releaseStatus: Int = 200, calls: Calls = Calls()) throws -> RcloneUpdateInstaller.Steps {
        let digest = try UpdateChecksums.sha256(of: archive)
        let name = archive.lastPathComponent
        let release = release ?? releaseReply(digest: digest)
        let sums = sums ?? "\(digest)  \(name)\n\(String(repeating: "0", count: 64))  rclone-v\(version)-linux-amd64.zip\n"
        let downloads = archive.deletingLastPathComponent()
        return RcloneUpdateInstaller.Steps(
            download: { request in
                let url = try #require(request.url)
                calls.add("download " + url.absoluteString + (request.value(forHTTPHeaderField: "Accept").map { " " + $0 } ?? ""))
                let copy = downloads.appendingPathComponent("download-\(UUID().uuidString)")
                try FileManager.default.copyItem(at: archive, to: copy)
                return (copy, url.host == "github.com" ? pageStatus : 200)
            },
            data: { request in
                let url = try #require(request.url)
                calls.add("data " + url.absoluteString)
                if url.host == "api.github.com", url.path.contains("/releases/tags/") { return (release, releaseStatus) }
                return (Data(sums.utf8), 200)
            },
            extract: RcloneUpdateInstaller.Steps.live(sandbox: nil).extract,
            reportedVersion: { _ in reported })
    }

    /// Geçici klasörde ad-hoc imzalı sahte bir uygulama paketi: ana program, `rclone`, kaynak notu ve Apple olayları yetkisi.
    static func fakeApp(in folder: URL, engine: Data) throws -> URL {
        let app = folder.appendingPathComponent("Fake.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let info: [String: Any] = ["CFBundleExecutable": "Fake", "CFBundleIdentifier": "local.test.fake", "CFBundlePackageType": "APPL",
                                   "CFBundleName": "Fake", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"]
        try write(try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
                  to: contents.appendingPathComponent("Info.plist"), mode: 0o644)
        try write(try thinProgram(from: "/bin/echo"), to: contents.appendingPathComponent("MacOS/Fake"))
        try write(engine, to: contents.appendingPathComponent("MacOS/rclone"))
        try write(Data("name=rclone\nversion=v1.75.2\n".utf8), to: contents.appendingPathComponent("Resources/rclone-SOURCE.txt"), mode: 0o644)
        let entitlements = folder.appendingPathComponent("fake.entitlements")
        try write(try PropertyListSerialization.data(fromPropertyList: [entitlement: true], format: .xml, options: 0), to: entitlements, mode: 0o644)
        // Derleme betiğindeki sıra: önce motor, sonra paket (yetkileriyle).
        #expect(try run("/usr/bin/codesign", ["--force", "--sign", "-", contents.appendingPathComponent("MacOS/rclone").path]).status == 0)
        #expect(try run("/usr/bin/codesign", ["--force", "--sign", "-", "--entitlements", entitlements.path, app.path]).status == 0)
        return app
    }

    static func describe(_ app: URL) throws -> String {
        try run("/usr/bin/codesign", ["-dv", "--entitlements", "-", app.path]).text
    }

    static func verifies(_ app: URL) throws -> Bool {
        try run("/usr/bin/codesign", ["--verify", "--strict", app.path]).status == 0
    }

    static func stagingLeftovers(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix(".staging-") }
    }

    // MARK: Adlar, yanıtın okunması, program denetimi

    @Test func namesAndAddressesComeFromAPlainVersionOnly() {
        #expect(RcloneUpdateInstaller.isPlainVersion("1.76.0") && RcloneUpdateInstaller.isPlainVersion("1.76"))
        for junk in ["", "v1.76.0", "1", "1.76.0-beta", "1..0", "1.76.0/../x", "1.76.0 ", "1.2.3.4.5", "١.٢.٣", "1.7654321.0"] {
            #expect(!RcloneUpdateInstaller.isPlainVersion(junk), "\(junk.debugDescription)")
        }
        #expect(RcloneUpdateInstaller.archiveName(version: "1.76.0") == "rclone-v1.76.0-osx-arm64.zip")
        #expect(RcloneUpdateInstaller.memberName(version: "1.76.0") == "rclone-v1.76.0-osx-arm64/rclone")
        #expect(RcloneUpdateInstaller.downloadURL(version: "1.76.0", file: "SHA256SUMS")?.absoluteString
            == "https://github.com/rclone/rclone/releases/download/v1.76.0/SHA256SUMS")
    }

    @Test func onlyAWellFormedDigestAndTheSameRepositorysAssetAddressAreRead() {
        let name = RcloneUpdateInstaller.archiveName(version: Self.version)
        let digest = String(repeating: "ab", count: 32)
        let good = RcloneUpdateInstaller.asset(named: name, in: Self.releaseReply(digest: digest))
        #expect(good?.digest == digest && good?.apiURL?.absoluteString == "https://api.github.com/repos/rclone/rclone/releases/assets/4242")
        #expect(RcloneUpdateInstaller.asset(named: "other.zip", in: Self.releaseReply(digest: digest)) == nil)
        #expect(RcloneUpdateInstaller.asset(named: name, in: Data("not json".utf8)) == nil)
        for bad in ["abc", String(repeating: "zz", count: 32), String(repeating: "ab", count: 33)] {
            #expect(RcloneUpdateInstaller.asset(named: name, in: Self.releaseReply(digest: bad))?.digest == nil, "\(bad)")
        }
        // Başka bir deponun, başka bir sunucunun ya da sayı olmayan bir dosya kimliğinin adresi kullanılmaz.
        for address in ["https://api.github.com/repos/someone/rclone/releases/assets/1", "https://example.com/repos/rclone/rclone/releases/assets/1",
                        "https://api.github.com/repos/rclone/rclone/releases/assets/1/../../x", "http://api.github.com/repos/rclone/rclone/releases/assets/1"] {
            #expect(RcloneUpdateInstaller.asset(named: name, in: Self.releaseReply(digest: digest, assetURL: address))?.apiURL == nil, "\(address)")
        }
    }

    @Test func onlyAThinArm64ProgramFilePasses() throws {
        let work = try Workspace()
        let program = work.root.appendingPathComponent("program")
        try Self.write(try Self.thinProgram(from: "/usr/bin/true"), to: program)
        #expect(RcloneUpdateInstaller.isThinArm64Program(program))
        let link = work.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: program)
        #expect(!RcloneUpdateInstaller.isThinArm64Program(link), "sembolik bağ izlenmez")
        #expect(!RcloneUpdateInstaller.isThinArm64Program(URL(fileURLWithPath: "/usr/bin/true")), "evrensel ikili")
        let script = work.root.appendingPathComponent("script")
        try Self.write(Data("#!/bin/sh\necho v1.76.0\n".utf8), to: script)
        #expect(!RcloneUpdateInstaller.isThinArm64Program(script) && !RcloneUpdateInstaller.isThinArm64Program(work.root))
    }

    // MARK: Yönetilen klasöre kurulum ve reddedilen indirmeler

    @Test func aVerifiedReleaseIsInstalledInTheManagedFolderWhenThereIsNoBundle() async throws {
        let work = try Workspace()
        let program = try Self.thinProgram(from: "/usr/bin/true")
        let zip = try Self.archive(program, in: try work.folder("release"))
        // Önceki bir kopyanın yerine konur.
        try Self.write(Data("old".utf8), to: work.managed.appendingPathComponent("rclone"))
        let calls = Calls()
        let installed = try await RcloneUpdateInstaller.install(version: Self.version, into: work.managed,
                                                                steps: try Self.steps(archive: zip, calls: calls))
        let target = work.managed.appendingPathComponent("rclone")
        #expect(installed.url == target && installed.version == "v1.76.0" && installed.place == .managed(.notAnApp))
        #expect(try Data(contentsOf: target) == program, "yönetilen kopya yeniden imzalanmaz: indirilen dosyanın kendisidir")
        #expect(try installed.sha256 == UpdateChecksums.sha256(of: target))
        #expect(FileManager.default.isExecutableFile(atPath: target.path))
        #expect(Self.stagingLeftovers(in: work.managed).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: zip.deletingLastPathComponent().path).filter { $0.hasPrefix("download-") }.isEmpty,
                "indirilen arşiv silinir")
        #expect(calls.all == ["data https://api.github.com/repos/rclone/rclone/releases/tags/v1.76.0",
                              "data https://github.com/rclone/rclone/releases/download/v1.76.0/SHA256SUMS",
                              "download https://github.com/rclone/rclone/releases/download/v1.76.0/rclone-v1.76.0-osx-arm64.zip"])
    }

    @Test func everyFailedCheckInstallsNothing() async throws {
        typealias InstallError = RcloneUpdateInstaller.InstallError
        let work = try Workspace()
        let program = try Self.thinProgram(from: "/usr/bin/true")
        let zip = try Self.archive(program, in: try work.folder("release"))
        let digest = try UpdateChecksums.sha256(of: zip)
        let name = zip.lastPathComponent
        let other = String(repeating: "cd", count: 32)
        let wrongMember = try Self.archive(program, member: "rclone.1", in: try work.folder("no-member"))
        let script = try Self.archive(Data("#!/bin/sh\necho rclone v1.76.0\n".utf8), in: try work.folder("script"))

        var cases: [(String, RcloneUpdateInstaller.Steps, String, InstallError)] = [
            ("sürüm bir adres parçası olamaz", try Self.steps(archive: zip), "1.76.0/../x", .invalidVersion),
            ("GitHub özeti yok", try Self.steps(archive: zip, release: Self.releaseReply(digest: nil)), Self.version, .digestMissing),
            ("SHA256SUMS arşivi anmıyor", try Self.steps(archive: zip, sums: "\(digest)  another.zip\n"), Self.version, .digestMissing),
            ("iki kaynak ayrı özet veriyor", try Self.steps(archive: zip, sums: "\(other)  \(name)\n"), Self.version, .digestMismatch),
            ("inen dosya özeti tutmuyor", try Self.steps(archive: zip, release: Self.releaseReply(digest: other), sums: "\(other)  \(name)\n"),
             Self.version, .digestMismatch),
            ("arşivde beklenen dosya yok", try Self.steps(archive: wrongMember), Self.version, .archiveUnreadable),
            ("dosya bir arm64 programı değil", try Self.steps(archive: script), Self.version, .notArm64Program),
            ("program başka sürüm bildiriyor", try Self.steps(archive: zip, reported: "v1.75.0"), Self.version, .versionMismatch(found: "v1.75.0")),
            ("program sürüm bildirmiyor", try Self.steps(archive: zip, reported: nil), Self.version, .versionMismatch(found: "")),
            ("sürüm bilgisi alınamıyor", try Self.steps(archive: zip, releaseStatus: 404), Self.version, .downloadFailed(404)),
        ]
        // Başka bir deponun dosya adresi yedek olarak kullanılmaz: indirme ucu yanıt vermezse kurulum yapılmaz.
        let foreign = Self.releaseReply(digest: digest, assetURL: "https://api.github.com/repos/someone/rclone/releases/assets/1")
        cases.append(("indirme ucu 504, yedek adres başka depo", try Self.steps(archive: zip, release: foreign, pageStatus: 504),
                      Self.version, .downloadFailed(504)))
        let app = try Self.fakeApp(in: try work.folder("app"), engine: try Self.thinProgram(from: "/usr/bin/false"))
        let before = Self.programID(app.appendingPathComponent("Contents/MacOS/rclone"))
        for (label, steps, version, expected) in cases {
            await #expect(throws: expected, "\(label)") {
                try await RcloneUpdateInstaller.install(version: version, into: work.managed, bundle: app, steps: steps)
            }
            #expect(!FileManager.default.fileExists(atPath: work.managed.appendingPathComponent("rclone").path), "\(label)")
            #expect(Self.stagingLeftovers(in: work.managed).isEmpty, "\(label)")
        }
        #expect(Self.programID(app.appendingPathComponent("Contents/MacOS/rclone")) == before, "paketteki motora dokunulmadı")
        #expect(try Self.verifies(app))
    }

    @Test func aDownloadEndpointThatDoesNotAnswerFallsBackToTheSameRepositorysAssetAddress() async throws {
        let work = try Workspace()
        let zip = try Self.archive(try Self.thinProgram(from: "/usr/bin/true"), in: try work.folder("release"))
        let calls = Calls()
        let installed = try await RcloneUpdateInstaller.install(version: Self.version, into: work.managed,
                                                                steps: try Self.steps(archive: zip, pageStatus: 504, calls: calls))
        #expect(installed.place == .managed(.notAnApp))
        #expect(calls.all.suffix(2) == ["download https://github.com/rclone/rclone/releases/download/v1.76.0/rclone-v1.76.0-osx-arm64.zip",
                                        "download https://api.github.com/repos/rclone/rclone/releases/assets/4242 application/octet-stream"])
    }

    // MARK: Yönetilen kopyanın çalıştırılma koşulu

    @Test func aManagedCopyRunsOnlyWithItsRecordedDigestAndWhileNewerThanTheBundledEngine() throws {
        let work = try Workspace()
        let file = ManagedEngines.url(for: .rclone, in: work.managed)
        #expect(file.lastPathComponent == "rclone")
        #expect(ManagedEngines.evaluate(record: nil, file: file, bundledVersion: "v1.75.2") == .none)
        let record = ManagedEngine(version: "v1.76.0", sha256: String(repeating: "0", count: 64))
        #expect(ManagedEngines.evaluate(record: record, file: file, bundledVersion: nil) == .removeChanged, "kayıt var, dosya yok")

        try Self.write(Data("program".utf8), to: file)
        #expect(ManagedEngines.evaluate(record: nil, file: file, bundledVersion: nil) == .removeChanged, "kaydı olmayan dosya çalıştırılmaz")
        #expect(ManagedEngines.evaluate(record: record, file: file, bundledVersion: nil) == .removeChanged, "özet tutmuyor")
        let digest = try UpdateChecksums.sha256(of: file)
        let matching = ManagedEngine(version: "v1.76.0", sha256: digest.uppercased())
        #expect(ManagedEngines.evaluate(record: matching, file: file, bundledVersion: "v1.75.2") == .use(file))
        #expect(ManagedEngines.evaluate(record: matching, file: file, bundledVersion: nil) == .use(file), "paketteki sürüm okunamadı")
        // Bir Descarcator güncellemesi aynı ya da daha yeni sürümü getirdi: kopya gereksiz.
        #expect(ManagedEngines.evaluate(record: matching, file: file, bundledVersion: "v1.76.0") == .removeNotNewer)
        #expect(ManagedEngines.evaluate(record: matching, file: file, bundledVersion: "v1.77.1") == .removeNotNewer)

        // Dosyanın yerine konan sembolik bağ (özeti aynı olsa da) izlenmez.
        let elsewhere = work.root.appendingPathComponent("elsewhere")
        try FileManager.default.moveItem(at: file, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        #expect(ManagedEngines.evaluate(record: matching, file: file, bundledVersion: nil) == .removeChanged)
    }

    // MARK: Uygulama paketinin içine kurulum (gerçek codesign, geçici klasördeki sahte paket)

    @Test func theEngineIsReplacedInsideAnAdHocBundleAndTheBundleStaysValid() async throws {
        let work = try Workspace()
        let old = try Self.thinProgram(from: "/usr/bin/false"), new = try Self.thinProgram(from: "/usr/bin/true")
        let app = try Self.fakeApp(in: try work.folder("app"), engine: old)
        let engine = app.appendingPathComponent("Contents/MacOS/rclone")
        let oldID = try #require(Self.programID(engine))
        let before = try Self.describe(app)
        #expect(try Self.verifies(app))
        #expect(before.contains("Signature=adhoc") && before.contains(Self.entitlement))
        let zip = try Self.archive(new, in: try work.folder("release"))
        // Önceki bir yönetilen kopya kurulumu engellemez; ona dokunulmaz (uygulama kaydıyla birlikte kaldırır).
        let installed = try await RcloneUpdateInstaller.install(version: Self.version, into: work.managed, bundle: app,
                                                                steps: try Self.steps(archive: zip))
        #expect(installed.place == .bundle && installed.url == engine && installed.version == "v1.76.0")
        let newID = try #require(Self.programID(engine))
        let unsigned = work.root.appendingPathComponent("new")
        try Self.write(new, to: unsigned)
        #expect(newID != oldID && newID == Self.programID(unsigned), "paketteki motor yeni programdır")
        #expect(try installed.sha256 == UpdateChecksums.sha256(of: engine))
        #expect(try Self.verifies(app), "paket yeniden imzalandıktan sonra geçerli")
        let after = try Self.describe(app)
        for kept in ["Identifier=local.test.fake", "Signature=adhoc", "flags=0x2(adhoc)", Self.entitlement] {
            #expect(before.contains(kept) && after.contains(kept), "\(kept)")
        }
        #expect(try Self.run("/usr/bin/codesign", ["-dv", engine.path]).text.contains("Signature=adhoc"))
        let note = try String(contentsOf: app.appendingPathComponent("Contents/Resources/rclone-SOURCE.txt"), encoding: .utf8)
        let packageDigest = try UpdateChecksums.sha256(of: zip)
        #expect(note.contains("version=v1.76.0") && note.contains("package_sha256_arm64=" + packageDigest))
        #expect(try FileManager.default.contentsOfDirectory(atPath: engine.deletingLastPathComponent().path).sorted() == ["Fake", "rclone"])
        #expect(!FileManager.default.fileExists(atPath: work.managed.appendingPathComponent("rclone").path))
        #expect(Self.stagingLeftovers(in: work.managed).isEmpty, "önceki motorun kopyası doğrulamadan sonra silinir")
    }

    @Test func aBundleThatCannotBeChangedSendsTheEngineToTheManagedFolder() async throws {
        let work = try Workspace()
        let app = try Self.fakeApp(in: try work.folder("app"), engine: try Self.thinProgram(from: "/usr/bin/false"))
        let engine = app.appendingPathComponent("Contents/MacOS/rclone")
        let oldID = Self.programID(engine)
        let zip = try Self.archive(try Self.thinProgram(from: "/usr/bin/true"), in: try work.folder("release"))
        let live = EngineBundleInstaller.liveCodesign
        #expect(await EngineBundleInstaller.refusal(bundle: app, engine: "rclone", codesign: live) == nil)

        // Bir kimlikle imzalanmış paket ad-hoc yeniden imzalanmaz: imza bilgisi "adhoc" demiyorsa hiçbir imzalama çağrılmaz.
        let calls = Calls()
        let identity: EngineBundleInstaller.Codesign = { arguments in
            calls.add(arguments.dropLast().joined(separator: " "))
            if arguments.first == "-dv" {
                return OneShot.Output(exitCode: 0, text: "Identifier=local.test.fake\nAuthority=Developer ID Application: Dummy (ABCDE12345)\n")
            }
            return try await live(arguments)
        }
        let signed = try await RcloneUpdateInstaller.install(version: Self.version, into: work.managed, bundle: app,
                                                             steps: try Self.steps(archive: zip), codesign: identity)
        #expect(signed.place == .managed(.notAdHoc) && signed.url == work.managed.appendingPathComponent("rclone"))
        #expect(calls.all == ["-dv"])
        #expect(Self.programID(engine) == oldID)

        // Yazılamayan paket.
        let folder = engine.deletingLastPathComponent()
        chmod(folder.path, 0o555)
        #expect(await EngineBundleInstaller.refusal(bundle: app, engine: "rclone", codesign: live) == .notWritable)
        let readOnly = try await RcloneUpdateInstaller.install(version: Self.version, into: work.managed, bundle: app,
                                                               steps: try Self.steps(archive: zip))
        chmod(folder.path, 0o755)
        #expect(readOnly.place == .managed(.notWritable))
        #expect(Self.programID(engine) == oldID)
        #expect(try Self.verifies(app))

        // Paket olmayan klasör, motoru olmayan paket ve Gatekeeper'ın geçici kopyası.
        #expect(await EngineBundleInstaller.refusal(bundle: work.root, engine: "rclone", codesign: live) == .notAnApp)
        #expect(await EngineBundleInstaller.refusal(bundle: app, engine: "aria2c", codesign: live) == .notAnApp)
        let moved = try work.folder("AppTranslocation/0000/d").appendingPathComponent("Fake.app")
        try FileManager.default.copyItem(at: app, to: moved)
        #expect(await EngineBundleInstaller.refusal(bundle: moved, engine: "rclone", codesign: live) == .translocated)
    }

    @Test func aBundleThatDoesNotVerifyAfterSigningGetsItsPreviousEngineBack() async throws {
        let work = try Workspace()
        let app = try Self.fakeApp(in: try work.folder("app"), engine: try Self.thinProgram(from: "/usr/bin/false"))
        let engine = app.appendingPathComponent("Contents/MacOS/rclone")
        let oldID = Self.programID(engine)
        let noteURL = app.appendingPathComponent("Contents/Resources/rclone-SOURCE.txt")
        let oldNote = try Data(contentsOf: noteURL)
        let zip = try Self.archive(try Self.thinProgram(from: "/usr/bin/true"), in: try work.folder("release"))
        let live = EngineBundleInstaller.liveCodesign
        let calls = Calls()
        // İlk doğrulama tutmaz; geri alma sonrasındaki doğrulama gerçektir.
        let failingOnce: EngineBundleInstaller.Codesign = { arguments in
            calls.add(arguments.first ?? "")
            if arguments.first == "--verify", calls.all.filter({ $0 == "--verify" }).count == 1 {
                return OneShot.Output(exitCode: 1, text: "Fake.app: a sealed resource is missing or invalid\n")
            }
            return try await live(arguments)
        }
        do {
            _ = try await RcloneUpdateInstaller.install(version: Self.version, into: work.managed, bundle: app,
                                                        steps: try Self.steps(archive: zip), codesign: failingOnce)
            Issue.record("doğrulanamayan paket kurulmuş sayıldı")
        } catch let error as RcloneUpdateInstaller.InstallError {
            guard case .signingFailed(let reason) = error else { Issue.record("\(error)"); return }
            #expect(reason.contains("sealed resource") && !reason.contains("could not be restored"))
        }
        #expect(Self.programID(engine) == oldID, "önceki motor geri kondu")
        #expect(try Data(contentsOf: noteURL) == oldNote)
        #expect(try Self.verifies(app))
        #expect(try Self.describe(app).contains(Self.entitlement))
        #expect(calls.all.filter { $0 == "--verify" }.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: engine.deletingLastPathComponent().path).sorted() == ["Fake", "rclone"])
        #expect(!FileManager.default.fileExists(atPath: work.managed.appendingPathComponent("rclone").path), "imza hatasından sonra başka yere kurulmaz")
        #expect(Self.stagingLeftovers(in: work.managed).isEmpty)
    }
}
