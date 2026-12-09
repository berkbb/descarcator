// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// aria2 ve Transmission'ın uygulama içi güncellemesi (kaynaktan derleme): ağa çıkmaz ve hiçbir şey derlemez. Ağ ve
/// derleme adımları yerine yanıt veren kapanışlar çalışır; paket, geçici klasördeki ad-hoc imzalı sahte bir uygulamadır ve
/// gerçek `codesign` ile imzalanır. Yalnızca `EngineBuildProcess` sınamaları küçük bir kabuk betiği çalıştırır.
@Suite struct EngineSourceBuildTests {
    typealias Helpers = EngineInstallTests
    typealias InstallError = RcloneUpdateInstaller.InstallError
    typealias BuildError = EngineSourceInstaller.BuildError

    static let version = "4.1.5"
    static let programs = ["transmission-daemon", "transmission-create"]

    // MARK: Yardımcılar

    /// Ad-hoc imzalı sahte uygulama: ana program, Transmission'ın iki programı, kaynak notu ve derleme betikleri.
    static func fakeApp(in folder: URL, scripts: Bool = true) throws -> URL {
        let app = folder.appendingPathComponent("Fake.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let info: [String: Any] = ["CFBundleExecutable": "Fake", "CFBundleIdentifier": "local.test.fake", "CFBundlePackageType": "APPL",
                                   "CFBundleName": "Fake", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"]
        try Helpers.write(try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
                          to: contents.appendingPathComponent("Info.plist"), mode: 0o644)
        try Helpers.write(try Helpers.thinProgram(from: "/bin/echo"), to: contents.appendingPathComponent("MacOS/Fake"))
        for name in programs + ["aria2c"] {
            try Helpers.write(try Helpers.thinProgram(from: "/usr/bin/false"), to: contents.appendingPathComponent("MacOS/\(name)"))
            #expect(try Helpers.run("/usr/bin/codesign", ["--force", "--sign", "-", contents.appendingPathComponent("MacOS/\(name)").path]).status == 0)
        }
        try Helpers.write(Data("name=transmission\nversion=4.1.4\n".utf8),
                          to: contents.appendingPathComponent("Resources/transmission-SOURCE.txt"), mode: 0o644)
        if scripts {
            for name in ["engine-common.sh", "build-aria2.sh", "build-transmission.sh"] {
                try Helpers.write(Data("#!/bin/bash\nexit 0\n".utf8), to: contents.appendingPathComponent("Resources/EngineBuild/\(name)"))
            }
        }
        let entitlements = folder.appendingPathComponent("fake.entitlements")
        try Helpers.write(try PropertyListSerialization.data(fromPropertyList: [Helpers.entitlement: true], format: .xml, options: 0),
                          to: entitlements, mode: 0o644)
        #expect(try Helpers.run("/usr/bin/codesign", ["--force", "--sign", "-", "--entitlements", entitlements.path, app.path]).status == 0)
        return app
    }

    static func releaseReply(_ kind: EngineKind = .transmission, version: String = version, digest: String?) -> Data {
        var asset: [String: Any] = [
            "name": EngineSourceInstaller.tarballName(kind, version: version),
            "url": "https://api.github.com/repos/\(EngineUpdateChecker.repository(for: kind))/releases/assets/77",
        ]
        if let digest { asset["digest"] = "sha256:" + digest }
        return (try? JSONSerialization.data(withJSONObject: ["assets": [asset]])) ?? Data()
    }

    /// Derleme yerine çalışan adım: betiğin `--dest` klasörüne programları ve `SOURCE.txt`'yi koyar.
    static func fakeBuild(programs names: [String] = programs, program: Data? = nil, exitCode: Int32 = 0, calls: Helpers.Calls)
        -> @Sendable (URL, [String], URL) async throws -> OneShot.Output {
        { script, arguments, work in
            calls.add("build " + script.lastPathComponent + " " + arguments.joined(separator: " ")
                .replacingOccurrences(of: work.path, with: "<work>"))
            guard exitCode == 0 else { return OneShot.Output(exitCode: exitCode, text: "▸ make\nmake: *** [all] Error 2\nHATA: derleme başarısız\n") }
            let index = try #require(arguments.firstIndex(of: "--dest"))
            let destination = URL(fileURLWithPath: arguments[index + 1])
            for name in names {
                try Helpers.write(try program ?? Helpers.thinProgram(from: "/usr/bin/true"), to: destination.appendingPathComponent(name))
            }
            try Data("name=transmission\nversion=4.1.5\n".utf8).write(to: destination.appendingPathComponent("SOURCE.txt"))
            return OneShot.Output(exitCode: 0, text: "STATUS=built\nVERSION=4.1.5\n")
        }
    }

    /// Ağ yerine yanıt veren adımlar. `tarball` indirilen kaynak paketinin yerine geçer.
    static func steps(tarball: URL, release: Data? = nil, releaseStatus: Int = 200, tools: Result<EngineSourceInstaller.Tools, BuildError>
                        = .success(.init(cmake: URL(fileURLWithPath: "/opt/test/bin/cmake"))),
                      reported: String? = version, calls: Helpers.Calls = Helpers.Calls(),
                      build: (@Sendable (URL, [String], URL) async throws -> OneShot.Output)? = nil) throws -> EngineSourceInstaller.Steps {
        let release = try release ?? releaseReply(digest: UpdateChecksums.sha256(of: tarball))
        return EngineSourceInstaller.Steps(
            download: { request in
                calls.add("download " + (request.url?.absoluteString ?? ""))
                let copy = tarball.deletingLastPathComponent().appendingPathComponent("download-\(UUID().uuidString)")
                try FileManager.default.copyItem(at: tarball, to: copy)
                return (copy, 200)
            },
            data: { request in
                calls.add("data " + (request.url?.absoluteString ?? ""))
                return (release, releaseStatus)
            },
            tools: { kind in
                calls.add("tools " + kind.rawValue)
                return try tools.get()
            },
            build: build ?? fakeBuild(calls: calls),
            reportedVersion: { _ in reported })
    }

    struct Fixture {
        let work: Helpers.Workspace
        let app: URL
        let tarball: URL
        let workRoot: URL
        var engines: [URL] { EngineSourceBuildTests.programs.map { app.appendingPathComponent("Contents/MacOS/\($0)") } }
        var note: URL { app.appendingPathComponent("Contents/Resources/transmission-SOURCE.txt") }

        init(scripts: Bool = true) throws {
            work = try Helpers.Workspace()
            app = try EngineSourceBuildTests.fakeApp(in: try work.folder("app"), scripts: scripts)
            tarball = try work.folder("release").appendingPathComponent("transmission-4.1.5.tar.xz")
            try Data("kaynak paketi".utf8).write(to: tarball)
            workRoot = try work.folder("build")
        }

        func install(_ kind: EngineKind = .transmission, version: String = EngineSourceBuildTests.version, bundle: URL?? = nil,
                     steps: EngineSourceInstaller.Steps,
                     codesign: @escaping EngineBundleInstaller.Codesign = EngineBundleInstaller.liveCodesign) async throws -> EngineSourceInstaller.Installed {
            try await EngineSourceInstaller.install(kind, version: version, bundle: bundle ?? app, workRoot: workRoot, steps: steps,
                                                    codesign: codesign)
        }

        var leftovers: [String] { (try? FileManager.default.contentsOfDirectory(atPath: workRoot.path)) ?? [] }
    }

    /// İmza çağrılarını sayan (ve istenirse bir kez başarısız olan) `codesign`.
    static func counting(_ calls: Helpers.Calls, failFirst failing: String? = nil) -> EngineBundleInstaller.Codesign {
        let live = EngineBundleInstaller.liveCodesign
        return { arguments in
            let kind = arguments.contains { $0.hasPrefix("--preserve-metadata") } ? "sign-bundle"
                : arguments.first == "--force" ? "sign-program" : arguments.first == "--verify" ? "verify" : "read"
            calls.add(kind)
            if kind == failing, calls.all.filter({ $0 == kind }).count == 1 {
                return OneShot.Output(exitCode: 1, text: "Fake.app: a sealed resource is missing or invalid\n")
            }
            return try await live(arguments)
        }
    }

    // MARK: Adlar ve adresler

    @Test func namesAddressesAndArgumentsComeFromTheEngineAndAPlainVersion() throws {
        typealias Installer = EngineSourceInstaller
        #expect(Installer.programs(for: .aria2) == ["aria2c"] && Installer.programs(for: .transmission) == Self.programs)
        #expect(Installer.programs(for: .rclone).isEmpty && !Installer.isBuiltFromSource(.rclone) && Installer.isBuiltFromSource(.aria2))
        // aria2'nin etiketi "release-" ile başlar; Transmission'ınki sürümün kendisidir.
        #expect(Installer.tarballURL(.aria2, version: "1.38.0")?.absoluteString
                == "https://github.com/aria2/aria2/releases/download/release-1.38.0/aria2-1.38.0.tar.xz")
        #expect(Installer.tarballURL(.transmission, version: "4.1.5")?.absoluteString
                == "https://github.com/transmission/transmission/releases/download/4.1.5/transmission-4.1.5.tar.xz")
        #expect(Installer.releaseURL(.aria2, version: "1.38.0")?.absoluteString
                == "https://api.github.com/repos/aria2/aria2/releases/tags/release-1.38.0")
        #expect(Installer.scriptName(for: .aria2) == "build-aria2.sh" && Installer.scriptName(for: .transmission) == "build-transmission.sh")

        // Betiğin argümanları sabit bir listedir; cmake yalnızca Transmission'a verilir.
        let tools = Installer.Tools(cmake: URL(fileURLWithPath: "/opt/homebrew/bin/cmake"))
        let tarball = URL(fileURLWithPath: "/w/aria2-1.38.0.tar.xz"), out = URL(fileURLWithPath: "/w/out")
        #expect(Installer.arguments(.aria2, version: "1.38.0", digest: "ab", tarball: tarball, destination: out, tools: tools)
                == ["--version", "1.38.0", "--sha256", "ab", "--tarball", "/w/aria2-1.38.0.tar.xz", "--dest", "/w/out"])
        #expect(Installer.arguments(.transmission, version: "4.1.5", digest: "ab", tarball: tarball, destination: out, tools: tools).suffix(2)
                == ["--cmake", "/opt/homebrew/bin/cmake"])

        // Sabit özetler derleme betiklerindekilerle aynıdır; betikler uygulamanın verdiği seçenekleri tanır.
        let aria2 = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/build-aria2.sh"), encoding: .utf8)
        let transmission = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/build-transmission.sh"), encoding: .utf8)
        let pinnedAria2 = try #require(Installer.pinnedDigest(.aria2, version: "1.37.0"))
        let pinnedTransmission = try #require(Installer.pinnedDigest(.transmission, version: "4.1.4"))
        #expect(aria2.contains("VERSION=\"1.37.0\"") && aria2.contains("DEFAULT_SHA256=\"\(pinnedAria2)\""))
        #expect(transmission.contains("VERSION=\"4.1.4\"") && transmission.contains("DEFAULT_SHA256=\"\(pinnedTransmission)\""))
        #expect(Installer.pinnedDigest(.aria2, version: "1.38.0") == nil && Installer.pinnedDigest(.transmission, version: "4.1.5") == nil)
        for option in ["--version)", "--sha256)", "--tarball)", "--dest)"] { #expect(aria2.contains(option) && transmission.contains(option)) }
        #expect(transmission.contains("--cmake)"))
        // Pakette betikler yan yanadır (Contents/Resources/EngineBuild): ortak işlevler betiğin kendi klasöründen okunur.
        #expect(aria2.contains("source \"$HERE/engine-common.sh\"") && transmission.contains("source \"$HERE/engine-common.sh\""))

        // Betikler pakete girer ve paket denetimi depodakilerle aynı olduklarına bakar.
        let buildApp = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/build_app.sh"), encoding: .utf8)
        let verifyBundle = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/verify_bundle.sh"), encoding: .utf8)
        let names = "for script in \(Installer.commonScriptName) \(Installer.scriptName(for: .aria2)) \(Installer.scriptName(for: .transmission)); do"
        #expect(buildApp.contains(names) && buildApp.contains("Contents/Resources/\(Installer.scriptsFolderName)/$script"))
        #expect(verifyBundle.contains(names) && verifyBundle.contains("cmp -s \"$ROOT/Scripts/$script\" \"$BUNDLED_SCRIPT\""))

        #expect(Installer.version(of: "aria2c", output: "aria2 version 1.37.0\nCopyright (C) 2006, 2019 Tatsuhiro Tsujikawa\n") == "1.37.0")
        #expect(Installer.version(of: "transmission-daemon", output: "transmission-daemon 4.1.5 (a6d907d9ea)\n") == "4.1.5")
        #expect(Installer.version(of: "transmission-create", output: "transmission-create 4.1.5 (a6d907d9ea)\n") == "4.1.5")
        #expect(Installer.version(of: "transmission-create", output: "transmission-daemon 4.1.5 (a6d907d9ea)\n") == nil)
    }

    @Test func cmakeIsLookedUpOnlyInTheKnownPlaces() throws {
        let work = try Helpers.Workspace()
        let folder = try work.folder("bin")
        let cmake = folder.appendingPathComponent("cmake")
        #expect(EngineBuildTools.cmake(candidates: [cmake.path]) == nil)
        try Helpers.write(Data("#!/bin/sh\n".utf8), to: cmake, mode: 0o644)
        #expect(EngineBuildTools.cmake(candidates: [cmake.path]) == nil, "çalıştırılamayan dosya cmake sayılmaz")
        chmod(cmake.path, 0o755)
        #expect(EngineBuildTools.cmake(candidates: ["/nonexistent/cmake", cmake.path]) == cmake)
        #expect(EngineBuildTools.cmakeCandidates.allSatisfy { $0.hasPrefix("/") && $0.hasSuffix("/cmake") })
    }

    // MARK: Kurulum

    @Test func bothTransmissionProgramsAreReplacedWithOneSignatureAndTheBundleStaysValid() async throws {
        let fixture = try Fixture()
        let before = fixture.engines.map { Helpers.programID($0) }
        let calls = Helpers.Calls()
        let signs = Helpers.Calls()
        let installed = try await fixture.install(steps: try Self.steps(tarball: fixture.tarball, calls: calls), codesign: Self.counting(signs))
        #expect(installed == EngineSourceInstaller.Installed(kind: .transmission, version: "4.1.5", programs: fixture.engines))

        // Sıra: araçlar ağdan önce; özet GitHub'ın yanıtından; betik sabit argümanlarla ve uygulamanın bulduğu cmake ile.
        let digest = try UpdateChecksums.sha256(of: fixture.tarball)
        #expect(calls.all == [
            "tools transmission",
            "data https://api.github.com/repos/transmission/transmission/releases/tags/4.1.5",
            "download https://github.com/transmission/transmission/releases/download/4.1.5/transmission-4.1.5.tar.xz",
            "build build-transmission.sh --version 4.1.5 --sha256 \(digest) --tarball <work>/transmission-4.1.5.tar.xz --dest <work>/out "
                + "--cmake /opt/test/bin/cmake",
        ])
        // İki program da yenisi; her biri imzalandı, paket bir kez imzalandı ve bir kez doğrulandı.
        for (engine, old) in zip(fixture.engines, before) { #expect(Helpers.programID(engine) != old && Helpers.programID(engine) != nil) }
        #expect(signs.all.filter { $0 == "sign-program" }.count == 2)
        #expect(signs.all.filter { $0 == "sign-bundle" }.count == 1 && signs.all.filter { $0 == "verify" }.count == 1)
        #expect(try Helpers.verifies(fixture.app))
        #expect(try Helpers.describe(fixture.app).contains(Helpers.entitlement), "paketin yetkisi korunur")
        // Kaynak notu betiğin yazdığıdır; nasıl kurulduğu eklenir.
        let note = try String(contentsOf: fixture.note, encoding: .utf8)
        #expect(note.hasPrefix("name=transmission\nversion=4.1.5\n") && note.contains("installed_by=in-app engine update"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.engines[0].deletingLastPathComponent().path).sorted()
                == ["Fake", "aria2c", "transmission-create", "transmission-daemon"], "pakette yedek ya da geçici dosya kalmaz")
        #expect(fixture.leftovers.isEmpty, "çalışma klasörü silinir")
    }

    @Test func nothingIsDownloadedWhenTheBundleTheScriptsOrAToolIsMissing() async throws {
        let fixture = try Fixture()
        let calls = Helpers.Calls()
        func failure(_ kind: EngineKind = .transmission, version: String = Self.version, bundle: URL?? = nil,
                     tools: Result<EngineSourceInstaller.Tools, BuildError> = .success(.init())) async throws -> Error? {
            do {
                _ = try await fixture.install(kind, version: version, bundle: bundle, steps: try Self.steps(tarball: fixture.tarball, tools: tools, calls: calls))
                return nil
            } catch {
                return error
            }
        }
        #expect(try await failure(.rclone) as? BuildError == .unsupportedEngine)
        #expect(try await failure(version: "4.1.5; rm -rf /") as? InstallError == .invalidVersion)
        #expect(try await failure(version: "4.1.5-beta.1") as? InstallError == .invalidVersion)
        // Paket yok (geliştirme çalıştırması) ya da uygulama değil: kaynaktan derlenen motorun başka kurulum yeri yoktur.
        #expect(try await failure(bundle: .some(nil)) as? BuildError == .bundleRefused(.notAnApp))
        #expect(try await failure(bundle: fixture.work.root) as? BuildError == .bundleRefused(.notAnApp))
        #expect(calls.all.isEmpty, "araçlar bile sorulmadı")

        // Araç eksik: ağa çıkılmaz.
        #expect(try await failure(tools: .failure(.missingTool(.developerTools))) as? BuildError == .missingTool(.developerTools))
        #expect(try await failure(tools: .failure(.missingTool(.cmake))) as? BuildError == .missingTool(.cmake))
        #expect(calls.all == ["tools transmission", "tools transmission"])

        // Betikler pakette yok.
        let bare = try Fixture(scripts: false)
        do {
            _ = try await bare.install(steps: try Self.steps(tarball: bare.tarball, calls: calls))
            Issue.record("betikler olmadan derleme başladı")
        } catch {
            #expect(error as? BuildError == .scriptsMissing)
        }
        #expect(calls.all.count == 2)

        // Yazılamayan paket: reddedilir, hiçbir şey indirilmez.
        let macOS = fixture.app.appendingPathComponent("Contents/MacOS")
        chmod(macOS.path, 0o555)
        #expect(try await failure() as? BuildError == .bundleRefused(.notWritable))
        chmod(macOS.path, 0o755)
        #expect(calls.all.count == 2 && fixture.leftovers.isEmpty)
    }

    @Test func aMissingOrDifferentChecksumBuildsNothing() async throws {
        let fixture = try Fixture()
        let calls = Helpers.Calls()
        func failure(_ kind: EngineKind = .transmission, version: String = Self.version, release: Data?, status: Int = 200) async throws -> InstallError? {
            do {
                _ = try await fixture.install(kind, version: version, steps: try Self.steps(tarball: fixture.tarball, release: release,
                                                                                            releaseStatus: status, calls: calls))
                return nil
            } catch {
                return error as? InstallError
            }
        }
        // GitHub özet yayımlamamış: kurulmaz (indirme bile yapılmaz).
        #expect(try await failure(release: Self.releaseReply(digest: nil)) == .digestMissing)
        #expect(try await failure(release: Data("{}".utf8)) == .digestMissing)
        #expect(!calls.all.contains { $0.hasPrefix("download") })
        // Sürüm yanıtı alınamadı ve sabit özet yok.
        #expect(try await failure(release: nil, status: 503) == .downloadFailed(503))
        // Yayımlanan özet indirilen paketinkiyle aynı değil.
        #expect(try await failure(release: Self.releaseReply(digest: String(repeating: "a", count: 64))) == .digestMismatch)

        // Betikte sabitlenmiş sürüm (aria2 1.37.0: GitHub özet yayımlamaz): sabit özet kullanılır; sürüm yanıtı alınamasa
        // da olur. Buradaki sahte paket o özeti tutmaz.
        #expect(try await failure(.aria2, version: "1.37.0", release: Self.releaseReply(.aria2, version: "1.37.0", digest: nil)) == .digestMismatch)
        #expect(try await failure(.aria2, version: "1.37.0", release: nil, status: 503) == .digestMismatch)
        // GitHub da özet yayımlıyorsa sabit özetle aynı olmalı: indirmeden önce durur.
        let downloads = calls.all.filter { $0.hasPrefix("download") }.count
        #expect(try await failure(.aria2, version: "1.37.0",
                                  release: Self.releaseReply(.aria2, version: "1.37.0", digest: String(repeating: "b", count: 64))) == .digestMismatch)
        #expect(calls.all.filter { $0.hasPrefix("download") }.count == downloads)

        #expect(!calls.all.contains { $0.hasPrefix("build") }, "hiçbir denemede derleme başlamadı")
        #expect(try Helpers.verifies(fixture.app))
        #expect(fixture.leftovers.isEmpty)
    }

    @Test func aFailedBuildOrAWrongProgramLeavesTheBundleUntouched() async throws {
        let fixture = try Fixture()
        let before = fixture.engines.map { Helpers.programID($0) }
        let oldNote = try Data(contentsOf: fixture.note)
        let signs = Helpers.Calls()
        func failure(reported: String? = Self.version, build: @escaping @Sendable (URL, [String], URL) async throws -> OneShot.Output) async throws -> Error? {
            do {
                _ = try await fixture.install(steps: try Self.steps(tarball: fixture.tarball, reported: reported, build: build),
                                              codesign: Self.counting(signs))
                return nil
            } catch {
                return error
            }
        }
        let calls = Helpers.Calls()
        // Betik hata verdi: çıktısının son satırları hatada.
        guard case .buildFailed(let lines)? = try await failure(build: Self.fakeBuild(exitCode: 1, calls: calls)) as? BuildError else {
            Issue.record("derleme hatası bildirilmedi")
            return
        }
        #expect(lines.contains("make: *** [all] Error 2"))
        // Betik başarılı dedi ama programlardan biri yok, Mach-O değil ya da başka sürümü bildiriyor.
        #expect(try await failure(build: Self.fakeBuild(programs: ["transmission-daemon"], calls: calls)) as? InstallError == .notArm64Program)
        #expect(try await failure(build: Self.fakeBuild(program: Data("#!/bin/sh\n".utf8), calls: calls)) as? InstallError == .notArm64Program)
        #expect(try await failure(reported: "4.1.4", build: Self.fakeBuild(calls: calls)) as? InstallError == .versionMismatch(found: "4.1.4"))
        #expect(try await failure(reported: nil, build: Self.fakeBuild(calls: calls)) as? InstallError == .versionMismatch(found: ""))
        // Derleme iptal edildi.
        #expect(try await failure(build: { _, _, _ in throw CancellationError() }) is CancellationError)

        #expect(fixture.engines.map { Helpers.programID($0) } == before)
        #expect(try Data(contentsOf: fixture.note) == oldNote)
        #expect(!signs.all.contains { $0.hasPrefix("sign") }, "paket hiç imzalanmadı")
        #expect(try Helpers.verifies(fixture.app))
        #expect(fixture.leftovers.isEmpty)
    }

    @Test func aBundleThatDoesNotVerifyGetsBothPreviousProgramsBack() async throws {
        for failing in ["sign-bundle", "verify"] {
            let fixture = try Fixture()
            let before = fixture.engines.map { Helpers.programID($0) }
            let oldNote = try Data(contentsOf: fixture.note)
            let signs = Helpers.Calls()
            do {
                _ = try await fixture.install(steps: try Self.steps(tarball: fixture.tarball), codesign: Self.counting(signs, failFirst: failing))
                Issue.record("doğrulanamayan paket kurulmuş sayıldı (\(failing))")
            } catch let error as InstallError {
                guard case .signingFailed(let reason) = error else { Issue.record("\(error)"); continue }
                #expect(reason.contains("sealed resource") && !reason.contains("could not be restored"), "\(failing)")
            }
            #expect(fixture.engines.map { Helpers.programID($0) } == before, "iki program da geri kondu (\(failing))")
            #expect(try Data(contentsOf: fixture.note) == oldNote)
            #expect(try Helpers.verifies(fixture.app))
            #expect(try Helpers.describe(fixture.app).contains(Helpers.entitlement))
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.engines[0].deletingLastPathComponent().path).count == 4)
            #expect(fixture.leftovers.isEmpty)
        }
    }

    @Test func aSecondProgramThatCannotBePutInPlaceRollsTheFirstBack() async throws {
        let fixture = try Fixture()
        let before = fixture.engines.map { Helpers.programID($0) }
        let backups = try fixture.work.folder("backups")
        let fresh = try fixture.work.folder("fresh").appendingPathComponent("transmission-daemon")
        try Helpers.write(try Helpers.thinProgram(from: "/usr/bin/true"), to: fresh)
        // İkinci program yok: ilki yerine konmuştur ve geri alınmalıdır.
        do {
            _ = try await EngineBundleInstaller.replace(
                programs: [("transmission-daemon", fresh), ("transmission-create", fresh.deletingLastPathComponent().appendingPathComponent("yok"))],
                in: fixture.app, backupDirectory: backups, codesign: EngineBundleInstaller.liveCodesign)
            Issue.record("eksik programla kurulum tamamlandı")
        } catch let error as InstallError {
            guard case .installFailed = error else { Issue.record("\(error)"); return }
        }
        #expect(fixture.engines.map { Helpers.programID($0) } == before)
        #expect(try Helpers.verifies(fixture.app))
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty, "yedekler silinir")
    }

    // MARK: Derleme süreci

    static func script(_ text: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("build-test.sh")
        try Helpers.write(Data(("#!/bin/bash\n" + text + "\n").utf8), to: url)
        return url
    }

    @Test func theBuildRunsWithACleanEnvironmentInItsWorkFolderAndReturnsTheEndOfItsOutput() async throws {
        let work = try Helpers.Workspace()
        let folder = try work.folder("work")
        let script = try Self.script(#"echo "args:$*"; echo "home:$HOME"; echo "tmp:$TMPDIR"; echo "pwd:$(pwd -P)"; env | wc -l; echo "oops" >&2; exit 7"#,
                                     in: try work.folder("scripts"))
        let output = try await EngineBuildProcess.run(script: script, arguments: ["--version", "1.0", "a b"], work: folder, launcher: nil)
        let lines = output.text.split(whereSeparator: \.isNewline).map(String.init)
        #expect(output.exitCode == 7)
        #expect(lines.contains("args:--version 1.0 a b") && lines.contains("oops"), "çıktı ve hata birlikte")
        #expect(lines.contains("home:\(folder.path)/home") && lines.contains("tmp:\(folder.path)/tmp"))
        #expect(lines.contains { $0.hasPrefix("pwd:") && $0.hasSuffix("/work") })
        // Kullanıcının ortamından hiçbir şey geçmez (bash'in kendi eklediği birkaç değişken dışında).
        #expect(!output.text.contains(NSHomeDirectory() + "\n") && EngineBuildProcess.environment(work: folder).keys.sorted() == ["HOME", "LANG", "LC_ALL", "PATH", "TMPDIR"])
        #expect(EngineBuildProcess.tail(of: folder.appendingPathComponent("yok.log")).isEmpty)
    }

    @Test func cancellingTheBuildStopsTheScriptAndTheProcessesItStarted() async throws {
        let work = try Helpers.Workspace()
        let folder = try work.folder("work")
        let pidFile = folder.appendingPathComponent("child.pid")
        // Betik bir alt süreç başlatır ve bekler (make'in derleyicileri gibi).
        let script = try Self.script(#"/bin/sleep 300 & echo $! > "$1"; wait"#, in: try work.folder("scripts"))
        let task = Task { try await EngineBuildProcess.run(script: script, arguments: [pidFile.path], work: folder, launcher: nil, gracePeriod: 2) }
        var child: pid_t = 0
        for _ in 0..<500 where child == 0 {
            try await Task.sleep(for: .milliseconds(20))
            child = pid_t((try? String(contentsOf: pidFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        }
        try #require(child > 0 && kill(child, 0) == 0, "betiğin alt süreci başlamadı")
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("iptal edilen derleme sonuç döndürdü")
        } catch {
            #expect(error is CancellationError)
        }
        var gone = false
        for _ in 0..<250 where !gone {
            gone = kill(child, 0) != 0
            if !gone { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(gone, "betiğin başlattığı süreç de durduruldu (süreç grubu)")
    }

    @Test func theSandboxedBuildWritesOnlyInItsWorkFolder() async throws {
        let work = try Helpers.Workspace()
        let folder = try work.folder("work")
        let outside = try work.folder("outside")
        let script = try Self.script(#"echo in > "$1/inside.txt" && echo INSIDE-OK; echo out > "$2/outside.txt" 2>/dev/null || echo OUTSIDE-DENIED; "#
                                        + #"echo x > /dev/null && echo NULL-OK"#, in: try work.folder("scripts"))
        let output = try await EngineBuildProcess.run(script: script, arguments: [folder.path, outside.path], work: folder,
                                                      launcher: EngineSandbox.launcher)
        #expect(output.exitCode == 0)
        #expect(output.text.contains("INSIDE-OK") && output.text.contains("OUTSIDE-DENIED") && output.text.contains("NULL-OK"))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("inside.txt").path))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("outside.txt").path))
        let profile = EngineBuildProcess.profile(work: folder)
        #expect(profile.contains("(deny network*)") && profile.contains("(deny file-write*)"))
        // Başlatıcı yoksa kum havuzsuz çalıştırılmaz.
        await #expect(throws: EngineError.self) {
            _ = try await EngineBuildProcess.run(script: script, arguments: [], work: folder, launcher: work.root.appendingPathComponent("no-sandbox-exec"))
        }
    }
}
