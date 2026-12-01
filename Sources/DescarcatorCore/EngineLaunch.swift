// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Motor başlatmanın ortak adımları: boş bir yerel kapı seç, süreci başlat, RPC yanıt verene kadar bekle. Motor kapıyı
/// açamadan kapanırsa (başka bir süreç kapıyı aldıysa) yeni bir kapıyla yeniden dener. Kapıyı başlatılan sürecin kendisi
/// dinlemeden (`LoopbackPort.isListening`) hiçbir RPC isteği gönderilmez.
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
    ///   - timeout: RPC'nin yanıt vermesi için beklenen en uzun süre (testler kısaltır).
    ///   - pickPort: Boş yerel kapıyı seçer (testler başka bir sürecin dinlediği kapıyı verir).
    static func start<Client: Sendable>(
        makeProcess: @Sendable (UInt16) throws -> EngineProcess,
        makeClient: @Sendable (UInt16) -> Client,
        isReady: @Sendable (Client) async -> Bool,
        timeout: TimeInterval = readinessTimeout,
        pickPort: () -> UInt16? = LoopbackPort.free
    ) async throws -> Started<Client> {
        var lastDiagnostic = ""
        for _ in 0..<attempts {
            guard let port = pickPort() else { continue }
            let process = try makeProcess(port)
            try process.start()
            let client = makeClient(port)
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                // İstek (ve onunla RPC parolası) yalnızca başlatılan sürecin kendisi kapıyı dinliyorsa gönderilir: kapıyı
                // araya giren başka bir süreç aldıysa ona hiç sorulmaz, motor hazır sayılmaz.
                if process.isRunning, LoopbackPort.isListening(port, pid: process.pid), await isReady(client) {
                    return Started(process: process, port: port, client: client)
                }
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
