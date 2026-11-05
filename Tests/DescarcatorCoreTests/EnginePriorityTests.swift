// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 119, ölçülerek: motorun başlatıldığı yoldan (`EngineProcess`, `SandboxLaunch` ile gerçek motor profili ve
/// `sandbox-exec`) gerçek bir kısa ömürlü çocuk (`/bin/sleep`) başlatılır ve zamanlama önceliği `proc_pidinfo` ile okunur
/// (yalnızca okuma). Arka plan sınıfı sandbox-exec'ten motora geçer: görevin önceliği 31 yerine 4'tür (2026-11-05'te bu
/// Mac'te ölçülen: normal 31, arka plan 4, kum havuzunda ve dışında aynı). Ayar kapalıyken öncelik değişmez.
@Suite struct EnginePriorityTests {
    /// Görevin zamanlama önceliği (`PROC_PIDTASKINFO`, `pti_priority`).
    static func taskPriority(_ pid: pid_t) -> Int32? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size ? info.pti_priority : nil
    }

    /// İş parçacıklarının temel öncelikleri (`PROC_PIDLISTTHREADS`, `PROC_PIDTHREADINFO`).
    static func threadPriorities(_ pid: pid_t) -> [Int32] {
        var handles = [UInt64](repeating: 0, count: 64)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &handles, Int32(handles.count * MemoryLayout<UInt64>.size))
        guard bytes > 0 else { return [] }
        return handles.prefix(Int(bytes) / MemoryLayout<UInt64>.size).compactMap { handle in
            var info = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTHREADINFO, handle, &info, size) == size ? info.pth_priority : nil
        }
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: EngineSandbox.launcher.path)))
    func backgroundPriorityReachesTheEngineThroughItsSandbox() async throws {
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        var measured: [String: Int32] = [:]
        for (sandboxed, background) in [(true, false), (true, true), (false, true)] {
            let workspace = try Workspace("DescarcatorEnginePriority")
            let state = try workspace.mkdir("state")
            let launch = try sandboxed ? SandboxLaunch.prepare(name: "sleep", executable: sleep, writableFolders: [state],
                                                               temporaryDirectory: workspace.url("tmp"), setup: testSandbox(workspace)) : nil
            let process = EngineProcess(executableURL: sleep, arguments: ["30"], environment: EngineProcess.baseEnvironment(),
                                        workingDirectory: state, sandbox: launch, backgroundPriority: background)
            try process.start()
            // sandbox-exec motoru yerinde çalıştırır: okunan öncelik sleep'indir, sandbox-exec'in değil.
            #expect(await eventually(timeout: 10) { processName(process.pid) == "sleep" })
            #expect(isSandboxed(process.pid) == sandboxed)
            let priority = try #require(Self.taskPriority(process.pid))
            let threads = Self.threadPriorities(process.pid)
            measured["\(sandboxed ? "sandboxed" : "plain") \(background ? "background" : "normal")"] = priority
            #expect(!threads.isEmpty)
            #expect(threads.allSatisfy { background ? $0 == priority : $0 > 4 }, "\(threads)")
            await process.terminate(gracePeriod: 2)
        }
        print("EnginePriorityTests: task priorities \(measured.sorted { $0.key < $1.key })")
        #expect(measured["sandboxed normal"].map { $0 > 4 } == true, "\(measured)")
        #expect(measured["sandboxed background"] == 4, "\(measured)")
        #expect(measured["plain background"] == 4, "\(measured)")
    }
}
