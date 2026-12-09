// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// aria2 ve Transmission'ın uygulama içi güncellemesi: resmî arm64 ikilileri yayımlanmadığı için kardeş uygulamalardaki
/// gibi (Copiator `update-rsync.sh`) resmî kaynak paketi bu Mac'te derlenir ve uygulama paketinin içine kurulur.
///
/// Sıra: paket yerinde güncellenebiliyor mu, derleme betikleri pakette mi, araçlar (Komut Satırı Araçları; Transmission
/// için cmake) kurulu mu; ancak bunlardan sonra ağa çıkılır. Kaynak paketinin SHA-256 özeti GitHub'ın sürüm dosyası
/// özetidir (yoksa kurulmaz; betiklerde sabitlenmiş sürümlerde sabit özet). Paket uygulamada indirilip doğrulanır, betik
/// (`Scripts/build-aria2.sh`, `Scripts/build-transmission.sh`; pakette `Contents/Resources/EngineBuild/`) onu ağsız,
/// sabit argümanlarla derler ve kendi denetimlerini yapar (yalnızca sistem kütüphaneleri, sürüm satırı). Çıkan her
/// program ayrıca burada denetlenir (ince arm64 Mach-O, bildirdiği sürüm) ve `EngineBundleInstaller` ile tek seferde
/// yerine konur. Paket değiştirilemiyorsa kurulmaz: kaynaktan derlenen motorun destek klasöründe yedek yeri yoktur.
public enum EngineSourceInstaller {
    /// Paketteki derleme betiklerinin klasörü (`Contents/Resources/EngineBuild`).
    public static let scriptsFolderName = "EngineBuild"
    public static let commonScriptName = "engine-common.sh"
    /// Kaynak paketleri: aria2 ≈ 1,5 MB, Transmission ≈ 12 MB.
    public static let maxTarballBytes: Int64 = 200 << 20
    /// Derleme en çok bu kadar sürer (09.12.2026'da ölçülen: aria2 107 sn, Transmission 116 sn; yavaş bir Mac için bol pay).
    public static let buildTimeout: TimeInterval = 60 * 60

    public enum Tool: String, Sendable, Equatable {
        /// Xcode ya da Komut Satırı Araçları (clang, make).
        case developerTools
        case cmake
    }

    public enum BuildError: Error, Equatable, Sendable {
        case unsupportedEngine
        /// Derleme betikleri pakette yok (uygulama paket olarak çalışmıyor).
        case scriptsMissing
        case missingTool(Tool)
        case bundleRefused(EngineBundleInstaller.Refusal)
        /// Betik sıfırdan farklı kodla çıktı; çıktısının son satırları.
        case buildFailed(String)
    }

    public struct Tools: Sendable, Equatable {
        /// Transmission için; aria2'de nil.
        public var cmake: URL?

        public init(cmake: URL? = nil) { self.cmake = cmake }
    }

    public struct Installed: Sendable, Equatable {
        public let kind: EngineKind
        /// Motorun bildirdiği biçimde ("1.37.0", "4.1.5").
        public let version: String
        /// Paketteki programlar.
        public let programs: [URL]
    }

    /// Ağ ve süreç adımları (testler ağa çıkmadan, derlemeden ve süreç başlatmadan yanıt verir).
    public struct Steps: Sendable {
        public var download: @Sendable (URLRequest) async throws -> (file: URL, status: Int)
        public var data: @Sendable (URLRequest) async throws -> (data: Data, status: Int)
        /// Derleme araçları; eksikse `BuildError.missingTool`.
        public var tools: @Sendable (EngineKind) async throws -> Tools
        /// Betiği bu argümanlarla, `work` klasöründe çalıştırır: çıkış kodu ve çıktının son satırları. Görev iptal
        /// edilirse süreci (ve alt süreçlerini) durdurup `CancellationError` atar.
        public var build: @Sendable (_ script: URL, _ arguments: [String], _ work: URL) async throws -> OneShot.Output
        /// Programın bildirdiği sürüm; okunamadıysa nil.
        public var reportedVersion: @Sendable (_ program: URL) async throws -> String?

        public init(download: @escaping @Sendable (URLRequest) async throws -> (file: URL, status: Int),
                    data: @escaping @Sendable (URLRequest) async throws -> (data: Data, status: Int),
                    tools: @escaping @Sendable (EngineKind) async throws -> Tools,
                    build: @escaping @Sendable (URL, [String], URL) async throws -> OneShot.Output,
                    reportedVersion: @escaping @Sendable (URL) async throws -> String?) {
            self.download = download
            self.data = data
            self.tools = tools
            self.build = build
            self.reportedVersion = reportedVersion
        }

        /// Gerçek adımlar. - Parameter sandbox: Verilirse derleme ve sürüm okuması kum havuzunda çalışır (ağ yok; derleme
        ///   yalnızca kendi çalışma klasörüne yazar); motorun kum havuzu kapalıysa nil.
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
                tools: { try await EngineBuildTools.find(for: $0) },
                build: { script, arguments, work in
                    try await EngineBuildProcess.run(script: script, arguments: arguments, work: work, launcher: sandbox?.launcher)
                },
                reportedVersion: { program in
                    let output = try await OneShot.run(
                        program, arguments: ["--version"], timeout: 20,
                        sandbox: sandbox.map { EngineSandbox.oneShot(executable: program, home: $0.home) },
                        launcher: sandbox?.launcher ?? EngineSandbox.launcher)
                    return version(of: program.lastPathComponent, output: output.text)
                })
        }
    }

    // MARK: Adlar ve adresler

    /// Motorla birlikte değişen programlar (`Contents/MacOS`); kaynaktan derlenmeyen motorda boş.
    public static func programs(for kind: EngineKind) -> [String] {
        switch kind {
        case .aria2: ["aria2c"]
        case .transmission: ["transmission-daemon", "transmission-create"]
        case .rclone: []
        }
    }

    public static func isBuiltFromSource(_ kind: EngineKind) -> Bool { !programs(for: kind).isEmpty }

    static func scriptName(for kind: EngineKind) -> String { "build-\(kind.rawValue).sh" }
    /// aria2'nin sürüm etiketleri "release-1.37.0", Transmission'ınkiler "4.1.5" biçimindedir.
    static func tag(_ kind: EngineKind, version: String) -> String { kind == .aria2 ? "release-" + version : version }
    static func tarballName(_ kind: EngineKind, version: String) -> String { "\(kind.rawValue)-\(version).tar.xz" }

    static func tarballURL(_ kind: EngineKind, version: String) -> URL? {
        let repository = EngineUpdateChecker.repository(for: kind)
        return URL(string: "https://github.com/\(repository)/releases/download/\(tag(kind, version: version))/\(tarballName(kind, version: version))")
    }

    static func releaseURL(_ kind: EngineKind, version: String) -> URL? {
        URL(string: "https://api.github.com/repos/\(EngineUpdateChecker.repository(for: kind))/releases/tags/\(tag(kind, version: version))")
    }

    /// Derleme betiklerinde sabitlenmiş sürümlerin kaynak paketi özetleri (aria2 1.37.0, GitHub'ın dosya özeti
    /// yayımlamaya başlamasından öncedir: sürüm yanıtında özeti yoktur).
    static func pinnedDigest(_ kind: EngineKind, version: String) -> String? {
        switch (kind, version) {
        case (.aria2, "1.37.0"): "60a420ad7085eb616cb6e2bdf0a7206d68ff3d37fb5a956dc44242eb2f79b66b"
        case (.transmission, "4.1.5"): "187b86e72850fad36d0cc29ec8a7e7983668c497c674c09247be881efe386105"
        default: nil
        }
    }

    /// Betiğin argümanları: hepsi uygulamanın kurduğu değerlerdir (rakam ve noktadan oluşan sürüm, 64 onaltılık
    /// basamaklı özet, uygulamanın oluşturduğu yollar); kabuk yorumundan geçmezler (`/bin/bash <betik> <argümanlar>`).
    static func arguments(_ kind: EngineKind, version: String, digest: String, tarball: URL, destination: URL, tools: Tools) -> [String] {
        var arguments = ["--version", version, "--sha256", digest, "--tarball", tarball.path, "--dest", destination.path]
        if kind == .transmission, let cmake = tools.cmake { arguments += ["--cmake", cmake.path] }
        return arguments
    }

    /// `<program> --version` çıktısındaki sürüm ("aria2 version 1.37.0", "transmission-daemon 4.1.5 (…)").
    static func version(of program: String, output: String) -> String? {
        if program == "aria2c" { return EngineLocator.parseVersion(.aria2, output: output) }
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count >= 2, words[0] == program, words[1].first?.isNumber == true { return String(words[1]) }
        }
        return nil
    }

    // MARK: Kurulum

    /// Motorun bu sürümünü kaynaktan derleyip uygulama paketine kurar. Herhangi bir denetim tutmazsa paket değişmez ve
    /// çalışma klasörü silinir.
    /// - Parameters:
    ///   - version: Ön eksiz sürüm ("4.1.5").
    ///   - bundle: Çalışan uygulamanın paketi; nil: kurulmaz (`bundleRefused(.notAnApp)`).
    ///   - scripts: Derleme betiklerinin klasörü; nil: paketin `Contents/Resources/EngineBuild` klasörü.
    ///   - workRoot: Çalışma klasörünün açılacağı yer (boşluksuz bir yol: derleme araçları boşluklu yollarda tökezler).
    public static func install(_ kind: EngineKind, version: String, bundle: URL?, scripts: URL? = nil,
                               workRoot: URL = FileManager.default.temporaryDirectory, steps: Steps,
                               codesign: @escaping EngineBundleInstaller.Codesign = EngineBundleInstaller.liveCodesign) async throws -> Installed {
        typealias InstallError = RcloneUpdateInstaller.InstallError
        let names = programs(for: kind)
        guard !names.isEmpty else { throw BuildError.unsupportedEngine }
        guard RcloneUpdateInstaller.isPlainVersion(version), let tarballURL = tarballURL(kind, version: version),
              let releaseURL = releaseURL(kind, version: version) else { throw InstallError.invalidVersion }
        let fm = FileManager.default

        // 1. Paket yerinde güncellenebilmeli: yoksa hiçbir şey indirilmez ve derlenmez.
        guard let bundle else { throw BuildError.bundleRefused(.notAnApp) }
        if let refusal = await EngineBundleInstaller.refusal(bundle: bundle, engines: names, codesign: codesign) {
            throw BuildError.bundleRefused(refusal)
        }

        // 2. Betikler (paketin imzalı kaynakları) ve araçlar.
        let scripts = scripts ?? bundle.appendingPathComponent("Contents/Resources/\(scriptsFolderName)", isDirectory: true)
        let script = scripts.appendingPathComponent(scriptName(for: kind))
        guard [script, scripts.appendingPathComponent(commonScriptName)].allSatisfy({ isPlainFile($0) }) else { throw BuildError.scriptsMissing }
        let tools = try await steps.tools(kind)

        // 3. Kaynak paketinin özeti: GitHub'ın sürüm dosyası özeti; betikte sabitlenmiş sürümde sabit özet (GitHub da
        //    yayımlıyorsa ikisi aynı olmalı). Özet yoksa kurulmaz.
        let tarball = tarballName(kind, version: version)
        let pinned = pinnedDigest(kind, version: version)
        var asset: (digest: String?, apiURL: URL?)?
        do {
            var request = URLRequest(url: releaseURL, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let release = try await RcloneUpdateInstaller.withFallback(request, fallback: nil) { request in
                let (data, status) = try await steps.data(request)
                guard data.count <= RcloneUpdateInstaller.maxTextBytes else { throw InstallError.tooLarge }
                return (data, status)
            }
            asset = RcloneUpdateInstaller.asset(named: tarball, in: release, repository: EngineUpdateChecker.repository(for: kind))
        } catch {
            // Sabit özet varken sürüm yanıtı gerekmez (yalnızca yedek indirme adresini verirdi).
            if pinned == nil { throw error }
        }
        if let pinned, let published = asset?.digest, pinned != published { throw InstallError.digestMismatch }
        guard let digest = pinned ?? asset?.digest else { throw InstallError.digestMissing }

        // 4. Kaynak paketi: boyutu sınırlı, özeti beklenenle aynı.
        try Task.checkCancellation()
        let downloaded = try await RcloneUpdateInstaller.withFallback(URLRequest(url: tarballURL, timeoutInterval: 300),
                                                                      fallback: asset?.apiURL) { request in
            let (file, status) = try await steps.download(request)
            if !(200..<300).contains(status) { try? fm.removeItem(at: file) }
            return (file, status)
        }
        defer { try? fm.removeItem(at: downloaded) }
        let size = (try? fm.attributesOfItem(atPath: downloaded.path)[.size] as? NSNumber)?.int64Value ?? .max
        guard size <= maxTarballBytes else { throw InstallError.tooLarge }
        guard try UpdateChecksums.sha256(of: downloaded) == digest else { throw InstallError.digestMismatch }

        // 5. Çalışma klasörü: kaynak paketi, betiğin geçici dosyaları, çıktısı ve önceki programların yedeği.
        let work = workRoot.appendingPathComponent("descarcator-engine-build-\(UUID().uuidString)", isDirectory: true)
        let destination = work.appendingPathComponent("out", isDirectory: true)
        let source = work.appendingPathComponent(tarball)
        do {
            for folder in [work, destination, work.appendingPathComponent("tmp"), work.appendingPathComponent("home")] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try fm.copyItem(at: downloaded, to: source)
        } catch {
            try? fm.removeItem(at: work)
            throw InstallError.installFailed(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: work) }

        // 6. Derleme (ağsız: paket elde, özet betiğe verilir ve betik onu yeniden denetler).
        try Task.checkCancellation()
        let output = try await steps.build(script, arguments(kind, version: version, digest: digest, tarball: source,
                                                             destination: destination, tools: tools), work)
        try Task.checkCancellation()
        guard output.exitCode == 0 else { throw BuildError.buildFailed(OneShot.lastLines(output.text, limit: 12)) }

        // 7. Çıkan her program bu Mac'in programı mı ve beklenen sürümü bildiriyor mu.
        var built: [(name: String, file: URL)] = []
        for name in names {
            let file = destination.appendingPathComponent(name)
            guard RcloneUpdateInstaller.isThinArm64Program(file) else { throw InstallError.notArm64Program }
            guard chmod(file.path, 0o755) == 0 else { throw InstallError.installFailed(String(cString: strerror(errno))) }
            let reported = (try? await steps.reportedVersion(file)) ?? nil
            guard reported == version else { throw InstallError.versionMismatch(found: reported ?? "") }
            built.append((name, file))
        }

        // 8. Paket: programlar birlikte yerine konur, paket bir kez imzalanır ve doğrulanır; tutmazsa hepsi geri alınır.
        try Task.checkCancellation()
        var note: (name: String, text: String)?
        if let text = try? String(contentsOf: destination.appendingPathComponent("SOURCE.txt"), encoding: .utf8), !text.isEmpty {
            note = (kind.sourceFileName, text + "installed_by=in-app engine update (built from source on this Mac)\n")
        }
        let targets = try await EngineBundleInstaller.replace(programs: built, in: bundle, backupDirectory: work, sourceNote: note,
                                                              codesign: codesign)
        return Installed(kind: kind, version: version, programs: targets)
    }

    /// Düz dosya mı (sembolik bağ ya da klasör değil).
    private static func isPlainFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
}

/// Kaynaktan derleme için gereken araçlar: Xcode ya da Komut Satırı Araçları; Transmission için ayrıca cmake.
public enum EngineBuildTools {
    /// cmake'in arandığı yerler (Homebrew arm64, Homebrew Intel / elle kurulum, cmake.org'un uygulaması). Kullanıcının
    /// PATH'ine bakılmaz: Finder'dan açılan uygulamanın PATH'i kabuktakiyle aynı değildir.
    public static let cmakeCandidates = ["/opt/homebrew/bin/cmake", "/usr/local/bin/cmake", "/Applications/CMake.app/Contents/bin/cmake"]

    public static func cmake(candidates: [String] = cmakeCandidates) -> URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Derleyici ve make var mı. Önce `xcode-select -p` sorulur: araçlar kurulu değilken `/usr/bin` altındaki araç
    /// vekilleri (xcrun, clang, make) macOS'un kurulum penceresini açar, `xcode-select -p` açmaz.
    public static func hasDeveloperTools() async -> Bool {
        guard let selected = try? await OneShot.run(URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["-p"], timeout: 20),
              selected.exitCode == 0 else { return false }
        let directory = selected.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var isDirectory: ObjCBool = false
        guard directory.hasPrefix("/"), FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        for tool in ["clang", "make"] {
            guard let found = try? await OneShot.run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: ["--find", tool], timeout: 60),
                  found.exitCode == 0 else { return false }
        }
        return true
    }

    public static func find(for kind: EngineKind) async throws -> EngineSourceInstaller.Tools {
        guard await hasDeveloperTools() else { throw EngineSourceInstaller.BuildError.missingTool(.developerTools) }
        guard kind == .transmission else { return EngineSourceInstaller.Tools() }
        guard let cmake = cmake() else { throw EngineSourceInstaller.BuildError.missingTool(.cmake) }
        return EngineSourceInstaller.Tools(cmake: cmake)
    }
}

/// Derleme betiğini çalıştıran süreç. Dakikalarca sürer ve onlarca alt süreç başlatır (make, clang): kendi süreç
/// grubunda başlatılır ki iptalde ve uygulama kapanırken grubun tamamı durdurulabilsin. Çıktısı çalışma klasöründeki bir
/// dosyaya yazılır; yalnızca son satırları döner.
public enum EngineBuildProcess {
    static let logName = "build.log"

    /// Derlemenin kum havuzu profili: ağ yok; yalnızca çalışma klasörüne (ve aygıt dosyalarına) yazılır. Okuma ve
    /// program çalıştırma kısıtlanmaz: derleyici, SDK ve cmake sistemin ve kullanıcının kurduğu yerlerdedir.
    static func profile(work: URL) -> String {
        func real(_ path: String) -> String {
            guard let pointer = realpath(path, nil) else { return path }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        // xcrun bulduğu araçların yerini kullanıcının geçici klasöründeki `xcrun_db-…` dosyalarına yazar (TMPDIR'e
        // bakmaz); yalnızca o dosyalara izin verilir.
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let userTemp = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 ? real(String(cString: buffer)) : ""
        let xcrunCache = userTemp.isEmpty ? "" : " (regex #\"^\(EngineSandbox.regexEscaped(userTemp))/*xcrun_db\")"
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath \(EngineSandbox.quoted(real(work.path)))) (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper") (regex #"^/dev/fd/")\(xcrunCache))
        """
    }

    /// Betiğin ortamı: kullanıcının kabuk ortamından hiçbir şey geçmez; ev ve geçici klasör çalışma klasörünün içindedir.
    static func environment(work: URL) -> [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "LANG": "C",
         "HOME": work.appendingPathComponent("home").path, "TMPDIR": work.appendingPathComponent("tmp").path]
    }

    /// - Parameters:
    ///   - launcher: `sandbox-exec`; nil: kum havuzu olmadan.
    ///   - shell: Betiği çalıştıran kabuk.
    /// - Returns: Çıkış kodu (sinyalle sonlandıysa 128 + sinyal) ve çıktının son satırları.
    public static func run(script: URL, arguments: [String], work: URL, launcher: URL?,
                           timeout: TimeInterval = EngineSourceInstaller.buildTimeout,
                           gracePeriod: TimeInterval = EngineProcess.terminateGracePeriod,
                           shell: URL = URL(fileURLWithPath: "/bin/bash")) async throws -> OneShot.Output {
        var command = [shell.path, script.path] + arguments
        if let launcher {
            guard FileManager.default.isExecutableFile(atPath: launcher.path) else { throw EngineError.sandboxUnavailable }
            command = [launcher.path, "-p", profile(work: work)] + command
        }
        let log = work.appendingPathComponent(logName)
        let pid = try spawn(command, environment: environment(work: work), directory: work, log: log)
        ChildProcessGuard.register(pid, name: script.lastPathComponent)
        defer { ChildProcessGuard.unregister(pid) }

        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        var timedOut = false
        var reaped = false
        await withTaskCancellationHandler {
            var killAt: Date?
            while true {
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid { reaped = true }
                if result == pid || (result == -1 && errno != EINTR) { break }
                if killAt == nil, Date() > deadline {
                    timedOut = true
                    killpg(pid, SIGTERM)
                    killAt = Date().addingTimeInterval(gracePeriod)
                }
                if Task.isCancelled, killAt == nil { killAt = Date().addingTimeInterval(gracePeriod) }
                if let killAt, Date() >= killAt { killpg(pid, SIGKILL) }
                // İptal edilmiş görevde `Task.sleep` hemen döner: bekleme ayrı bir görevde yapılır.
                await Task.detached { try? await Task.sleep(for: .milliseconds(100)) }.value
            }
        } onCancel: {
            killpg(pid, SIGTERM)
        }
        // Betik öldüyse de gruptan kalan olmasın (make'in başlattığı derleyiciler).
        killpg(pid, SIGKILL)
        if Task.isCancelled { throw CancellationError() }
        let text = tail(of: log)
        if timedOut { throw EngineError.notResponding(OneShot.lastLines(text)) }
        // Çıkış durumu okunamadıysa (süreç başka bir yerde toplandı) başarı sayılmaz.
        let code: Int32 = !reaped ? -1 : status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        let failure = text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("sandbox-exec:") }.joined(separator: "\n")
        if launcher != nil, code == 65 || code == 71, !failure.isEmpty { throw EngineError.sandboxFailed(failure) }
        return OneShot.Output(exitCode: code, text: text)
    }

    /// Çıktı dosyasının son kısmı (en çok 16 KiB).
    static func tail(of log: URL, limit: Int = 16 << 10) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(limit) ? size - UInt64(limit) : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    /// Komutu kendi süreç grubunda başlatır: girdi `/dev/null`, çıktı ve hata `log` dosyası, çalışma klasörü `directory`.
    private static func spawn(_ command: [String], environment: [String: String], directory: URL, log: URL) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        posix_spawn_file_actions_addchdir(&actions, directory.path)
        // Yeni süreç grubu (kimliği sürecin kimliği) ve yalnızca 0, 1, 2 açık: uygulamanın başka dosyaları geçmez.
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, command[0], &actions, &attributes, &argv, &envp)
        guard result == 0 else { throw EngineError.launchFailed(String(cString: strerror(result))) }
        return pid
    }
}
