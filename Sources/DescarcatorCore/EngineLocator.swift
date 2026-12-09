// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Bulunan bir motor.
public struct EngineInfo: Equatable, Sendable {
    public let kind: EngineKind
    public let url: URL
    /// "1.37.0", "4.1.4", "v1.75.2".
    public let version: String
    /// Paketin içindeki motor mu (yoksa Ayarlar'da seçilen bir dosya mı).
    public let isBundled: Bool

    public init(kind: EngineKind, url: URL, version: String, isBundled: Bool) {
        self.kind = kind
        self.url = url
        self.version = version
        self.isBundled = isBundled
    }
}

/// Motorları bulur ve sürümlerini okur. Varsayılan olarak uygulama paketindeki (Contents/MacOS) motorlar kullanılır;
/// Ayarlar'da her motor için başka bir çalıştırılabilir dosya seçilebilir.
public enum EngineLocator {
    /// Geliştirme ve testlerde motor klasörü (ör. Vendor altındaki derlenmiş motorlar). Uygulama paketinde kullanılmaz.
    public static let developmentDirectoryVariable = "DESCARCATOR_ENGINE_DIR"

    /// Paketteki motorun yolu.
    public static func bundledURL(for kind: EngineKind, bundle: Bundle = .main) -> URL? {
        let candidates = [
            bundle.bundleURL.appendingPathComponent("Contents/MacOS/\(kind.executableName)"),
            bundle.executableURL?.deletingLastPathComponent().appendingPathComponent(kind.executableName),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Geliştirme klasöründeki motor: `<klasör>/<motor>/<çalıştırılabilir>` ya da `<klasör>/<çalıştırılabilir>`.
    public static func developmentURL(for kind: EngineKind, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let directory = environment[developmentDirectoryVariable], !directory.isEmpty else { return nil }
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        let candidates = [
            base.appendingPathComponent(kind.rawValue).appendingPathComponent(kind.executableName),
            base.appendingPathComponent(kind.executableName),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Kullanılacak motor: seçilmiş özel yol, yoksa paketteki, yoksa geliştirme klasöründeki.
    public static func locate(_ kind: EngineKind, customPath: String?, bundle: Bundle = .main) -> (url: URL, isBundled: Bool)? {
        if let customPath, !customPath.isEmpty {
            let url = URL(fileURLWithPath: customPath)
            return FileManager.default.isExecutableFile(atPath: url.path) ? (url, false) : nil
        }
        if let url = bundledURL(for: kind, bundle: bundle) { return (url, true) }
        if let url = developmentURL(for: kind) { return (url, false) }
        return nil
    }

    /// Motoru bulur ve sürümünü okur (en çok 10 sn).
    /// - Parameter sandbox: Madde 520 (b): verilirse sürüm okuması da kum havuzunda yapılır (ağ ve yazma yok, kişisel
    ///   veriler okunmaz, yalnızca motor çalışır); motorun kum havuzu kapalıysa nil. Kum havuzu çalıştırılamazsa sessizce
    ///   kum havuzsuz denenmez: `EngineError.sandboxUnavailable` / `sandboxFailed`.
    public static func probe(_ kind: EngineKind, customPath: String?, bundle: Bundle = .main,
                             sandbox: (home: URL, launcher: URL)? = nil) async throws -> EngineInfo {
        guard let located = locate(kind, customPath: customPath, bundle: bundle) else { throw EngineError.notFound(kind) }
        let arguments = kind == .rclone ? ["version"] : ["--version"]
        let output = try await OneShot.run(located.url, arguments: arguments, timeout: 10,
                                           sandbox: sandbox.map { EngineSandbox.oneShot(executable: located.url, home: $0.home) },
                                           launcher: sandbox?.launcher ?? EngineSandbox.launcher)
        guard let version = parseVersion(kind, output: output.text) else {
            throw EngineError.launchFailed(OneShot.lastLines(output.text))
        }
        return EngineInfo(kind: kind, url: located.url, version: version, isBundled: located.isBundled)
    }

    /// Sürüm satırını ayrıştırır: "aria2 version 1.37.0", "transmission-daemon 4.1.4 (…)", "rclone v1.75.2".
    public static func parseVersion(_ kind: EngineKind, output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ").map(String.init)
            switch kind {
            case .aria2:
                if words.count >= 3, words[0] == "aria2", words[1] == "version" { return words[2] }
            case .transmission:
                if words.count >= 2, words[0] == "transmission-daemon", words[1].first?.isNumber == true { return words[1] }
            case .rclone:
                if words.count >= 2, words[0] == "rclone", words[1].hasPrefix("v") { return words[1] }
            }
        }
        return nil
    }
}

/// Kısa süreli bir yardımcı süreç (sürüm okuma, `security`, `rclone config encryption`). Çıktı sınırlıdır; süre dolarsa
/// süreç durdurulur.
public enum OneShot {
    public struct Output: Sendable {
        public let exitCode: Int32
        public let text: String
    }

    public static let maxOutputBytes = 1 << 20

    /// - Parameters:
    ///   - input: Standart girdiye yazılıp kapatılır (gizli bilgiler komut satırına değil buraya konur).
    ///   - sandbox: Madde 520 (b): verilirse program `sandbox-exec -p <profil>` altında çalışır (profil yalnızca yollar
    ///     içerir). Başlatıcı yoksa `EngineError.sandboxUnavailable`, profil uygulanamazsa `sandboxFailed` (sandbox-exec'in
    ///     kendi çıkış kodları 65 ve 71); kum havuzu olmadan yeniden denenmez.
    public static func run(_ executable: URL, arguments: [String], timeout: TimeInterval,
                           environment: [String: String] = EngineProcess.baseEnvironment(), input: Data? = nil,
                           sandbox: EngineSandbox? = nil, launcher: URL = EngineSandbox.launcher) async throws -> Output {
        guard let sandbox else {
            return try await launch(executable, arguments: arguments, timeout: timeout, environment: environment, input: input,
                                    name: executable.lastPathComponent)
        }
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else { throw EngineError.sandboxUnavailable }
        let output = try await launch(launcher, arguments: ["-p", sandbox.profileText, executable.path] + arguments, timeout: timeout,
                                      environment: environment, input: input, name: executable.lastPathComponent)
        let failure = output.text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("sandbox-exec:") }.joined(separator: "\n")
        if output.exitCode == 65 || output.exitCode == 71, !failure.isEmpty { throw EngineError.sandboxFailed(failure) }
        return output
    }

    private static func launch(_ executable: URL, arguments: [String], timeout: TimeInterval, environment: [String: String],
                               input: Data?, name: String) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let inputPipe = input.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let collected = Collected()
        let reader = Thread {
            let handle = pipe.fileHandleForReading
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                collected.append(data)
            }
            collected.finish()
        }
        do {
            try process.run()
        } catch {
            throw EngineError.launchFailed(error.localizedDescription)
        }
        ChildProcessGuard.register(process.processIdentifier, name: name)
        defer { ChildProcessGuard.unregister(process.processIdentifier) }
        reader.start()
        if let inputPipe, let input {
            // Girdi küçüktür (tek komut satırı); boru arabelleğine sığar ve yazma beklemez.
            let handle = inputPipe.fileHandleForWriting
            try? handle.write(contentsOf: input)
            try? handle.close()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                try? await Task.sleep(for: .milliseconds(300))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                throw EngineError.notResponding(lastLines(collected.text))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        await collected.waitUntilFinished(timeout: 2)
        return Output(exitCode: process.terminationStatus, text: collected.text)
    }

    static func lastLines(_ text: String, limit: Int = 3) -> String {
        text.split(whereSeparator: \.isNewline).suffix(limit).joined(separator: "\n")
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var done = false

        func append(_ chunk: Data) {
            lock.withLock {
                guard data.count < OneShot.maxOutputBytes else { return }
                data.append(chunk.prefix(OneShot.maxOutputBytes - data.count))
            }
        }

        func finish() { lock.withLock { done = true } }

        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }

        func waitUntilFinished(timeout: TimeInterval) async {
            let deadline = Date().addingTimeInterval(timeout)
            while !lock.withLock({ done }), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }
}
