// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Uygulamanın kendi kurduğu motor kopyasının kaydı (ayarlar): sürümü ve kurulduğu andaki SHA-256 özeti. Kopya yalnızca
/// özeti bu kayıtla aynıyken çalıştırılır (Copiator'daki `managedEngineDigest`).
public struct ManagedEngine: Sendable, Equatable {
    /// Motorun bildirdiği biçimde ("v1.76.0").
    public let version: String
    public let sha256: String

    public init(version: String, sha256: String) {
        self.version = version
        self.sha256 = sha256
    }
}

/// Uygulama içi güncellemeyle kurulan motor kopyası (`<destek>/engine/<program>`): hangi koşulda çalıştırılır.
public enum ManagedEngines {
    public static let folderName = "engine"

    public enum Choice: Equatable, Sendable {
        /// Kayıt da dosya da yok.
        case none
        case use(URL)
        /// Kayıt yok, dosya yok ya da dosyanın özeti kayıttakiyle aynı değil: çalıştırılmaz, kaldırılır.
        case removeChanged
        /// Paketteki motor aynı ya da daha yeni sürüm (bir Descarcator güncellemesi getirdi): kopya gereksiz, kaldırılır.
        case removeNotNewer
    }

    public static func url(for kind: EngineKind, in directory: URL) -> URL {
        directory.appendingPathComponent(kind.executableName)
    }

    /// - Parameter bundledVersion: Paketteki motorun sürümü; okunamadıysa nil (karşılaştırma yapılmaz).
    /// Dosyanın özetini okur (≈70 MB): ana aktörün dışında çağrılır.
    public static func evaluate(record: ManagedEngine?, file: URL, bundledVersion: String?) -> Choice {
        var info = stat()
        let exists = lstat(file.path, &info) == 0
        guard let record else { return exists ? .removeChanged : .none }
        // Sembolik bağ ya da klasör izlenmez: yalnızca düz dosya.
        guard exists, info.st_mode & S_IFMT == S_IFREG, let digest = try? UpdateChecksums.sha256(of: file),
              digest.caseInsensitiveCompare(record.sha256) == .orderedSame else { return .removeChanged }
        if let bundledVersion, !AppUpdateChecker.isNewer(record.version, than: bundledVersion) { return .removeNotNewer }
        return .use(file)
    }
}

/// rclone'un resmî macOS arm64 ikilisini indirir, iki ayrı kaynaktan gelen SHA-256 özetiyle doğrular
/// (`Scripts/fetch-rclone.sh` ile aynı denetimler) ve kurar: kardeş uygulamalardaki gibi (Copiator `update-rsync.sh`,
/// Arhivar `update-7zip.sh`) uygulama paketinin içine, paket ad-hoc yeniden imzalanarak (`EngineBundleInstaller`); paket
/// kullanılamıyorsa (yazılamıyor, ad-hoc imzalı değil, taşınmış) yönetilen motor klasörüne (`ManagedEngines`). aria2 ve
/// Transmission'ın resmî arm64 ikilileri yayımlanmaz: onlar kaynaktan derlenir (`EngineSourceInstaller`).
///
/// Bütün adresleri uygulama sürüm numarasından kurar; GitHub'ın yanıtından yalnızca dosyanın özeti ve (github.com'un
/// indirme ucu yanıt vermezse) aynı deponun API dosya adresi alınır.
public enum RcloneUpdateInstaller {
    public static let repository = "rclone/rclone"
    /// Sürüm arşivinin (≈25 MB) ve metin yanıtlarının (SHA256SUMS ≈ 8 KB, sürüm bilgisi ≈ 100 KB) en büyük boyutları.
    public static let maxArchiveBytes: Int64 = 300 << 20
    public static let maxTextBytes = 1 << 20

    public enum InstallError: Error, Equatable, Sendable {
        case invalidVersion
        /// HTTP durum kodu; 0: bağlantı kurulamadı.
        case downloadFailed(Int)
        case tooLarge
        /// İki özet kaynağından biri (SHA256SUMS, GitHub'ın dosya özeti) yok.
        case digestMissing
        /// İki kaynak birbirini ya da indirilen dosyayı tutmuyor.
        case digestMismatch
        case archiveUnreadable
        case notArm64Program
        case versionMismatch(found: String)
        case installFailed(String)
        /// Paket yeniden imzalanamadı ya da doğrulanamadı; önceki motor geri kondu.
        case signingFailed(String)
    }

    public enum Place: Equatable, Sendable {
        /// Uygulama paketinin içi (`Contents/MacOS`).
        case bundle
        /// Yönetilen motor klasörü; paket bu nedenle kullanılamadı.
        case managed(EngineBundleInstaller.Refusal)
    }

    public struct Installed: Sendable, Equatable {
        public let url: URL
        /// "v1.76.0".
        public let version: String
        /// Kurulan dosyanın özeti (pakette: yeniden imzalandıktan sonraki).
        public let sha256: String
        public let place: Place
    }

    /// Ağ ve süreç adımları (testler ağa çıkmadan ve süreç başlatmadan yanıt verir).
    public struct Steps: Sendable {
        /// İsteği bir dosyaya indirir: geçici dosya (çağıran taşır ya da siler) ve HTTP durum kodu.
        public var download: @Sendable (URLRequest) async throws -> (file: URL, status: Int)
        public var data: @Sendable (URLRequest) async throws -> (data: Data, status: Int)
        /// Arşivden yalnızca `member` dosyasını `directory` içine, klasörsüz çıkarır.
        public var extract: @Sendable (_ archive: URL, _ member: String, _ directory: URL) async throws -> Void
        /// Programın bildirdiği sürüm ("v1.76.0"); okunamadıysa nil.
        public var reportedVersion: @Sendable (URL) async throws -> String?

        public init(download: @escaping @Sendable (URLRequest) async throws -> (file: URL, status: Int),
                    data: @escaping @Sendable (URLRequest) async throws -> (data: Data, status: Int),
                    extract: @escaping @Sendable (URL, String, URL) async throws -> Void,
                    reportedVersion: @escaping @Sendable (URL) async throws -> String?) {
            self.download = download
            self.data = data
            self.extract = extract
            self.reportedVersion = reportedVersion
        }

        /// Gerçek adımlar. - Parameter sandbox: Verilirse `unzip` ve sürüm okuması kum havuzunda çalışır (ağ yok; unzip
        ///   yalnızca çıkarılan dosyaya yazar); rclone'un kum havuzu kapalıysa nil.
        public static func live(session: URLSession = .shared, sandbox: (home: URL, launcher: URL)?) -> Steps {
            Steps(
                download: { request in
                    let (file, response) = try await session.download(for: request)
                    return (file, (response as? HTTPURLResponse)?.statusCode ?? 0)
                },
                data: { request in
                    let (data, response) = try await session.data(for: request)
                    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
                },
                extract: { archive, member, directory in
                    let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
                    let target = directory.appendingPathComponent((member as NSString).lastPathComponent)
                    let output = try await OneShot.run(
                        unzip, arguments: ["-j", "-o", "-q", archive.path, member, "-d", directory.path], timeout: 120,
                        sandbox: sandbox.map { EngineSandbox.oneShot(executable: unzip, writableFiles: [target], home: $0.home) },
                        launcher: sandbox?.launcher ?? EngineSandbox.launcher)
                    guard output.exitCode == 0 else { throw InstallError.archiveUnreadable }
                },
                reportedVersion: { program in
                    let output = try await OneShot.run(
                        program, arguments: ["version"], timeout: 20,
                        sandbox: sandbox.map { EngineSandbox.oneShot(executable: program, home: $0.home) },
                        launcher: sandbox?.launcher ?? EngineSandbox.launcher)
                    return EngineLocator.parseVersion(.rclone, output: output.text)
                })
        }
    }

    // MARK: Adlar ve adresler

    /// Yalnızca rakam ve noktalardan oluşan sürüm ("1.76.0"): adreslere ve arşivdeki dosya adına girer.
    static func isPlainVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (2...4).contains(parts.count) && parts.allSatisfy { (1...6).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    static func archiveName(version: String) -> String { "rclone-v\(version)-osx-arm64.zip" }
    static func memberName(version: String) -> String { "rclone-v\(version)-osx-arm64/rclone" }
    static let checksumsName = "SHA256SUMS"

    static func downloadURL(version: String, file: String) -> URL? {
        URL(string: "https://github.com/\(repository)/releases/download/v\(version)/\(file)")
    }

    static func releaseURL(version: String) -> URL? {
        URL(string: "https://api.github.com/repos/\(repository)/releases/tags/v\(version)")
    }

    /// GitHub'ın sürüm yanıtındaki bir dosya: özeti (`digest: "sha256:…"`) ve API adresi (yalnızca bu deponunsa).
    static func asset(named name: String, in release: Data, repository: String = repository) -> (digest: String?, apiURL: URL?)? {
        guard let object = try? JSONSerialization.jsonObject(with: release) as? [String: Any],
              let assets = object["assets"] as? [[String: Any]],
              let asset = assets.first(where: { $0["name"] as? String == name }) else { return nil }
        var digest: String?
        if let text = asset["digest"] as? String, text.hasPrefix("sha256:") {
            let hex = text.dropFirst("sha256:".count).lowercased()
            if hex.count == 64, hex.allSatisfy(\.isHexDigit) { digest = hex }
        }
        let prefix = "https://api.github.com/repos/\(repository)/releases/assets/"
        let apiURL = (asset["url"] as? String).flatMap { text -> URL? in
            guard text.hasPrefix(prefix), text.dropFirst(prefix.count).allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return URL(string: text)
        }
        return (digest, apiURL)
    }

    /// Tek mimarili 64 bit arm64 Mach-O programı mı (düz dosya; sembolik bağ ya da evrensel ikili değil).
    static func isThinArm64Program(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 16), header.count == 16 else { return false }
        let bytes = [UInt8](header)
        // MH_MAGIC_64 (0xfeedfacf), CPU_TYPE_ARM64 (0x0100000c), dosya türü MH_EXECUTE (2); hepsi küçük uçlu.
        return Array(bytes[0..<4]) == [0xcf, 0xfa, 0xed, 0xfe] && Array(bytes[4..<8]) == [0x0c, 0x00, 0x00, 0x01]
            && Array(bytes[12..<16]) == [0x02, 0x00, 0x00, 0x00]
    }

    // MARK: Kurulum

    /// rclone'un bu sürümünü indirir, doğrular ve kurar: `bundle` kullanılabiliyorsa onun `Contents/MacOS/rclone` dosyası
    /// olarak (paket yeniden imzalanır), yoksa `directory/rclone` olarak (aynı addaki önceki kopyanın yerine, tek bir
    /// yeniden adlandırmayla). Herhangi bir denetim tutmazsa hiçbir şey kurulmaz ve hazırlık klasörü silinir.
    /// - Parameters:
    ///   - version: Ön eksiz sürüm ("1.76.0").
    ///   - directory: Yönetilen motor klasörü (`<destek>/engine`); hazırlık da buradadır.
    ///   - bundle: Çalışan uygulamanın paketi; nil: yalnızca yönetilen klasör.
    public static func install(version: String, into directory: URL, bundle: URL? = nil, steps: Steps,
                               codesign: @escaping EngineBundleInstaller.Codesign = EngineBundleInstaller.liveCodesign) async throws -> Installed {
        guard isPlainVersion(version), let archiveURL = downloadURL(version: version, file: archiveName(version: version)),
              let checksumsURL = downloadURL(version: version, file: checksumsName),
              let releaseURL = releaseURL(version: version) else { throw InstallError.invalidVersion }
        let archive = archiveName(version: version)
        let fm = FileManager.default

        // 1. İki özet: GitHub'ın dosya özeti ve sürümün kendi SHA256SUMS dosyası. İkisi de olmalı ve aynı olmalı.
        var apiRequest = URLRequest(url: releaseURL, timeoutInterval: 30)
        apiRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let release = try await text(apiRequest, steps: steps)
        let archiveAsset = asset(named: archive, in: release)
        let checksumsAsset = asset(named: checksumsName, in: release)
        let sums = try await text(URLRequest(url: checksumsURL, timeoutInterval: 30), fallback: checksumsAsset?.apiURL, steps: steps)
        guard let published = archiveAsset?.digest,
              let listed = UpdateChecksums.parse(String(decoding: sums, as: UTF8.self))[archive] else { throw InstallError.digestMissing }
        guard published == listed else { throw InstallError.digestMismatch }

        // 2. Arşiv: boyutu sınırlı, özeti iki kaynakla aynı.
        let downloaded = try await file(URLRequest(url: archiveURL, timeoutInterval: 120), fallback: archiveAsset?.apiURL, steps: steps)
        defer { try? fm.removeItem(at: downloaded) }
        let size = (try? fm.attributesOfItem(atPath: downloaded.path)[.size] as? NSNumber)?.int64Value ?? .max
        guard size <= maxArchiveBytes else { throw InstallError.tooLarge }
        guard try UpdateChecksums.sha256(of: downloaded) == published else { throw InstallError.digestMismatch }

        // 3. Hazırlık klasörü hedefle aynı klasördedir (aynı birim: yeniden adlandırma bölünmez).
        let staging = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw InstallError.installFailed(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: staging) }
        do {
            try await steps.extract(downloaded, memberName(version: version), staging)
        } catch let error as InstallError {
            throw error
        } catch {
            throw InstallError.archiveUnreadable
        }
        let staged = staging.appendingPathComponent("rclone")
        guard fm.fileExists(atPath: staged.path) else { throw InstallError.archiveUnreadable }

        // 4. Bu Mac'in programı mı ve beklenen sürümü bildiriyor mu.
        guard isThinArm64Program(staged) else { throw InstallError.notArm64Program }
        guard chmod(staged.path, 0o755) == 0 else { throw InstallError.installFailed(String(cString: strerror(errno))) }
        let expected = "v" + version
        let reported = (try? await steps.reportedVersion(staged)) ?? nil
        guard reported == expected else { throw InstallError.versionMismatch(found: reported ?? "") }

        // 5. Uygulama paketi (kardeş uygulamalardaki gibi): motor yerine konur, paket yeniden imzalanır ve doğrulanır.
        var refusal = EngineBundleInstaller.Refusal.notAnApp
        if let bundle {
            if let reason = await EngineBundleInstaller.refusal(bundle: bundle, engine: "rclone", codesign: codesign) {
                refusal = reason
            } else {
                let note = sourceNote(version: version, packageDigest: published)
                let target = try await EngineBundleInstaller.replace(engine: "rclone", with: staged, in: bundle, backupDirectory: staging,
                                                                     sourceNote: (EngineKind.rclone.sourceFileName, note), codesign: codesign)
                let digest = (try? UpdateChecksums.sha256(of: target)) ?? ""
                return Installed(url: target, version: expected, sha256: digest, place: .bundle)
            }
        }

        // 6. Paket kullanılamıyor: yönetilen klasör. Özet kurulacak dosyadan okunur, sonra tek adımda yerine konur.
        let digest: String
        do { digest = try UpdateChecksums.sha256(of: staged) } catch { throw InstallError.installFailed(error.localizedDescription) }
        let target = ManagedEngines.url(for: .rclone, in: directory)
        guard rename(staged.path, target.path) == 0 else { throw InstallError.installFailed(String(cString: strerror(errno))) }
        return Installed(url: target, version: expected, sha256: digest, place: .managed(refusal))
    }

    /// Paketteki `rclone-SOURCE.txt` (derleme betiğinin yazdığı not) kurulan sürümü anlatır.
    static func sourceNote(version: String, packageDigest: String) -> String {
        ["name=rclone", "version=v\(version)", "url=https://github.com/\(repository)/releases/download/v\(version)",
         "source=https://github.com/\(repository)/tree/v\(version)", "package_sha256_arm64=\(packageDigest)", "license=MIT (COPYING)",
         "archs=arm64", "assembly=official release binary (arm64), ad-hoc signed; installed by the in-app engine update"]
            .joined(separator: "\n") + "\n"
    }

    /// github.com'un `releases/download` ucu yanıt vermezse (08.11.2026: Frankfurt ucu 504 verirken API çalışıyordu) aynı
    /// dosya GitHub API'nin dosya adresinden istenir; özet hangi adresten inerse insin aynı biçimde denetlenir.
    static func withFallback<T>(_ request: URLRequest, fallback: URL?,
                                        _ load: (URLRequest) async throws -> (T, Int)) async throws -> T {
        var failure = InstallError.downloadFailed(0)
        do {
            let (value, status) = try await load(request)
            if (200..<300).contains(status) { return value }
            failure = .downloadFailed(status)
        } catch let error as InstallError {
            throw error
        } catch {}
        guard let fallback else { throw failure }
        var second = URLRequest(url: fallback, timeoutInterval: request.timeoutInterval)
        second.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        do {
            let (value, status) = try await load(second)
            if (200..<300).contains(status) { return value }
            throw InstallError.downloadFailed(status)
        } catch let error as InstallError {
            throw error
        } catch {
            throw failure
        }
    }

    private static func text(_ request: URLRequest, fallback: URL? = nil, steps: Steps) async throws -> Data {
        try await withFallback(request, fallback: fallback) { request in
            let (data, status) = try await steps.data(request)
            guard data.count <= maxTextBytes else { throw InstallError.tooLarge }
            return (data, status)
        }
    }

    private static func file(_ request: URLRequest, fallback: URL?, steps: Steps) async throws -> URL {
        try await withFallback(request, fallback: fallback) { request in
            let (file, status) = try await steps.download(request)
            if !(200..<300).contains(status) { try? FileManager.default.removeItem(at: file) }
            return (file, status)
        }
    }
}

/// Çalışan uygulamanın paketindeki bir motorun yerine yenisini koyar ve paketi ad-hoc yeniden imzalar (kardeş
/// uygulamalardaki `update-rsync.sh` / `update-7zip.sh` adımları). İmza bu projenin ad-hoc derlemesindeki gibidir
/// (`Scripts/build_app.sh`): önce motor (`codesign --force --sign -`), sonra yalnızca dış paket; paketin kimliği,
/// yetkileri (Apple olayları) ve bayrakları korunur (`--preserve-metadata`), `--deep` kullanılmaz (Hızlı Bakış ve Safari
/// eklentileri kendi imzalarını ve yetkilerini korur). Bir kimlikle (Developer ID) imzalanmış paket ad-hoc yeniden
/// imzalanmaz: reddedilir.
public enum EngineBundleInstaller {
    /// `/usr/bin/codesign`'ı bu argümanlarla çalıştırır (çıktı: standart çıktı ve hata birlikte).
    public typealias Codesign = @Sendable ([String]) async throws -> OneShot.Output

    public static let liveCodesign: Codesign = { arguments in
        try await OneShot.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: arguments, timeout: 180)
    }

    /// Paketin kullanılamama nedeni.
    public enum Refusal: String, Equatable, Sendable {
        case notAnApp, translocated, readOnlyVolume, notWritable, notAdHoc
    }

    static func engineURL(_ name: String, in bundle: URL) -> URL {
        bundle.appendingPathComponent("Contents/MacOS", isDirectory: true).appendingPathComponent(name)
    }

    /// Paket yerinde güncellenebilir mi; nil: evet.
    public static func refusal(bundle: URL, engine name: String, codesign: Codesign) async -> Refusal? {
        await refusal(bundle: bundle, engines: [name], codesign: codesign)
    }

    /// Birlikte değişen programlar için (Transmission: daemon ve transmission-create).
    public static func refusal(bundle: URL, engines names: [String], codesign: Codesign) async -> Refusal? {
        let fm = FileManager.default
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let engines = names.map { engineURL($0, in: bundle) }
        var isDirectory: ObjCBool = false
        guard bundle.pathExtension == "app", fm.fileExists(atPath: macOS.path, isDirectory: &isDirectory), isDirectory.boolValue,
              !engines.isEmpty, engines.allSatisfy({ fm.fileExists(atPath: $0.path) }) else { return .notAnApp }
        // Gatekeeper'ın geçici kopyası (App Translocation): asıl uygulama başka yerdedir, kopya kalıcı değildir.
        if bundle.resolvingSymlinksInPath().path.contains("/AppTranslocation/") { return .translocated }
        var volume = statfs()
        if statfs(bundle.path, &volume) == 0, volume.f_flags & UInt32(MNT_RDONLY) != 0 { return .readOnlyVolume }
        // codesign motoru, ana programı ve imza kayıtlarını yeniden yazar.
        let mustWrite = [bundle, contents, macOS, contents.appendingPathComponent("_CodeSignature", isDirectory: true)] + engines
            + [Bundle(url: bundle)?.executableURL].compactMap { $0 }
        guard mustWrite.allSatisfy({ access($0.path, W_OK) == 0 }) else { return .notWritable }
        // Yalnızca ad-hoc imzalı paket: bir kimlikle imzalanmış uygulamayı ad-hoc imzalamak kimliğini silerdi.
        guard let info = try? await codesign(["-dv", bundle.path]), info.exitCode == 0,
              info.text.split(whereSeparator: \.isNewline).contains("Signature=adhoc") else { return .notAdHoc }
        return nil
    }

    /// Paketin yetkileri (XML); okunamadıysa nil.
    static func entitlements(of bundle: URL, codesign: Codesign) async -> String? {
        guard let output = try? await codesign(["-d", "--entitlements", "-", "--xml", bundle.path]), output.exitCode == 0 else { return nil }
        // Yalnızca plist: codesign "Executable=…" satırını da yazar.
        guard let start = output.text.range(of: "<?xml"), let end = output.text.range(of: "</plist>", options: .backwards) else { return "" }
        return String(output.text[start.lowerBound..<end.upperBound])
    }

    private static func signBundle(_ bundle: URL, codesign: Codesign) async -> String? {
        let arguments = ["--force", "--sign", "-", "--preserve-metadata=identifier,entitlements,flags", bundle.path]
        guard let output = try? await codesign(arguments) else { return "codesign could not be run" }
        return output.exitCode == 0 ? nil : OneShot.lastLines(output.text)
    }

    private static func verify(_ bundle: URL, entitlements expected: String?, codesign: Codesign) async -> String? {
        guard let output = try? await codesign(["--verify", "--strict", bundle.path]) else { return "codesign could not be run" }
        guard output.exitCode == 0 else { return OneShot.lastLines(output.text) }
        guard await entitlements(of: bundle, codesign: codesign) == expected else { return "the app's entitlements changed" }
        return nil
    }

    /// Dosyayı aynı klasördeki geçici bir adla kopyalayıp tek adımda hedefin yerine koyar.
    private static func put(_ source: URL, over target: URL) throws {
        let fm = FileManager.default
        let incoming = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".new")
        try? fm.removeItem(at: incoming)
        do {
            try fm.copyItem(at: source, to: incoming)
            guard chmod(incoming.path, 0o755) == 0, rename(incoming.path, target.path) == 0 else {
                throw RcloneUpdateInstaller.InstallError.installFailed(String(cString: strerror(errno)))
            }
        } catch {
            try? fm.removeItem(at: incoming)
            throw error
        }
    }

    /// Motoru değiştirir, imzalar ve doğrular; imza ya da doğrulama tutmazsa önceki motoru (ve notunu) geri koyup paketi
    /// yeniden imzalar ve `signingFailed` atar. Önceki motorun kopyası doğrulama geçene dek `backupDirectory`'de (paketin
    /// dışında: paketteki fazladan dosya imzaya girerdi) tutulur.
    /// - Returns: Paketteki motorun yolu.
    @discardableResult
    public static func replace(engine name: String, with program: URL, in bundle: URL, backupDirectory: URL,
                               sourceNote: (name: String, text: String)? = nil, codesign: Codesign) async throws -> URL {
        try await replace(programs: [(name, program)], in: bundle, backupDirectory: backupDirectory, sourceNote: sourceNote,
                          codesign: codesign)[0]
    }

    /// Birlikte değişen programları (Transmission: daemon ve transmission-create) tek seferde değiştirir: hepsi yerine
    /// konur, her biri imzalanır, paket bir kez imzalanır ve bir kez doğrulanır. Herhangi bir adım tutmazsa önceki
    /// programların hepsi (ve not) geri konur, paket yeniden imzalanır: paket hiçbir zaman yarı güncellenmiş kalmaz.
    /// - Returns: Paketteki programların yolları (`programs` sırasıyla).
    @discardableResult
    public static func replace(programs: [(name: String, file: URL)], in bundle: URL, backupDirectory: URL,
                               sourceNote: (name: String, text: String)? = nil, codesign: Codesign) async throws -> [URL] {
        typealias InstallError = RcloneUpdateInstaller.InstallError
        let fm = FileManager.default
        let targets = programs.map { engineURL($0.name, in: bundle) }
        let backups = programs.map { backupDirectory.appendingPathComponent($0.name + ".previous") }
        let noteURL = sourceNote.map { bundle.appendingPathComponent("Contents/Resources", isDirectory: true).appendingPathComponent($0.name) }
        let previousNote = noteURL.flatMap { try? Data(contentsOf: $0) }
        let before = await entitlements(of: bundle, codesign: codesign)
        defer { backups.forEach { try? fm.removeItem(at: $0) } }
        // 1. Yedekler: bu adım tutmazsa pakete dokunulmamıştır.
        do {
            for (target, backup) in zip(targets, backups) {
                try? fm.removeItem(at: backup)
                try fm.copyItem(at: target, to: backup)
            }
        } catch {
            throw InstallError.installFailed(error.localizedDescription)
        }
        // 2. Yeni programlar ve not. İlk dosya yerine konduktan sonraki her hata geri almaya gider.
        var changed = false
        var failure: String?
        var failedWhileSigning = false
        do {
            for (program, target) in zip(programs, targets) {
                try put(program.file, over: target)
                changed = true
            }
            if let noteURL, let sourceNote, previousNote != nil { try Data(sourceNote.text.utf8).write(to: noteURL, options: .atomic) }
        } catch InstallError.installFailed(let reason) {
            failure = reason
        } catch {
            failure = error.localizedDescription
        }
        // 3. İmzalar: önce her program, sonra bir kez paket; ardından bir kez doğrulama.
        if failure == nil {
            failedWhileSigning = true
            for target in targets where failure == nil {
                if let output = try? await codesign(["--force", "--sign", "-", target.path]) {
                    if output.exitCode != 0 { failure = OneShot.lastLines(output.text) }
                } else {
                    failure = "codesign could not be run"
                }
            }
            if failure == nil { failure = await signBundle(bundle, codesign: codesign) }
            if failure == nil { failure = await verify(bundle, entitlements: before, codesign: codesign) }
        }
        guard let failure else { return targets }
        guard changed else { throw InstallError.installFailed(failure) }
        // Geri al: önceki programlar kendi imzalarıyla geri konur (baytları aynıdır), paket yeniden imzalanır.
        var restored = true
        for (target, backup) in zip(targets, backups) { restored = (try? put(backup, over: target)) != nil && restored }
        if let noteURL, let previousNote { restored = (try? previousNote.write(to: noteURL, options: .atomic)) != nil && restored }
        if restored { restored = await signBundle(bundle, codesign: codesign) == nil }
        if restored { restored = await verify(bundle, entitlements: before, codesign: codesign) == nil }
        let text = restored ? failure : failure + "; the previous engine could not be restored cleanly"
        throw failedWhileSigning ? InstallError.signingFailed(text) : InstallError.installFailed(text)
    }
}
