// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Darwin
import Foundation
import Testing
@testable import DescarcatorCore

/// `ChildProcessGuard`'ın çökme işleyicileri gerçek çökmelerle, ayrı bir alt süreçte (exit test) denenir: süreç işleyicileri
/// kurar, kayıtlı bir alt süreç başlatır ve sonra çöker. Beklenen: süreç birkaç saniye içinde beklenen sinyalle biter
/// ve kayıtlı alt süreç SIGTERM alır. Eskiden SIGTRAP'te (`brk`, AppKit'in `_crashOnException:` yolu) işleyici
/// kendini yeniden çağırarak %100 işlemciyle asılı kalıyordu: süreç bitmiyor, çökme raporu yazılmıyordu. Asılı kalan
/// alt süreç bekçi tarafından 97 koduyla bitirilir; test takılmaz, başarısız olur.
@Suite struct CrashHandlerTests {
    enum Crash: String, CaseIterable, Codable, Sendable {
        case abort, trap, badAccess, terminate, appKitLayoutException
    }

    static func expectedStatus(_ crash: Crash) -> ExitTest.Condition {
        switch crash {
        case .abort: .signal(SIGABRT)
        #if arch(arm64)
        // arm64'te `brk` SIGTRAP, x86_64'te `ud2` SIGILL verir.
        case .trap, .appKitLayoutException: .signal(SIGTRAP)
        #else
        case .trap, .appKitLayoutException: .signal(SIGILL)
        #endif
        case .badAccess: .signal(SIGSEGV)
        case .terminate: .signal(SIGTERM)
        }
    }

    @Test(arguments: Crash.allCases)
    func crashEndsTheProcessAndStopsRegisteredChildren(crash: Crash) async throws {
        let workspace = try Workspace("crash-\(crash.rawValue)")
        let marker = workspace.url("sigterm.txt").path
        let ready = workspace.url("ready.txt").path
        let started = Date()
        await #expect(processExitsWith: Self.expectedStatus(crash)) { [crash, marker = marker as String, ready = ready as String] in
            try await CrashProbe.run(crash, marker: marker, ready: ready)
        }
        #expect(Date().timeIntervalSince(started) < 30, "süreç birkaç saniyede bitmeli")
        // Kayıtlı alt süreç SIGTERM'i yakalayıp işaret dosyasına yazar (kabuk tuzağı en geç 0,1 sn sonra çalışır).
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, (try? String(contentsOfFile: marker, encoding: .utf8)) == nil { try? await Task.sleep(for: .milliseconds(50)) }
        #expect((try? String(contentsOfFile: marker, encoding: .utf8))?.contains("TERM") == true, "kayıtlı alt süreç SIGTERM almalı")
        withExtendedLifetime(workspace) {}
    }
}

/// Alt süreçte çalışan çökme denemesi.
enum CrashProbe {
    static func run(_ crash: CrashHandlerTests.Crash, marker: String, ready: String) async throws {
        // İşleyici kendini döngüye sokarsa süreç yine biter (ana iş parçacığı dönerken bu iş parçacığı çalışır).
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { _exit(97) }
        ChildProcessGuard.installCrashHandlers()
        // Kayıtlı alt süreç: SIGTERM gelince işaret dosyasına yazar. Tuzak kurulduktan sonra hazır dosyası yazılır. SIGTERM
        // gelmezse de en geç 30 sn'de kendiliğinden biter (testten sonra süreç kalmaz).
        let script = "trap 'echo TERM > \"$0\"; exit 0' TERM; : > \"$1\"; i=0; while [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done"
        let child = EngineProcess(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, marker, ready],
                                  environment: EngineProcess.baseEnvironment())
        try child.start()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !FileManager.default.fileExists(atPath: ready) { try await Task.sleep(for: .milliseconds(20)) }
        await MainActor.run { crashNow(crash) }
    }

    @MainActor
    static func crashNow(_ crash: CrashHandlerTests.Crash) {
        switch crash {
        case .abort:
            abort()
        case .trap:
            fatalError("CrashProbe")
        case .badAccess:
            UnsafeMutablePointer<Int>(bitPattern: 0x10)!.pointee = 1
        case .terminate:
            kill(getpid(), SIGTERM)
            while true { usleep(10_000) }
        case .appKitLayoutException:
            // Uygulamadaki yol: düzen sırasında atılan Objective-C istisnası AppKit'te `_crashOnException:`'a gider.
            let app = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 100),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = ThrowingLayoutView()
            window.orderFrontRegardless()
            DispatchQueue.main.async {
                window.contentView?.needsLayout = true
                window.layoutIfNeeded()
            }
            app.run()
        }
    }
}

/// Düzen sırasında Objective-C istisnası atan görünüm (AppKit'in düzen istisnası yolunu denemek için).
final class ThrowingLayoutView: NSView {
    override func layout() {
        super.layout()
        NSException(name: .internalInconsistencyException, reason: "CrashProbe layout", userInfo: nil).raise()
    }
}
