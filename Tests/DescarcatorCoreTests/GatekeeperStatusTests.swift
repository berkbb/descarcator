// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Gatekeeper durumu (madde 446): spctl'in çıktısının çözümü ve sınırlı okuma. Gerçek spctl yalnızca son, salt okunur
/// denemede çalışır (`--status`); öbürleri sahte yürütülebilirlerle.
@Suite struct GatekeeperStatusTests {
    @Test func parsesSpctlStatusOutput() {
        #expect(GatekeeperStatus.parse("assessments enabled\n") == .enabled)
        #expect(GatekeeperStatus.parse("assessments disabled\n") == .disabled)
        #expect(GatekeeperStatus.parse("  Assessments Disabled  \r\n") == .disabled)
        #expect(GatekeeperStatus.parse("spctl: note\nassessments enabled") == .enabled)
        // Boş, tanınmayan ya da çelişkili çıktı bilinmiyordur, hiçbir zaman "kapalı" değil.
        for output in ["", " \n\n", "assessments", "assessments enabled?", "assessments not enabled",
                       "assessments enabled\nassessments disabled", "spctl: unrecognized option `--status'",
                       "developer id enabled", "assessments disabled (developer mode)"] {
            #expect(GatekeeperStatus.parse(output) == .unknown, "\(output.debugDescription)")
        }
    }

    /// Okuma her zaman yalnızca `--status` verir; çıkış kodu önemsizdir (spctl kapalıyken 1 döndürür); zaman aşımı,
    /// başlatılamayan süreç ve tanınmayan çıktı bilinmiyordur.
    @Test func readsThroughTheBoundedRunner() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorGatekeeper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func script(_ name: String, _ body: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }
        let enabled = try script("enabled", #"[ "$*" = "--status" ] && echo "assessments enabled" && exit 0; echo other; exit 2"#)
        let disabled = try script("disabled", #"[ "$*" = "--status" ] && echo "assessments disabled" >&2 && exit 1; echo other"#)
        let slow = try script("slow", "sleep 5; echo 'assessments disabled'")
        let garbage = try script("garbage", "echo 'something else'")
        #expect(await GatekeeperStatus.read(executable: enabled, timeout: 5) == .enabled)
        #expect(await GatekeeperStatus.read(executable: disabled, timeout: 5) == .disabled)
        #expect(await GatekeeperStatus.read(executable: garbage, timeout: 5) == .unknown)
        let started = Date()
        #expect(await GatekeeperStatus.read(executable: slow, timeout: 0.3) == .unknown)
        #expect(Date().timeIntervalSince(started) < 4)
        #expect(await GatekeeperStatus.read(executable: folder.appendingPathComponent("missing"), timeout: 1) == .unknown)
    }

    /// Bu Mac'in gerçek yanıtı (salt okunur `spctl --status`, hızlı): açık ya da kapalı olarak tanınır.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: GatekeeperStatus.spctl.path)))
    func readsThisMacsRealStatus() async {
        let status = await GatekeeperStatus.read()
        #expect(status == .enabled || status == .disabled)
    }
}
