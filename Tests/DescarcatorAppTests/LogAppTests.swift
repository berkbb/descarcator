// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Ayrıntılı motor günlüğü (madde 51) uygulamada, gerçek motorlarla ve test klasörlerinde (sahte destek ve günlük
/// klasörü; kullanıcının günlükleri, yapılandırması ve indirmeleri kullanılmaz). `AppModelTests` ile aynı sırada (tek tek)
/// çalışır.
extension AppModelTests {
    /// Varsayılan olarak kapalıdır: motorlar hata düzeyinde çalışır, diske günlük yazılmaz ama çıktı yine arındırılıp
    /// deftere gider. Açılınca boştaki motorlar ayrıntılı düzeyde yeniden başlar ve satırlar 0600 dosyalara yazılır; RPC
    /// parolaları hiçbir satırda yoktur. Kapatılınca dosyalar hemen bırakılır, motorlar yeniden hata düzeyine döner. Günlük
    /// klasörü her motorun kum havuzunda okunamaz ve yazılamaz.
    @Test func verboseLogsTurnOnAndOffAndRestartIdleEngines() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        #expect(!fixture.settings.verboseEngineLogs)
        #expect(model.logDirectory == fixture.root.appendingPathComponent("support/Logs", isDirectory: true))
        await model.launch()
        #expect(EngineKind.allCases.allSatisfy { model.engineStates[$0]?.isRunning == true })
        #expect(!FileManager.default.fileExists(atPath: model.logDirectory.path))
        for kind in EngineKind.allCases {
            #expect(model.sandboxSetup(for: kind)?.privateFolders.contains(model.logDirectory) == true, "\(kind)")
        }
        let quietPIDs = await Self.pids(model)
        let transmissionQuiet = try Self.arguments(quietPIDs[.transmission])
        #expect(transmissionQuiet.contains("--log-level=error"))

        fixture.settings.verboseEngineLogs = true
        model.verboseLoggingChanged()
        #expect(await waitUntil(model, timeout: 60) {
            EngineKind.allCases.allSatisfy { model.appliedNetwork[$0]?.verboseLog == true && model.engineStates[$0]?.isRunning == true }
        })
        let verbosePIDs = await Self.pids(model)
        #expect(EngineKind.allCases.allSatisfy { verbosePIDs[$0] != quietPIDs[$0] }, "boştaki motorlar yeniden başlar")
        let rcloneArguments = try Self.arguments(verbosePIDs[.rclone])
        #expect(rcloneArguments.contains("DEBUG") && !rcloneArguments.contains("--log-file"))
        let transmissionArguments = try Self.arguments(verbosePIDs[.transmission])
        #expect(transmissionArguments.contains("--log-level=debug"))
        let conf = try String(contentsOf: fixture.root.appendingPathComponent("support/aria2/aria2.conf"), encoding: .utf8)
        #expect(conf.contains("log=-") && conf.contains("log-level=debug"))
        // Birkaç çağrı ayrıntılı satır üretir.
        let rclone = try #require(await model.rclone.client)
        _ = try await rclone.call("config/dump")
        _ = try await model.aria2.client?.version()
        _ = try await model.transmission.client?.version()
        await model.refresh()
        #expect(await waitUntil(model, timeout: 20) {
            EngineKind.allCases.allSatisfy { kind in
                ((try? Data(contentsOf: model.logDirectory.appendingPathComponent("\(kind.rawValue).log")))?.count ?? 0) > 0
            }
        })
        let rpcSecret = String(try #require(conf.split(separator: "\n").first { $0.hasPrefix("rpc-secret=") }).dropFirst("rpc-secret=".count))
        let rcloneBasic = try #require(Data(base64Encoded: String(rclone.authorization.dropFirst("Basic ".count))))
        let rclonePassword = String(String(decoding: rcloneBasic, as: UTF8.self).split(separator: ":", maxSplits: 1).last ?? "")
        for kind in EngineKind.allCases {
            let file = model.logDirectory.appendingPathComponent("\(kind.rawValue).log")
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600, "\(kind)")
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains(rpcSecret) && !text.contains(rclonePassword), "\(kind)")
        }
        let rcloneLog = try String(contentsOf: model.logDirectory.appendingPathComponent("rclone.log"), encoding: .utf8)
        #expect(rcloneLog.contains("DEBUG : rc: \"config/dump\": reply \(LogScrubber.redacted)"), "\(rcloneLog.suffix(2_000))")
        #expect(model.engineLogs[.rclone]?.snapshot().contains { $0.text.contains("config/dump") } == true)

        // Kapatılınca dosyalar hemen bırakılır; motorlar boşalınca hata düzeyine döner.
        fixture.settings.verboseEngineLogs = false
        model.verboseLoggingChanged()
        #expect(EngineKind.allCases.allSatisfy { model.engineLogs[$0]?.currentFile == nil })
        #expect(await waitUntil(model, timeout: 60) {
            EngineKind.allCases.allSatisfy { model.appliedNetwork[$0]?.verboseLog == false && model.engineStates[$0]?.isRunning == true }
        })
        let size = try FileManager.default.attributesOfItem(atPath: model.logDirectory.appendingPathComponent("rclone.log").path)[.size] as? NSNumber
        _ = try await model.rclone.client?.call("config/dump")
        let after = try FileManager.default.attributesOfItem(atPath: model.logDirectory.appendingPathComponent("rclone.log").path)[.size] as? NSNumber
        #expect(size == after, "kapalıyken diske yazılmaz")
    }

    /// Motor sürecinin komut satırı (`KERN_PROCARGS2`).
    static func arguments(_ pid: Int32?) throws -> [String] {
        let pid = try #require(pid)
        return try #require(ProcessArguments.read(pid)).arguments
    }

    /// İleti Günlüğü'nün Kopyala'sı defterdeki (arındırılmış) satırları eskiden yeniye, motor adıyla verir.
    @Test func messageLogCopiesScrubbedLinesOldestFirst() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let book = EngineLogBook(engine: .aria2)
        let process = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sh"),
                                    arguments: ["-c", "echo 'Authorization: Basic QUJDREVGRzEyMw=='; echo 'GET /a?passkey=PK123456'"],
                                    environment: EngineProcess.baseEnvironment(), logBook: book)
        try process.start()
        #expect(await process.waitUntilExit(timeout: 10))
        #expect(await waitUntil(fixture.model, timeout: 5) { book.snapshot().count == 2 })
        let text = MessageLogContent.text(of: book.snapshot())
        #expect(text == "[aria2] Authorization: <redacted>\n[aria2] GET /a?passkey=<redacted>\n", "\(text)")
    }

    /// Finder'da Göster: günlük klasörü (yoksa 0700 oluşturulur) gösterilir.
    @Test func showInFinderRevealsTheLogFolder() async throws {
        let fixture = try await Fixture()
        defer { await fixture.cleanUp() }
        let model = fixture.model
        var revealed: [URL] = []
        model.revealInFinder = { revealed.append($0) }
        model.revealLogFolder()
        #expect(revealed == [model.logDirectory])
        let mode = try FileManager.default.attributesOfItem(atPath: model.logDirectory.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)
    }
}
