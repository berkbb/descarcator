// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

/// GitHub Releases'teki bir Descarcator sürümü (Verificator'dan uyarlandı).
public struct AppRelease: Sendable, Equatable {
    public let version: String
    public let pageURL: URL
    public let downloadURL: URL?
    /// Sürüme bağlı Ed25519 imzası (`<ad>.dmg.relsig`). Eski tür `<ad>.dmg.sig` yalnızca kurulu eski sürümler içindir ve
    /// burada yer almaz.
    public let signatureURL: URL?
    public let checksumsURL: URL?

    public init(
        version: String,
        pageURL: URL,
        downloadURL: URL?,
        signatureURL: URL? = nil,
        checksumsURL: URL? = nil
    ) {
        self.version = version
        self.pageURL = pageURL
        self.downloadURL = downloadURL
        self.signatureURL = signatureURL
        self.checksumsURL = checksumsURL
    }
}

public struct VerifiedUpdateResult: Sendable, Equatable {
    public let fileURL: URL
    public let sha256: String
    public let signatureVerified: Bool
    public let checksumVerified: Bool

    public init(fileURL: URL, sha256: String, signatureVerified: Bool, checksumVerified: Bool) {
        self.fileURL = fileURL
        self.sha256 = sha256
        self.signatureVerified = signatureVerified
        self.checksumVerified = checksumVerified
    }

    /// Başarı metni yalnızca gerçekten doğrulanan denetimleri anar (SHA-256 tablosu yoksa yalnızca Ed25519).
    public var successMessageKey: LKey {
        checksumVerified ? .appUpdateVerifiedSuccess : .appUpdateVerifiedSignatureOnly
    }
}

/// Descarcator güncellemesini GitHub Releases üzerinden denetler ve indirilen sürümü Ed25519 (zorunlu) ve SHA-256 ile
/// doğrular. Yalnızca `https://github.com/<depo>/releases/` altındaki adresler kabul edilir. Uygulama günlüğünün kuralı
/// (redline 5): özet adres, yol ya da dosya adı içermez; bunlar ayrıntıya gider.
public enum AppUpdateChecker {
    public enum CheckError: Error, Equatable, Sendable {
        case noReleases
        case badResponse(Int)
        case invalidData
    }

    public enum VerifiedDownloadError: Error, Equatable, Sendable, LocalizedError {
        case noDownloadURL
        case downloadFailed(Int)
        case missingPublicKey
        case missingVerificationMetadata
        case missingSignature
        case checksumMismatch(expected: String, actual: String)
        case signatureInvalid
        case unsafeFileName
        case invalidVersion

        public var errorDescription: String? {
            switch self {
            case .noDownloadURL:
                return "No verified download asset URL found."
            case .downloadFailed(let status):
                return "HTTP \(status)"
            case .missingPublicKey:
                return "Embedded Ed25519 public key (DescarcatorUpdatePublicEDKey) is missing."
            case .missingVerificationMetadata:
                return "Release does not include .sig or SHA256SUMS verification metadata."
            case .missingSignature:
                return "Release does not include a version-bound Ed25519 .relsig signature; the update was refused."
            case .checksumMismatch(let expected, let actual):
                return "SHA-256 mismatch (expected \(expected.prefix(12))..., got \(actual.prefix(12))...)."
            case .signatureInvalid:
                return "Ed25519 signature verification failed."
            case .unsafeFileName:
                return "The release archive has an unsafe file name; the update was refused."
            case .invalidVersion:
                return "The release version is not a plain version number; the update was refused."
            }
        }
    }

    public static func latestReleaseURL(repository: String) -> URL? {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
    }

    public static func parse(_ data: Data, repository: String) throws -> AppRelease {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CheckError.invalidData
        }
        if let msg = object["message"] as? String, msg.localizedCaseInsensitiveContains("not found") {
            throw CheckError.noReleases
        }
        guard let tag = object["tag_name"] as? String,
              let page = (object["html_url"] as? String).flatMap(URL.init(string:)),
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true else {
            throw CheckError.invalidData
        }
        // Etiket imzalanan iletiye, günlüğe ve uyarıya gider: yalnızca kısa bir sürüm numarası kabul edilir.
        guard isVersionText(normalizedVersion(tag)) else { throw CheckError.invalidData }
        guard isReleaseURL(page, repository: repository, download: false) else {
            AppLog.shared.warning(.update, "Ignored a release page outside the GitHub releases of the app", detail: page.absoluteString)
            throw CheckError.invalidData
        }
        let assets = (object["assets"] as? [[String: Any]]) ?? []
        func asset(matching predicate: (String) -> Bool) -> URL? {
            guard let url = assets.first(where: {
                guard let name = ($0["name"] as? String)?.lowercased() else { return false }
                return predicate(name)
            })
            .flatMap({ $0["browser_download_url"] as? String })
            .flatMap(URL.init(string:)) else { return nil }
            guard isReleaseURL(url, repository: repository, download: true) else {
                AppLog.shared.warning(.update, "Ignored a download address outside the GitHub releases of the app", detail: url.absoluteString)
                return nil
            }
            return url
        }

        let dmgURL = asset { $0.hasSuffix(".dmg") }
        let zipURL = asset { $0.hasSuffix(".zip") }
        // Yalnızca sürüme bağlı imza (.dmg.relsig) aranır: eski tür .dmg.sig disk kalıbının yalnızca baytlarını kapsar ve
        // eski bir sürümün yeni sürüm diye sunulmasını engellemez; onu taşıyan sürüm imzasız sayılır.
        let sigURL = asset { $0.hasSuffix(".dmg.relsig") }
        let checksumURL = asset { $0 == "sha256sums.txt" || $0 == "sha256sums" }

        return AppRelease(
            version: normalizedVersion(tag),
            pageURL: page,
            downloadURL: dmgURL ?? zipURL,
            signatureURL: sigURL,
            checksumsURL: checksumURL
        )
    }

    public static func isReleaseURL(_ url: URL, repository: String, download: Bool) -> Bool {
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        let prefix = "/" + repository.lowercased() + (download ? "/releases/download/" : "/releases/")
        return url.standardized.path.lowercased().hasPrefix(prefix)
    }

    public static func normalizedVersion(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    /// Kısa bir sürüm numarası mı: "1.2.3", "1.2.3-beta1"; en çok 40 karakter, bir rakamla başlar, yalnızca ASCII harf, rakam,
    /// nokta, tire, artı (Redactor'daki denetim).
    static func isVersionText(_ text: String) -> Bool {
        guard (1...40).contains(text.count), text.first?.isASCII == true, text.first?.isNumber == true else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "+") }
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ value: String) -> [Int] {
            normalizedVersion(value).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let lhs = parts(candidate), rhs = parts(current)
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    public static func latest(repository: String, session: URLSession = .shared) async throws -> AppRelease {
        guard let url = latestReleaseURL(repository: repository) else { throw CheckError.invalidData }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw CheckError.noReleases }
        guard (200..<300).contains(status) else { throw CheckError.badResponse(status) }
        return try parse(data, repository: repository)
    }

    /// Sürüm arşivini geçici bir dosyaya indirir; Ed25519 `.relsig` imzasını (zorunlu) ve varsa SHA-256 özetini doğruladıktan
    /// sonra hedef klasöre taşır. İmza dosyanın özetini VE sürüm numarasını kapsar (`UpdateSignature.message`): eski bir
    /// sürümün imzalı disk kalıbı yeni sürüm diye kabul edilmez. Dosyayı uygulama kendisi indirdiği için karantina
    /// özniteliği taşımaz; bütünlük denetimi yalnızca bu doğrulamadır. Uygulama kendini kurmaz: doğrulanan disk kalıbını
    /// kullanıcı açar.
    public static func downloadAndVerify(
        release: AppRelease,
        destinationDirectory: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory,
        publicKeyOverride: String? = nil,
        session: URLSession = .shared
    ) async throws -> VerifiedUpdateResult {
        guard let downloadURL = release.downloadURL else {
            throw VerifiedDownloadError.noDownloadURL
        }
        guard release.signatureURL != nil || release.checksumsURL != nil else {
            throw VerifiedDownloadError.missingVerificationMetadata
        }
        // SHA256SUMS aynı sürüm kanalından gelir ve tek başına bir şey kanıtlamaz; Ed25519 imzası olmayan sürüm reddedilir.
        guard release.signatureURL != nil else {
            throw VerifiedDownloadError.missingSignature
        }
        // Açık anahtarı olmayan yapı hiçbir şeyi doğrulayamaz: indirmeden önce reddedilir.
        guard let publicKey = publicKeyOverride ?? UpdateSignature.bundledPublicKey, !publicKey.isEmpty else {
            throw VerifiedDownloadError.missingPublicKey
        }
        // Dosya adı adresin son bileşenidir ve yanıttan gelir: "..", "." ya da "/" (%2F) içeren bir ad geçici klasörün ya da
        // hedef klasörün dışını gösterebilirdi (Copiator'daki denetim).
        let fileName = downloadURL.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw VerifiedDownloadError.unsafeFileName
        }
        // Sürüm numarası imzalanan iletinin parçasıdır: düz bir sürüm numarası olmayan metin indirmeden önce reddedilir.
        guard isVersionText(release.version) else {
            throw VerifiedDownloadError.invalidVersion
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("DescarcatorUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let (archiveTempURL, archiveResponse) = try await session.download(from: downloadURL)
        let archiveStatus = (archiveResponse as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(archiveStatus) else {
            try? fm.removeItem(at: archiveTempURL)
            throw VerifiedDownloadError.downloadFailed(archiveStatus)
        }

        let stagedFileURL = stagingDir.appendingPathComponent(fileName)
        if fm.fileExists(atPath: stagedFileURL.path) {
            try fm.removeItem(at: stagedFileURL)
        }
        try fm.moveItem(at: archiveTempURL, to: stagedFileURL)

        let actualSHA = try UpdateChecksums.sha256(of: stagedFileURL)
        var checksumVerified = false
        var signatureVerified = false

        if let checksumsURL = release.checksumsURL {
            let (sumData, sumResponse) = try await session.data(from: checksumsURL)
            let sumStatus = (sumResponse as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(sumStatus) else {
                throw VerifiedDownloadError.downloadFailed(sumStatus)
            }
            let table = UpdateChecksums.parse(String(decoding: sumData, as: UTF8.self))
            guard let expectedSHA = table[fileName] ?? table["./\(fileName)"] else {
                throw VerifiedDownloadError.checksumMismatch(expected: "missing", actual: actualSHA)
            }
            guard expectedSHA.caseInsensitiveCompare(actualSHA) == .orderedSame else {
                throw VerifiedDownloadError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
            }
            checksumVerified = true
        }

        if let signatureURL = release.signatureURL {
            let (sigData, sigResponse) = try await session.data(from: signatureURL)
            let sigStatus = (sigResponse as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(sigStatus) else {
                throw VerifiedDownloadError.downloadFailed(sigStatus)
            }
            let sigText = String(decoding: sigData, as: UTF8.self)
            let isValid = UpdateSignature.isValid(version: release.version, sha256: actualSHA, signatureBase64: sigText, publicKeyBase64: publicKey)
            guard isValid else {
                throw VerifiedDownloadError.signatureInvalid
            }
            signatureVerified = true
        }

        guard signatureVerified else {
            throw VerifiedDownloadError.missingSignature
        }

        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        // Hedefteki aynı adlı dosyanın üzerine yazılmaz (redline 7): Finder'daki gibi boş bir ad alınır ("… 2.dmg").
        let finalURL = UniqueName.available(for: fileName, in: destinationDirectory)
        try fm.moveItem(at: stagedFileURL, to: finalURL)

        AppLog.shared.info(.update, "Verified update downloaded to the Downloads folder",
                           detail: "SHA-256: \(actualSHA), Ed25519: \(signatureVerified), SHA256SUMS: \(checksumVerified)")
        return VerifiedUpdateResult(
            fileURL: finalURL,
            sha256: actualSHA,
            signatureVerified: signatureVerified,
            checksumVerified: checksumVerified
        )
    }
}

// MARK: - Ed25519 Update Signatures

public enum UpdateSignature {
    public static let publicKeyInfoKey = "DescarcatorUpdatePublicEDKey"

    public static var bundledPublicKey: String? {
        Bundle.main.object(forInfoDictionaryKey: publicKeyInfoKey) as? String
    }

    /// Sürüm imzasının kapsadığı ileti: sabit bir önek, sürüm numarası ve disk kalıbının SHA-256 özeti.
    /// `Scripts/update_signing.swift` (`sign-release`) aynı iletiyi imzalar; biri değişirse öbürü de değişmelidir.
    public static let messagePrefix = "descarcator-update-v1"

    public static func message(version: String, sha256: String) -> Data {
        Data("\(messagePrefix)\n\(version)\n\(sha256.lowercased())\n".utf8)
    }

    /// İmza, bu sürüm numarası ve bu özet için geçerli mi.
    public static func isValid(version: String, sha256: String, signatureBase64: String, publicKeyBase64: String) -> Bool {
        guard
            let signature = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
            let publicKeyData = Data(base64Encoded: publicKeyBase64),
            let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
        else {
            return false
        }
        return publicKey.isValidSignature(signature, for: message(version: version, sha256: sha256))
    }
}

// MARK: - SHA-256 Checksums

public enum UpdateChecksums {
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let digest = parts[0].lowercased()
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { continue }
            var fileName = parts[1].trimmingCharacters(in: .whitespaces)
            if fileName.hasPrefix("*") {
                fileName.removeFirst()
            }
            result[fileName] = digest
        }
        return result
    }

    public static func sha256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
