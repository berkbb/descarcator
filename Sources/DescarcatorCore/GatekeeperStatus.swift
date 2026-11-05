// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Gatekeeper değerlendirmelerinin durumu (madde 446). Karantina işareti ancak Gatekeeper açıkken denetime yol açar; kapalıysa
/// uygulama yalnızca bilgi verir. Yalnızca `/usr/sbin/spctl --status` okunur (yönetici yetkisi ya da başka alt komut yok).
/// Okunamayan, zaman aşımına uğrayan ya da tanınmayan yanıt "bilinmiyor"dur, hiçbir zaman "kapalı" değildir.
public enum GatekeeperStatus: String, Sendable, Equatable, CaseIterable {
    case enabled, disabled, unknown

    public static let spctl = URL(fileURLWithPath: "/usr/sbin/spctl")
    /// spctl'in yanıt süresi sınırı (Curatare'deki gibi kısa).
    public static let timeout: TimeInterval = 3

    /// spctl'in çıktısı: tam olarak "assessments enabled" ya da "assessments disabled" satırı (büyük küçük harf ve
    /// boşluklar önemsiz). İkisi birden, hiçbiri ya da boş çıktı bilinmiyordur. Çıkış kodu kullanılmaz (kapalıyken 1'dir).
    public static func parse(_ output: String) -> GatekeeperStatus {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let enabled = lines.contains("assessments enabled")
        let disabled = lines.contains("assessments disabled")
        switch (enabled, disabled) {
        case (true, false): return .enabled
        case (false, true): return .disabled
        default: return .unknown
        }
    }

    /// `spctl --status`'u ana aktörün dışında, sınırlı yardımcı süreçle (`OneShot`) okur; hata ya da zaman aşımı bilinmiyordur.
    /// - Parameter executable: Testler sahte bir yürütülebilir verir; bağımsız değişken her zaman yalnızca `--status`'tur.
    @concurrent
    public static func read(executable: URL = spctl, timeout: TimeInterval = timeout) async -> GatekeeperStatus {
        guard let output = try? await OneShot.run(executable, arguments: ["--status"], timeout: timeout) else { return .unknown }
        return parse(output.text)
    }
}
