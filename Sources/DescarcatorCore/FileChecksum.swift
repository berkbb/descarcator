// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Darwin
import Foundation

/// Biten bir indirmenin özeti (madde 124; Arhivar'ın Özetler… penceresi): beklenen özet verilmeden eklenen indirmeler
/// için dosyanın SHA-256'sı (yapıştırılan değer SHA-512 ise SHA-512'si) hesaplanır, kopyalanır ve yapıştırılan değerle
/// karşılaştırılır. Yalnızca normal dosyalar okunur (sembolik bağlantı izlenmez, klasör okunmaz); okuma ana aktörün
/// dışında, parça parça yapılır ve görev iptal edilince durur.
public enum FileChecksum {
    public enum Failure: Error, Equatable, Sendable {
        /// Dosya yok ya da açılamadı.
        case unreadable
        /// Normal bir dosya değil (klasör, sembolik bağlantı…).
        case notAFile
    }

    /// Bir kerede okunan parça.
    static let chunkSize = 1 << 20

    /// Dosyanın küçük harfli onaltılık özeti. - Throws: `Failure`, `CancellationError`.
    public static func digest(of url: URL, algorithm: ExpectedChecksum.Algorithm = .sha256) throws -> String {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == ELOOP ? Failure.notAFile : Failure.unreadable }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Failure.unreadable }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.notAFile }
        var sha256 = SHA256()
        var sha512 = SHA512()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, chunkSize) }
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.unreadable
            }
            if count == 0 { break }
            buffer.withUnsafeBytes { raw in
                let chunk = UnsafeRawBufferPointer(rebasing: raw[0..<count])
                switch algorithm {
                case .sha256: sha256.update(bufferPointer: chunk)
                case .sha512: sha512.update(bufferPointer: chunk)
                }
            }
        }
        let bytes: [UInt8] = switch algorithm {
        case .sha256: Array(sha256.finalize())
        case .sha512: Array(sha512.finalize())
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Yapıştırılan değerin hesaplanan özetle karşılaştırması.
    public enum Comparison: Equatable, Sendable {
        /// Alan boş.
        case empty
        /// Özet değil, MD5 ya da SHA-1 ya da birden çok satırdan hiçbiri dosyanın adına düşmüyor.
        case invalid(ChecksumInput.Problem)
        case matches(ExpectedChecksum.Algorithm)
        case differs(ExpectedChecksum.Algorithm)
    }

    /// Yapıştırılan metin Bağlantı Ekle'nin özet alanı gibi okunur (`ChecksumInput.parse`: yalnızca özet, "sha256:…",
    /// `sha256sum` ya da BSD satırı, SHA256SUMS dosyasının dosyanın adına düşen satırı).
    /// - Parameters:
    ///   - text: Yapıştırılan metin.
    ///   - fileName: Dosyanın adı.
    ///   - digests: Hesaplanan özetler (tür → onaltılık).
    /// - Returns: Karşılaştırma ve yapıştırılan özet; özet için hesaplanmamış bir tür gerekiyorsa `needs` o türdür.
    public static func compare(_ text: String, fileName: String, digests: [ExpectedChecksum.Algorithm: String])
        -> (comparison: Comparison, needs: ExpectedChecksum.Algorithm?) {
        switch ChecksumInput.parse(text, fileName: fileName) {
        case .empty: return (.empty, nil)
        case .invalid(let problem): return (.invalid(problem), nil)
        case .valid(let expected):
            guard let digest = digests[expected.algorithm] else { return (.empty, expected.algorithm) }
            return (digest == expected.digest ? .matches(expected.algorithm) : .differs(expected.algorithm), nil)
        }
    }
}
