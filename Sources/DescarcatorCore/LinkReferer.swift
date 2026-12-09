// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Kaynak sayfa (madde 518): bazı sunucular dosyayı yalnızca kendi sayfalarından gelen isteklere verir (`Referer`
/// başlığı). Kullanıcı Bağlantı Ekle penceresinde yazar; aria2'ye indirmenin `referer` seçeneği olarak RPC ile gider
/// (komut satırına hiç yazılmaz), aria2'nin oturum dosyasında ve aktarımın kaydında bağlantının kendisi gibi saklanır.
/// Yalnızca kullanıcı adı ve parola taşımayan http ve https adresleri kabul edilir; aria2'nin özel `*` değeri kabul edilmez.
/// Adresin parçası (`#…`) gönderilmez: tarayıcılar da göndermez, adres çubuğundan kopyalanan bir adreste oturum anahtarı
/// taşıyabilir ve aria2 başlığı yönlendirildiği her sunucuya yazıldığı gibi yollar.
public enum LinkReferer {
    public static let maxLength = 2_048

    public enum Outcome: Equatable, Sendable {
        case empty
        case valid(String)
        case invalid

        public var referer: String? { if case .valid(let value) = self { value } else { nil } }
        public var blocksAdding: Bool { self == .invalid }
    }

    public static func evaluate(_ text: String) -> Outcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        return validated(trimmed).map(Outcome.valid) ?? .invalid
    }

    public static func validated(_ text: String) -> String? {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "#" })
        guard !trimmed.isEmpty, trimmed.count <= maxLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        return trimmed
    }
}
