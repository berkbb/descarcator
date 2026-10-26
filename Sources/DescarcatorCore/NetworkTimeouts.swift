// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// aria2'nin zaman aşımları ve yeniden denemeleri (madde 49). Varsayılanlar önceki sürümlerin sabit değerleridir.
/// Yalnızca yapılandırma dosyasıyla verilir: `changeGlobalOption` ile değişen bu seçenekler her yeni indirmenin kopyasına
/// ve aria2.session'a yazılır (1.37.0'da denendi), sonraki değişiklikler o indirmelere hiç ulaşmazdı. Değişince aria2
/// boşalınca yeniden başlatılır.
public struct Aria2Timeouts: Equatable, Sendable {
    /// Saniye (`connect-timeout`, `timeout`, `retry-wait`); `max-tries` 0 sınırsızdır.
    public var connectTimeout: Int
    public var timeout: Int
    public var maxTries: Int
    public var retryWait: Int

    public static let connectTimeoutRange = 1...600
    public static let timeoutRange = 1...600
    public static let maxTriesRange = 0...100
    public static let retryWaitRange = 0...600
    public static let standard = Aria2Timeouts()

    public init(connectTimeout: Int = 30, timeout: Int = 60, maxTries: Int = 5, retryWait: Int = 3) {
        self.connectTimeout = connectTimeout
        self.timeout = timeout
        self.maxTries = maxTries
        self.retryWait = retryWait
    }

    public var clamped: Aria2Timeouts {
        Aria2Timeouts(connectTimeout: clamp(connectTimeout, Self.connectTimeoutRange), timeout: clamp(timeout, Self.timeoutRange),
                      maxTries: clamp(maxTries, Self.maxTriesRange), retryWait: clamp(retryWait, Self.retryWaitRange))
    }

    /// Yapılandırma dosyasının satırları.
    public var options: [(String, String)] {
        let value = clamped
        return [("max-tries", String(value.maxTries)), ("retry-wait", String(value.retryWait)),
                ("connect-timeout", String(value.connectTimeout)), ("timeout", String(value.timeout))]
    }
}

/// rclone rcd'nin zaman aşımları ve yeniden denemeleri (madde 49; v1.75.2'de doğrulandı). Başlatma bayrakları olarak
/// verilir (`--contimeout`, `--timeout`, `--retries`, `--low-level-retries`, `--retries-sleep`; gizli değil). rc
/// `options/set` ile değiştirmek yetmez: rclone ortak HTTP taşıyıcısını (bağlantı ve yanıt zaman aşımları) süreç başına
/// bir kez kurar. `--retries` ve `--retries-sleep` yalnızca komut satırının işlem döngüsünde ve iki yönlü eşitlemenin
/// (`--resilient`) kuyruğunda kullanılır; rc işleri (kopyalama, listeleme) her isteği `--low-level-retries` kadar yineler.
/// Değişince rcd boşalınca yeniden başlatılır.
public struct RcloneTimeouts: Equatable, Sendable {
    /// Saniye.
    public var connectTimeout: Int
    public var timeout: Int
    public var retries: Int
    public var lowLevelRetries: Int
    public var retrySleep: Int

    public static let connectTimeoutRange = 1...600
    public static let timeoutRange = 1...3_600
    public static let retriesRange = 1...100
    public static let lowLevelRetriesRange = 1...100
    public static let retrySleepRange = 0...600
    public static let standard = RcloneTimeouts()

    /// rclone'un kendi varsayılanları (1m, 5m, 3, 10, 0).
    public init(connectTimeout: Int = 60, timeout: Int = 300, retries: Int = 3, lowLevelRetries: Int = 10, retrySleep: Int = 0) {
        self.connectTimeout = connectTimeout
        self.timeout = timeout
        self.retries = retries
        self.lowLevelRetries = lowLevelRetries
        self.retrySleep = retrySleep
    }

    public var clamped: RcloneTimeouts {
        RcloneTimeouts(connectTimeout: clamp(connectTimeout, Self.connectTimeoutRange), timeout: clamp(timeout, Self.timeoutRange),
                       retries: clamp(retries, Self.retriesRange), lowLevelRetries: clamp(lowLevelRetries, Self.lowLevelRetriesRange),
                       retrySleep: clamp(retrySleep, Self.retrySleepRange))
    }

    public var arguments: [String] {
        let value = clamped
        return ["--contimeout", "\(value.connectTimeout)s", "--timeout", "\(value.timeout)s", "--retries", String(value.retries),
                "--low-level-retries", String(value.lowLevelRetries), "--retries-sleep", "\(value.retrySleep)s"]
    }
}

private func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }
