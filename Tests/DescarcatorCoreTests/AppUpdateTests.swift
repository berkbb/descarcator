// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import DescarcatorCore

/// Ağa çıkmayan sahte taşıyıcı: her istek kayda geçer ve testin verdiği yanıtı alır.
private final class MockUpdateURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (Int, Data)
    private static let state = Mutex<(handler: Handler?, requests: [URL])>((nil, []))

    static func install(_ handler: @escaping Handler) {
        state.withLock { $0 = (handler, []) }
    }
    static var requests: [URL] { state.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let handler = Self.state.withLock({ state -> Handler? in
            if let url = request.url { state.requests.append(url) }
            return state.handler
        }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (status, data) = handler(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Uygulama güncellemesi (Verificator'dan uyarlandı): sürüm yanıtının okunması, sürüm karşılaştırması, adres kısıtı ve
/// indirmenin doğrulanması (Ed25519 imzası zorunlu, SHA256SUMS ek denetim). Hiçbir test ağa çıkmaz.
@Suite(.serialized) struct AppUpdateTests {
    static let repo = "berkbb/descarcator-mac-universal"
    static let base = "https://github.com/\(repo)/releases/download/v9.9.0"
    let dmgURL = URL(string: "\(base)/Descarcator-9.9.0.dmg")!
    /// Sürüme bağlı imza (`.dmg.relsig`): uygulamanın istediği tek imza.
    let sigURL = URL(string: "\(base)/Descarcator-9.9.0.dmg.relsig")!
    /// Eski tür imza (yalnızca disk kalıbının baytları): kurulu eski sürümler içindir, artık yeterli sayılmaz.
    let legacySigURL = URL(string: "\(base)/Descarcator-9.9.0.dmg.sig")!
    let sumURL = URL(string: "\(base)/SHA256SUMS.txt")!
    let privateKey = Curve25519.Signing.PrivateKey()
    let payload = Data("descarcator-verified-dmg-payload".utf8)
    var publicKey: String { privateKey.publicKey.rawRepresentation.base64EncodedString() }
    var payloadSHA: String { SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined() }

    /// Sürüme bağlı imza: "descarcator-update-v1\n<sürüm>\n<küçük harfli SHA-256>\n" iletisinin imzası. İleti burada
    /// uygulamanın kodundan bağımsız yazılır: biçim değişirse test bunu yakalar.
    private func releaseSignature(_ data: Data, version: String = "9.9.0", key: Curve25519.Signing.PrivateKey? = nil) throws -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return try (key ?? privateKey).signature(for: Data("descarcator-update-v1\n\(version)\n\(digest)\n".utf8)).base64EncodedString()
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockUpdateURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func destination() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorUpdateDest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Sahte sürüm: .dmg, imza ve özet tablosu verilen içerikle yanıtlanır.
    private func serve(dmg: Data, signature: String, sums: String) {
        let (dmgURL, sigURL) = (dmgURL, sigURL)
        MockUpdateURLProtocol.install { request in
            if request.url == dmgURL { return (200, dmg) }
            if request.url == sigURL { return (200, Data(signature.utf8)) }
            return (200, Data(sums.utf8))
        }
    }

    private func release(signature: Bool = true, checksums: Bool = true, download: URL? = nil, version: String = "9.9.0") -> AppRelease {
        AppRelease(version: version, pageURL: URL(string: "https://github.com/\(Self.repo)/releases/tag/v9.9.0")!,
                   downloadURL: download ?? dmgURL, signatureURL: signature ? sigURL : nil, checksumsURL: checksums ? sumURL : nil)
    }

    private func contents(_ folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    // MARK: Sürüm yanıtı

    @Test func releaseParsingFindsTheDiskImageItsSignatureAndTheChecksums() throws {
        let json = """
        {"tag_name": "v9.9.0", "html_url": "https://github.com/\(Self.repo)/releases/tag/v9.9.0", "draft": false, "prerelease": false,
         "assets": [
          {"name": "Descarcator-9.9.0-engine-sources.tar.gz", "browser_download_url": "\(Self.base)/Descarcator-9.9.0-engine-sources.tar.gz"},
          {"name": "Descarcator-9.9.0.dmg.sig", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg.sig"},
          {"name": "Descarcator-9.9.0.dmg.relsig", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg.relsig"},
          {"name": "Descarcator-9.9.0.dmg", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg"},
          {"name": "SHA256SUMS.txt", "browser_download_url": "\(Self.base)/SHA256SUMS.txt"}
         ]}
        """
        let release = try AppUpdateChecker.parse(Data(json.utf8), repository: Self.repo)
        #expect(release.version == "9.9.0")
        #expect(release.downloadURL == dmgURL, "motor kaynak paketi indirilecek dosya sayılmaz")
        #expect(release.signatureURL == sigURL, "imza sürüme bağlı .dmg.relsig dosyasıdır, eski .dmg.sig değil")
        #expect(release.checksumsURL == sumURL)
    }

    /// Yalnızca eski tür imzayı (.dmg.sig) taşıyan sürümün imzası yok sayılır; sürüm numarası olmayan etiket reddedilir.
    @Test func releaseParsingIgnoresTheLegacySignatureAndRefusesATagThatIsNotAVersion() throws {
        func json(tag: String) -> String {
            """
            {"tag_name": "\(tag)", "html_url": "https://github.com/\(Self.repo)/releases/tag/v9.9.0", "assets": [
              {"name": "Descarcator-9.9.0.dmg.sig", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg.sig"},
              {"name": "Descarcator-9.9.0.dmg", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg"},
              {"name": "SHA256SUMS.txt", "browser_download_url": "\(Self.base)/SHA256SUMS.txt"}]}
            """
        }
        let legacyOnly = try AppUpdateChecker.parse(Data(json(tag: "v9.9.0").utf8), repository: Self.repo)
        #expect(legacyOnly.downloadURL == dmgURL && legacyOnly.checksumsURL == sumURL)
        #expect(legacyOnly.signatureURL == nil)
        for tag in ["v9.9.0\\n1.0.0", "latest", "v", "9.9.0 beta", "v" + String(repeating: "9", count: 41)] {
            #expect(throws: AppUpdateChecker.CheckError.invalidData, "\(tag)") {
                _ = try AppUpdateChecker.parse(Data(json(tag: tag).utf8), repository: Self.repo)
            }
        }
    }

    @Test func releaseParsingRefusesDraftsMissingReleasesAndForeignAddresses() throws {
        func parse(_ json: String) throws -> AppRelease { try AppUpdateChecker.parse(Data(json.utf8), repository: Self.repo) }
        let page = "https://github.com/\(Self.repo)/releases/tag/v9.9.0"
        #expect(throws: AppUpdateChecker.CheckError.noReleases) { try parse(#"{"message": "Not Found"}"#) }
        #expect(throws: AppUpdateChecker.CheckError.invalidData) { try parse("not json") }
        #expect(throws: AppUpdateChecker.CheckError.invalidData) { try parse(#"{"tag_name": "v9.9.0", "html_url": "\#(page)", "draft": true}"#) }
        #expect(throws: AppUpdateChecker.CheckError.invalidData) {
            try parse(#"{"tag_name": "v9.9.0", "html_url": "\#(page)", "prerelease": true}"#)
        }
        // Sayfa başka bir sitedeyse yanıt reddedilir; indirme adresi başka bir yerdeyse yalnızca o adres yok sayılır.
        #expect(throws: AppUpdateChecker.CheckError.invalidData) {
            try parse(#"{"tag_name": "v9.9.0", "html_url": "https://evil.example.com/releases/tag/v9.9.0"}"#)
        }
        let foreign = try parse("""
        {"tag_name": "v9.9.0", "html_url": "\(page)", "assets": [
          {"name": "Descarcator-9.9.0.dmg", "browser_download_url": "https://evil.example.com/Descarcator-9.9.0.dmg"},
          {"name": "Descarcator-9.9.0.dmg.relsig", "browser_download_url": "https://github.com/someone/else/releases/download/v1/x.dmg.relsig"}]}
        """)
        #expect(foreign.downloadURL == nil && foreign.signatureURL == nil && foreign.checksumsURL == nil)
        #expect(foreign.pageURL.absoluteString == page)
    }

    @Test func versionsCompareNumerically() {
        #expect(AppUpdateChecker.isNewer("1.2.1", than: "1.2.0"))
        #expect(AppUpdateChecker.isNewer("2.0.0", than: "1.9.9"))
        #expect(AppUpdateChecker.isNewer("v1.0.10", than: "1.0.9"))
        #expect(AppUpdateChecker.isNewer("1.1", than: "1.0.5"))
        #expect(!AppUpdateChecker.isNewer("1.2.0", than: "1.2.0"))
        #expect(!AppUpdateChecker.isNewer("1.2", than: "1.2.0"))
        #expect(!AppUpdateChecker.isNewer("1.1.9", than: "1.2.0"))
        #expect(AppUpdateChecker.normalizedVersion("v1.2.3") == "1.2.3")
    }

    @Test func onlyTheRepositorysGitHubReleaseAddressesAreAccepted() {
        func accepted(_ text: String, download: Bool) -> Bool {
            AppUpdateChecker.isReleaseURL(URL(string: text)!, repository: Self.repo, download: download)
        }
        #expect(accepted("https://github.com/\(Self.repo)/releases/tag/v1.2.0", download: false))
        #expect(accepted("\(Self.base)/Descarcator-9.9.0.dmg", download: true))
        #expect(!accepted("https://github.com/\(Self.repo)/releases/tag/v1.2.0", download: true), "sayfa bir indirme adresi değildir")
        #expect(!accepted("http://github.com/\(Self.repo)/releases/tag/v1.2.0", download: false))
        #expect(!accepted("https://evil.example.com/\(Self.repo)/releases/download/v1/x.dmg", download: true))
        #expect(!accepted("https://github.com.evil.example/\(Self.repo)/releases/download/v1/x.dmg", download: true))
        #expect(!accepted("https://user:pass@github.com/\(Self.repo)/releases/download/v1/x.dmg", download: true))
        #expect(!accepted("https://github.com:8443/\(Self.repo)/releases/download/v1/x.dmg", download: true))
        #expect(!accepted("https://github.com/someone/else/releases/download/v1/x.dmg", download: true))
        #expect(!accepted("https://github.com/\(Self.repo)/releases/download/../../../../evil/x.dmg", download: true))
        #expect(!accepted("file:///\(Self.repo)/releases/download/v1/x.dmg", download: true))
        #expect(AppUpdateChecker.latestReleaseURL(repository: Self.repo)?.absoluteString
                == "https://api.github.com/repos/\(Self.repo)/releases/latest")
    }

    @Test func latestAsksOnlyTheReleasesAPIAndMapsItsAnswers() async throws {
        let api = try #require(AppUpdateChecker.latestReleaseURL(repository: Self.repo))
        MockUpdateURLProtocol.install { _ in (404, Data(#"{"message": "Not Found"}"#.utf8)) }
        await #expect(throws: AppUpdateChecker.CheckError.noReleases) {
            _ = try await AppUpdateChecker.latest(repository: Self.repo, session: session())
        }
        #expect(MockUpdateURLProtocol.requests == [api])
        MockUpdateURLProtocol.install { _ in (500, Data()) }
        await #expect(throws: AppUpdateChecker.CheckError.badResponse(500)) {
            _ = try await AppUpdateChecker.latest(repository: Self.repo, session: session())
        }
        let page = "https://github.com/\(Self.repo)/releases/tag/v9.9.0"
        MockUpdateURLProtocol.install { _ in (200, Data(#"{"tag_name": "v9.9.0", "html_url": "\#(page)", "assets": []}"#.utf8)) }
        let release = try await AppUpdateChecker.latest(repository: Self.repo, session: session())
        #expect(release.version == "9.9.0" && release.downloadURL == nil)
    }

    // MARK: İndirme ve doğrulama

    @Test func aValidSignatureAndChecksumAreBothReported() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        serve(dmg: payload, signature: try releaseSignature(payload) + "\n",
              sums: "\(payloadSHA)  Descarcator-9.9.0.dmg\n\(String(repeating: "0", count: 64))  Descarcator-9.9.0-engine-sources.tar.gz\n")
        let result = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                                  publicKeyOverride: publicKey, session: session())
        #expect(result.signatureVerified && result.checksumVerified && result.sha256 == payloadSHA)
        #expect(result.successMessageKey == .appUpdateVerifiedSuccess)
        #expect(result.fileURL == folder.appendingPathComponent("Descarcator-9.9.0.dmg"))
        #expect(try Data(contentsOf: result.fileURL) == payload)
        #expect(Set(MockUpdateURLProtocol.requests) == [dmgURL, sigURL, sumURL])
        // İkinci indirme ilk dosyanın üzerine yazmaz (redline 7): Finder'daki gibi boş bir ad alır.
        try Data("kept".utf8).write(to: result.fileURL)
        let second = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                                  publicKeyOverride: publicKey, session: session())
        #expect(second.fileURL.lastPathComponent == "Descarcator-9.9.0 2.dmg")
        #expect(try Data(contentsOf: result.fileURL) == Data("kept".utf8) && Data(contentsOf: second.fileURL) == payload)
        // Hazırlık klasörü geride kalmaz.
        let leftovers = contents(FileManager.default.temporaryDirectory).filter { $0.hasPrefix("DescarcatorUpdate-") }
        #expect(leftovers.isEmpty)
    }

    /// SHA256SUMS olmayan sürüm kabul edilir, ama sonuç özet tablosunun doğrulandığını söylemez.
    @Test func aSignatureAloneIsAcceptedAndNeverClaimsTheChecksum() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        serve(dmg: payload, signature: try releaseSignature(payload), sums: "")
        let result = try await AppUpdateChecker.downloadAndVerify(release: release(checksums: false), destinationDirectory: folder,
                                                                  publicKeyOverride: publicKey, session: session())
        #expect(result.signatureVerified && !result.checksumVerified)
        #expect(result.successMessageKey == .appUpdateVerifiedSignatureOnly)
        #expect(!MockUpdateURLProtocol.requests.contains(sumURL))
        // "SHA-256 ve Ed25519" yalnızca ikisi de doğrulandığında kullanılan metinde geçer.
        let table = StringTable(bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        for code in AppLanguage.supportedCodes {
            let signatureOnly = String(format: table.string(.appUpdateVerifiedSignatureOnly, language: code), "abc", "f.dmg")
            #expect(signatureOnly.contains("f.dmg") && signatureOnly.contains("abc") && signatureOnly.contains("Ed25519"), "\(code)")
            #expect(!signatureOnly.contains("&") && !signatureOnly.contains("SHA-256 ve") && !signatureOnly.contains("SHA-256 și"), "\(code)")
            #expect(table.string(.appUpdateMissingSignature, language: code).contains("Ed25519"), "\(code)")
        }
    }

    /// İmzasız sürüm (özeti tutsa da) ve açık anahtarı olmayan yapı hiçbir şey indirmeden reddedilir.
    @Test func aReleaseWithoutSignatureOrABuildWithoutTheKeyIsRefusedBeforeDownloading() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        serve(dmg: payload, signature: "", sums: "\(payloadSHA)  Descarcator-9.9.0.dmg\n")
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.missingSignature) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(signature: false), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.missingVerificationMetadata) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(signature: false, checksums: false),
                                                             destinationDirectory: folder, publicKeyOverride: publicKey, session: session())
        }
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.missingPublicKey) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: "", session: session())
        }
        let noDownload = AppRelease(version: "9.9.0", pageURL: dmgURL, downloadURL: nil, signatureURL: sigURL, checksumsURL: sumURL)
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.noDownloadURL) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: noDownload, destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(MockUpdateURLProtocol.requests.isEmpty)
        #expect(contents(folder).isEmpty)
    }

    /// İmza sürüm numarasını da kapsar: 1.0.0 için imzalanmış disk kalıbı 9.9.0 diye sunulunca reddedilir (eski sürüme
    /// döndürme), eski tür imza (yalnızca disk kalıbının baytları) da sürüme bağlı imzanın yerini tutmaz.
    @Test func aSignatureMadeForAnotherVersionOrOfTheLegacyKindIsRefused() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sums = "\(payloadSHA)  Descarcator-9.9.0.dmg\n"
        serve(dmg: payload, signature: try releaseSignature(payload, version: "1.0.0"), sums: sums)
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.signatureInvalid) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        // Aynı imza kendi sürümü için geçerlidir.
        let own = try await AppUpdateChecker.downloadAndVerify(release: release(version: "1.0.0"), destinationDirectory: folder,
                                                               publicKeyOverride: publicKey, session: session())
        #expect(own.signatureVerified)
        try FileManager.default.removeItem(at: own.fileURL)
        serve(dmg: payload, signature: try privateKey.signature(for: payload).base64EncodedString(), sums: sums)
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.signatureInvalid) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(!MockUpdateURLProtocol.requests.contains(legacySigURL), "eski imza hiç istenmez")
        #expect(contents(folder).isEmpty)
        // Sürüm numarası olmayan bir metin hiçbir şey indirilmeden reddedilir.
        serve(dmg: payload, signature: try releaseSignature(payload, version: "9.9.0\n1.0.0"), sums: sums)
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.invalidVersion) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(version: "9.9.0\n1.0.0"), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(MockUpdateURLProtocol.requests.isEmpty && contents(folder).isEmpty)
    }

    /// Yalnızca eski imzayı taşıyan sürüm (GitHub yanıtından okununca) hiçbir şey indirilmeden "imza yok" diye reddedilir.
    @Test func aLegacyOnlyReleaseIsRefusedBeforeDownloading() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = """
        {"tag_name": "v9.9.0", "html_url": "https://github.com/\(Self.repo)/releases/tag/v9.9.0", "assets": [
          {"name": "Descarcator-9.9.0.dmg.sig", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg.sig"},
          {"name": "Descarcator-9.9.0.dmg", "browser_download_url": "\(Self.base)/Descarcator-9.9.0.dmg"},
          {"name": "SHA256SUMS.txt", "browser_download_url": "\(Self.base)/SHA256SUMS.txt"}]}
        """
        let legacyOnly = try AppUpdateChecker.parse(Data(json.utf8), repository: Self.repo)
        serve(dmg: payload, signature: try privateKey.signature(for: payload).base64EncodedString(), sums: "\(payloadSHA)  Descarcator-9.9.0.dmg\n")
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.missingSignature) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: legacyOnly, destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(MockUpdateURLProtocol.requests.isEmpty)
        #expect(contents(folder).isEmpty)
    }

    @Test func aBadSignatureIsRefusedAndNothingReachesTheDestination() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sums = "\(payloadSHA)  Descarcator-9.9.0.dmg\n"
        // Başka bir anahtarın imzası.
        serve(dmg: payload, signature: try releaseSignature(payload, key: Curve25519.Signing.PrivateKey()), sums: sums)
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.signatureInvalid) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        // Başka bir dosyanın imzası (özet tablosu olmayan sürümde değiştirilmiş arşiv).
        serve(dmg: Data("tampered-payload".utf8), signature: try releaseSignature(payload), sums: "")
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.signatureInvalid) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(checksums: false), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        // Base64 olmayan imza.
        serve(dmg: payload, signature: "not a signature", sums: sums)
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.signatureInvalid) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(contents(folder).isEmpty)
    }

    @Test func aChecksumMismatchIsRefusedEvenWithAValidSignature() async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        let signature = try releaseSignature(payload)
        let wrong = String(repeating: "a", count: 64)
        serve(dmg: payload, signature: signature, sums: "\(wrong)  Descarcator-9.9.0.dmg\n")
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.checksumMismatch(expected: wrong, actual: payloadSHA)) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        // Tabloda .dmg yoksa da reddedilir.
        serve(dmg: payload, signature: signature, sums: "\(payloadSHA)  Descarcator-9.9.0-engine-sources.tar.gz\n")
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.checksumMismatch(expected: "missing", actual: payloadSHA)) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        // Sunucu hatası indirme hatasıdır.
        MockUpdateURLProtocol.install { _ in (503, Data()) }
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.downloadFailed(503)) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: release(), destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(contents(folder).isEmpty)
    }

    /// Dosya adı adresin son bileşenidir: klasörün dışını gösteren bir ad hiçbir şey indirilmeden reddedilir.
    @Test(arguments: ["\(AppUpdateTests.base)/..", "\(AppUpdateTests.base)/.", "\(AppUpdateTests.base)/..%2F..%2Fevil.dmg"])
    func anUnsafeFileNameIsRefusedBeforeDownloading(address: String) async throws {
        let folder = try destination()
        defer { try? FileManager.default.removeItem(at: folder) }
        serve(dmg: payload, signature: try releaseSignature(payload), sums: "")
        let unsafe = release(checksums: false, download: try #require(URL(string: address)))
        await #expect(throws: AppUpdateChecker.VerifiedDownloadError.unsafeFileName) {
            _ = try await AppUpdateChecker.downloadAndVerify(release: unsafe, destinationDirectory: folder,
                                                             publicKeyOverride: publicKey, session: session())
        }
        #expect(MockUpdateURLProtocol.requests.isEmpty)
        #expect(contents(folder).isEmpty)
        #expect(contents(folder.deletingLastPathComponent()).contains(folder.lastPathComponent))
    }

    @Test func checksumTablesAreParsedLikeShasumOutput() {
        let parsed = UpdateChecksums.parse("""
        # SHA256SUMS
        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 *Descarcator-1.2.0.dmg
        0123456789ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef  ./Descarcator-1.2.0-engine-sources.tar.gz
        tooshort  ignored.dmg
        """)
        #expect(parsed["Descarcator-1.2.0.dmg"] == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(parsed["./Descarcator-1.2.0-engine-sources.tar.gz"] == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        #expect(parsed.count == 2)
    }

    // MARK: Paket ve betikler

    /// Info.plist'teki açık anahtar geçerli bir Ed25519 anahtarıdır ve depo anahtarıyla aynı dosyadadır; paketleme
    /// betiği imzalar, doğrular ve anahtar yoksa durur; yayım betiği disk kalıbını, imzayı ve özet listesini yükler.
    @Test func theBundleCarriesThePublicKeyAndTheScriptsSignAndPublishTheSignature() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let key = try #require(plist[UpdateSignature.publicKeyInfoKey] as? String)
        #expect(UpdateSignature.publicKeyInfoKey == "DescarcatorUpdatePublicEDKey")
        let raw = try #require(Data(base64Encoded: key))
        #expect(raw.count == 32)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
        #expect(plist["DescarcatorRepository"] as? String == Self.repo)
        // Güncelleme github.com'a HTTPS ile gider: ATS istisnası yoktur (yalnızca yerel ağ izni).
        #expect(plist["NSAppTransportSecurity"] as? [String: Bool] == ["NSAllowsLocalNetworking": true])

        let package = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/package.sh"), encoding: .utf8)
        #expect(package.contains(#""${SIGNING_TOOL[@]}" sign "$DMG_PATH" > "$DMG_PATH.sig""#))
        #expect(package.contains(#""${SIGNING_TOOL[@]}" verify "$DMG_PATH" "$(cat "$DMG_PATH.sig")" "$APP_PUBLIC_KEY""#))
        // Sürüme bağlı imza (.dmg.relsig) eski imzanın yanında üretilir ve doğrulanır; biri olmazsa paket hazırlanmaz.
        #expect(package.contains(#""${SIGNING_TOOL[@]}" sign-release "$VERSION" "$DMG_PATH" > "$DMG_PATH.relsig""#))
        #expect(package.contains(#""${SIGNING_TOOL[@]}" verify-release "$VERSION" "$DMG_PATH" "$(cat "$DMG_PATH.relsig")" "$APP_PUBLIC_KEY""#))
        #expect(package.contains(#"rm -f "$DIST/$NAME.dmg" "$DIST/$NAME.dmg.sig" "$DIST/$NAME.dmg.relsig" "$DIST/SHA256SUMS.txt""#))
        #expect(package.contains("set -euo pipefail"))
        let signing = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/update_signing.swift"), encoding: .utf8)
        #expect(signing.contains(#"case ("sign-release", let args) where args.count == 2:"#))
        #expect(signing.contains(#"case ("verify-release", let args) where args.count == 4:"#))
        #expect(signing.contains(#"Data("\#(UpdateSignature.messagePrefix)\n\(version)\n\(digest)\n".utf8)"#), "betik ile uygulama aynı iletiyi imzalar")
        #expect(UpdateSignature.messagePrefix == "descarcator-update-v1")
        #expect(package.contains(#"if [ -z "$APP_PUBLIC_KEY" ]; then"#) && package.contains(#"if [ "$APP_PUBLIC_KEY" != "$KEYCHAIN_PUBLIC_KEY" ]; then"#))
        #expect(package.contains(#"shasum -a 256 "$NAME.dmg" > SHA256SUMS.txt"#) && !package.contains("package-engine-sources.sh\" \"$DIST\""))
        let release = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/release.sh"), encoding: .utf8)
        #expect(release.contains(#"ASSETS=("dist/$NAME.dmg" "dist/$NAME.dmg.sig" "dist/$NAME.dmg.relsig" "dist/SHA256SUMS.txt")"#))
        #expect(release.contains(#"for asset in "${ASSETS[@]}"; do [ -f "$asset" ] || fail "$asset oluşmadı"; done"#))
        #expect(!release.contains("git tag -d") && !release.contains("release delete") && !release.contains("--force"))
        // GitHub'ın 125 000 karakter sınırı: uzun sürüm notları etiketten önce CHANGELOG.md bağlantısıyla değiştirilir.
        let limit = try #require(release.range(of: #"if [ "$(wc -c < "$NOTES")" -gt 120000 ]; then"#))
        let tagging = try #require(release.range(of: #"run git tag -a "$TAG""#))
        #expect(limit.lowerBound < tagging.lowerBound)
        #expect(release.contains(#"section of [CHANGELOG.md](https://github.com/%s/blob/%s/CHANGELOG.md).\n' "$VERSION" "$REPO" "$TAG""#))
        #expect(release.components(separatedBy: "notes_footer").count == 4, "kurulum notu kısa metinde de kalır")
    }
}
