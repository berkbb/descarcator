// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Motor başlatmanın ortak adımları: boş bir yerel kapı seç, süreci başlat, RPC yanıt verene kadar bekle. Motor kapıyı
/// açamadan kapanırsa (başka bir süreç kapıyı aldıysa) yeni bir kapıyla yeniden dener.
enum EngineLaunch {
    /// RPC'nin yanıt vermesi için beklenen en uzun süre.
    static let readinessTimeout: TimeInterval = 20
    static let attempts = 3

    struct Started<Client: Sendable>: Sendable {
        let process: EngineProcess
        let port: UInt16
        let client: Client
    }

    /// - Parameters:
    ///   - makeProcess: Seçilen kapı için süreci hazırlar (yapılandırma dosyalarını yazar).
    ///   - makeClient: Seçilen kapı için RPC istemcisi.
    ///   - isReady: İstemci yanıt veriyor mu (ör. sürüm sorgusu).
    static func start<Client: Sendable>(
        makeProcess: @Sendable (UInt16) throws -> EngineProcess,
        makeClient: @Sendable (UInt16) -> Client,
        isReady: @Sendable (Client) async -> Bool
    ) async throws -> Started<Client> {
        var lastDiagnostic = ""
        for _ in 0..<attempts {
            guard let port = LoopbackPort.free() else { continue }
            let process = try makeProcess(port)
            try process.start()
            let client = makeClient(port)
            let deadline = Date().addingTimeInterval(readinessTimeout)
            while Date() < deadline {
                if await isReady(client) { return Started(process: process, port: port, client: client) }
                guard process.isRunning else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            lastDiagnostic = process.diagnostic()
            await process.terminate(gracePeriod: 2)
            // Kum havuzu uygulanamadıysa yeni bir kapı denemek işe yaramaz.
            if let failure = process.sandboxFailure { throw EngineError.sandboxFailed(failure) }
            try Task.checkCancellation()
        }
        throw EngineError.notResponding(lastDiagnostic)
    }
}
