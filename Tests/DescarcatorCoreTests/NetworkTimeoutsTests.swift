// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Zaman aşımları ve yeniden denemeler (madde 49): varsayılanlar önceki sabit değerlerdir, aralıklar uygulanır ve motorlar
/// verilen değerleri kendi seçenekleri olarak bildirir.
@Suite(.serialized) struct NetworkTimeoutsTests {
    /// Varsayılan aria2 satırları önceki sürümün yapılandırmasıyla birebir aynıdır; aralık dışı değerler sınırlara oturur.
    @Test func defaultsAreTheFormerValuesAndRangesApply() throws {
        #expect(Aria2Timeouts.standard.options.map { "\($0.0)=\($0.1)" } == ["max-tries=5", "retry-wait=3", "connect-timeout=30", "timeout=60"])
        let wild = Aria2Timeouts(connectTimeout: 0, timeout: 9_999, maxTries: -3, retryWait: 1_000).clamped
        #expect(wild == Aria2Timeouts(connectTimeout: 1, timeout: 600, maxTries: 0, retryWait: 600))
        let text = try Aria2Configuration.text(port: 1, secret: "x", downloadDirectory: URL(fileURLWithPath: "/tmp"),
                                               session: URL(fileURLWithPath: "/tmp/s"), sessionExists: false, parentPID: 1,
                                               settings: Aria2Configuration.Settings(timeouts: Aria2Timeouts(connectTimeout: 12, timeout: 34, maxTries: 0, retryWait: 7)))
        let lines = Set(text.split(separator: "\n").map(String.init))
        #expect(lines.isSuperset(of: ["connect-timeout=12", "timeout=34", "max-tries=0", "retry-wait=7"]))
        #expect(text.components(separatedBy: "max-tries=").count == 2, "tek satır")

        #expect(RcloneTimeouts.standard.arguments == ["--contimeout", "60s", "--timeout", "300s", "--retries", "3", "--low-level-retries", "10",
                                                     "--retries-sleep", "0s"])
        #expect(RcloneTimeouts(connectTimeout: 0, timeout: 99_999, retries: 0, lowLevelRetries: 500, retrySleep: -1).clamped
                == RcloneTimeouts(connectTimeout: 1, timeout: 3_600, retries: 1, lowLevelRetries: 100, retrySleep: 0))
        let arguments = RcloneService.arguments(port: 1, configFile: URL(fileURLWithPath: "/tmp/r.conf"), stateDirectory: URL(fileURLWithPath: "/tmp"),
                                                passwordCommand: "cmd", timeouts: RcloneTimeouts(connectTimeout: 15, timeout: 45, retries: 2,
                                                                                                 lowLevelRetries: 4, retrySleep: 5))
        #expect(Array(arguments.suffix(12)) == ["--contimeout", "15s", "--timeout", "45s", "--retries", "2", "--low-level-retries", "4",
                                         "--retries-sleep", "5s", "--password-command", "cmd"])
    }

    /// aria2 1.37.0 değerleri `getGlobalOption` ile bildirir.
    @Test(.enabled(if: vendoredEngine(.aria2) != nil))
    func aria2ReportsItsTimeouts() async throws {
        let workspace = try Workspace("timeouts-aria2")
        let service = Aria2Service(stateDirectory: workspace.url("state"))
        let timeouts = Aria2Timeouts(connectTimeout: 12, timeout: 34, maxTries: 9, retryWait: 7)
        _ = try await service.start(executable: try #require(vendoredEngine(.aria2)), downloadDirectory: try workspace.mkdir("downloads"),
                                    settings: Aria2Configuration.Settings(timeouts: timeouts), sandbox: testSandbox(workspace), onExit: { _ in })
        let options = try await #require(await service.client).globalOptions()
        await service.stop()
        #expect(options["connect-timeout"] == "12" && options["timeout"] == "34" && options["max-tries"] == "9" && options["retry-wait"] == "7")
    }

    /// rclone v1.75.2 bayrakları `options/get` `main` ile bildirir (süreler nanosaniye); varsayılan bayraklar rclone'un kendi
    /// varsayılanlarıdır (davranış değişmez).
    @Test(.enabled(if: vendoredEngine(.rclone) != nil))
    func rcloneReportsItsTimeouts() async throws {
        let workspace = try Workspace("timeouts-rclone")
        for (timeouts, expected) in [(RcloneTimeouts.standard, [60, 300, 3, 10, 0]), (RcloneTimeouts(connectTimeout: 15, timeout: 45, retries: 2,
                                                                                                         lowLevelRetries: 4, retrySleep: 5), [15, 45, 2, 4, 5])] {
            let service = RcloneService(stateDirectory: workspace.url("state"))
            _ = try await service.start(executable: try #require(vendoredEngine(.rclone)), configFile: workspace.url("config/rclone.conf"),
                                        sandbox: testSandbox(workspace), network: RcloneNetwork(timeouts: timeouts), onExit: { _ in })
            let main = try await #require(await service.client).call("options/get")["main"]
            await service.stop()
            let second: Int64 = 1_000_000_000
            #expect(main?["ConnectTimeout"]?.int64 == Int64(expected[0]) * second)
            #expect(main?["Timeout"]?.int64 == Int64(expected[1]) * second)
            #expect(main?["Retries"]?.int == expected[2] && main?["LowLevelRetries"]?.int == expected[3])
            #expect(main?["RetriesInterval"]?.int64 == Int64(expected[4]) * second)
        }
    }
}
