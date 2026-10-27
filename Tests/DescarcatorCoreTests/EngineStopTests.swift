// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import DescarcatorCore

/// Motor durdurma sinyalleri (reflexion 83): SIGTERM'den sonra süre dolarsa ikinci bir SIGTERM (transmission-daemon izleyici
/// duyurularını beklemeyi bırakıp çıkar), en son SIGKILL; süreç her durumda biter ve `ChildProcessGuard`'dan düşer.
@Suite struct EngineStopTests {
    private func shell(_ script: String) throws -> EngineProcess {
        let process = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: EngineProcess.baseEnvironment())
        try process.start()
        return process
    }

    /// İlk SIGTERM'i yakalayıp sürer (yanıt vermeyen izleyiciyi bekleyen daemon gibi), ikincisinde çıkar.
    @Test func aSecondSignalEndsAProcessThatWaitsAfterTheFirst() async throws {
        let process = try shell("trap 'trap - TERM; echo first' TERM; echo ready; while :; do sleep 0.05; done")
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        await process.terminate(gracePeriod: 5, repeatAfter: 0.5)
        let elapsed = AppLog.milliseconds(since: start)
        #expect(!process.isRunning)
        #expect(elapsed >= 450 && elapsed < 2_500, "\(elapsed) ms")
        #expect(!ChildProcessGuard.registeredPIDs.contains(process.pid))
    }

    /// SIGTERM'i hiç dinlemeyen süreç süre dolunca SIGKILL ile biter.
    @Test func aProcessIgnoringTermIsKilledAfterTheGracePeriod() async throws {
        let process = try shell("trap '' TERM; while :; do sleep 0.05; done")
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        await process.terminate(gracePeriod: 0.5, repeatAfter: 0.3)
        let elapsed = AppLog.milliseconds(since: start)
        #expect(!process.isRunning)
        #expect(elapsed >= 750 && elapsed < 3_000, "\(elapsed) ms")
    }

    /// İlk SIGTERM'de çıkan süreç beklenmez.
    @Test func aProcessThatExitsOnTermIsNotWaitedFor() async throws {
        let process = try shell("while :; do sleep 0.05; done")
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        await process.terminate(gracePeriod: 5, repeatAfter: 8)
        #expect(!process.isRunning)
        #expect(AppLog.milliseconds(since: start) < 1_000)
    }

    @Test func stopWaitsAreTheMeasuredOnes() {
        #expect(Aria2Service.stopGracePeriod == 5)
        #expect(RcloneService.stopGracePeriod == 5)
        #expect(TransmissionService.announceWait == 8 && TransmissionService.stopGracePeriod == 5)
    }
}
