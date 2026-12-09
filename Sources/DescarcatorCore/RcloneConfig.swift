// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// rclone yapılandırma dosyasının durumu.
public enum RcloneConfigState: Equatable, Sendable {
    /// Dosya yok.
    case missing
    /// Dosya var ama bağlantı içermiyor (boş ya da yalnızca açıklama satırları).
    case empty
    /// Düz metin: parolalar yalnızca gizlenmiş (`obscure`), oturum açma belirteçleri açık.
    case plain
    /// rclone yapılandırma şifrelemesiyle şifrelenmiş ("RCLONE_ENCRYPT_V0:").
    case encrypted
}

public enum RcloneConfigError: Error, Equatable, Sendable {
    /// Yapılandırma şifreli ama parolası anahtar zincirinde yok.
    case passwordMissing
    /// Parola anahtar zincirine yazılamadı (`security` çıkış kodu).
    case keychainFailed(Int32)
    /// Parolada ASCII dışı ya da denetim karakteri var: `security -w` onu onaltılık yazar, rclone yanlış okur.
    case unsupportedPassword
    /// `rclone config encryption` başarısız oldu (rclone'un son satırları).
    case encryptionFailed(String)
}

/// rclone yapılandırma dosyası: durum ve yedek.
public enum RcloneConfigFile {
    /// rclone'un kuralı: boş olmayan ve açıklama olmayan ilk satır "RCLONE_ENCRYPT_V0:" ise dosya şifrelidir.
    public static func state(of url: URL) -> RcloneConfigState {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        // Okunamayan dosya düz metin sayılır: şifreleme denenirse rclone'un kendi hatası gösterilir.
        guard let data = try? Data(contentsOf: url) else { return .plain }
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.hasPrefix("#") || text.hasPrefix(";") { continue }
            return text.hasPrefix("RCLONE_ENCRYPT_V") ? .encrypted : .plain
        }
        return .empty
    }

    /// Dosyanın 0600 izinli kopyası, yalnızca sahibin girebildiği klasörde ("rclone 2026-10-24 13.47.05.conf").
    /// Var olan yedeklerin üzerine yazılmaz; yedek hiçbir zaman kendiliğinden silinmez.
    public static func backup(_ url: URL, into directory: URL, date: Date = Date()) throws -> URL {
        try PrivateFiles.directory(directory)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "conf" : url.pathExtension
        let target = UniqueName.available(for: "\(stem) \(formatter.string(from: date)).\(ext)", in: directory)
        try PrivateFiles.write(try Data(contentsOf: url), to: target)
        return target
    }
}

/// rclone yapılandırma parolası macOS anahtar zincirinde.
///
/// Öğe `/usr/bin/security` ile yazılır ve okunur: öğeyi oluşturan araç erişim listesinde güvenilir olduğundan rclone
/// (`--password-command`) ve Terminal sorusuz okur, uygulama güncellense de değişmez. Parola hiçbir komut satırında
/// görünmez: yazarken `security -i`'nin standart girdisine onaltılık (`-X`) verilir. Hesap adı yapılandırma dosyasının
/// yoludur; her dosyanın kendi parolası olur.
public struct RcloneKeychain: Sendable {
    public static let service = "com.babadogantech.descarcator.rclone-config"
    static let label = "Descarcator (rclone)"
    public static let tool = URL(fileURLWithPath: "/usr/bin/security")
    /// nil: varsayılan (giriş) anahtar zinciri. Testler geçici bir anahtar zinciri verir.
    public let keychain: URL?

    public init(keychain: URL? = nil) {
        self.keychain = keychain
    }

    static func account(for config: URL) -> String { config.path }

    /// Parolayı standart çıktıya yazan komut (rclone `--password-command`, Terminal'de `RCLONE_PASSWORD_COMMAND`).
    public func passwordCommand(for config: URL) -> [String] {
        var command = [Self.tool.path, "find-generic-password", "-s", Self.service, "-a", Self.account(for: config), "-w"]
        if let keychain { command.append(keychain.path) }
        return command
    }

    /// `--password-command` değeri: rclone boşlukla ayrılmış listeyi CSV kuralıyla okur (boşluk ya da tırnak içeren öğe
    /// tırnaklanır, içteki tırnak ikilenir).
    public func passwordCommandValue(for config: URL) -> String { Self.spaceSeparated(passwordCommand(for: config)) }

    static func spaceSeparated(_ words: [String]) -> String {
        words.map { word in
            guard word.isEmpty || word.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) else { return word }
            return "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        .joined(separator: " ")
    }

    /// Terminal'de aynı yapılandırmayı kullanmak için kabuk satırları (zsh/bash).
    /// - Parameter includeConfigPath: Varsayılan dışındaki dosyalar için `RCLONE_CONFIG` de verilir.
    public func terminalSetup(for config: URL, includeConfigPath: Bool) -> String {
        var lines: [String] = []
        if includeConfigPath { lines.append("export RCLONE_CONFIG=\(Self.shellQuoted(config.path))") }
        lines.append("export RCLONE_PASSWORD_COMMAND=\(Self.shellQuoted(passwordCommandValue(for: config)))")
        return lines.joined(separator: "\n")
    }

    static func shellQuoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// `security -i` satırındaki bir öğe: çift tırnak içinde, `\` ve `"` kaçışlı.
    static func interactiveQuoted(_ word: String) -> String {
        "\"" + word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func lookupArguments(for config: URL, revealing: Bool) -> [String] {
        var arguments = ["find-generic-password", "-s", Self.service, "-a", Self.account(for: config)]
        if revealing { arguments.append("-w") }
        if let keychain { arguments.append(keychain.path) }
        return arguments
    }

    /// Parola komutunun okuduğu anahtar zinciri dosyaları: rclone'un kum havuzu `~/Library/Keychains`'i yasaklar, yalnızca
    /// bunlara okuma izni verir. `security` öğeyi anahtar zinciri dosyasından kendisi okur (securityd yalnızca şifreyi
    /// çözer; bu Mac'te denendi): verilen anahtar zinciri, yoksa varsayılan (öğenin yazıldığı) anahtar zinciri ve
    /// giriş anahtar zinciri.
    public func keychainFiles(home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> [URL] {
        var files: [URL] = []
        if let keychain {
            files.append(keychain)
            files.append(URL(fileURLWithPath: keychain.path + "-db"))
        } else {
            if let output = try? await OneShot.run(Self.tool, arguments: ["default-keychain", "-d", "user"], timeout: 15),
               output.exitCode == 0, let path = Self.quotedPath(output.text) {
                files.append(URL(fileURLWithPath: path))
            }
            files.append(home.appendingPathComponent("Library/Keychains/login.keychain-db"))
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// `security default-keychain` çıktısındaki tırnaklı yol.
    static func quotedPath(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "\""), let end = text.lastIndex(of: "\""), start < end else { return nil }
        let path = String(text[text.index(after: start)..<end])
        return path.hasPrefix("/") ? path : nil
    }

    /// Anahtar zincirinde bu yapılandırmanın parolası var mı (parola okunmaz).
    public func hasPassword(for config: URL) async -> Bool {
        let output = try? await OneShot.run(Self.tool, arguments: lookupArguments(for: config, revealing: false), timeout: 60)
        return output?.exitCode == 0
    }

    /// `security -w` parolayı yalnızca yazdırılabilir ASCII ise olduğu gibi yazar; değilse onaltılık yazar.
    public static func isUsablePassword(_ password: String) -> Bool {
        !password.isEmpty && password.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
    }

    /// Parolayı yazar ya da değiştirir ve geri okuyarak doğrular (`security -i` her durumda 0 ile çıkar).
    public func store(_ password: String, for config: URL) async throws {
        guard Self.isUsablePassword(password) else { throw RcloneConfigError.unsupportedPassword }
        guard !config.path.contains(where: \.isNewline) else { throw RcloneConfigError.keychainFailed(-1) }
        let hex = Data(password.utf8).map { String(format: "%02x", $0) }.joined()
        var words = ["add-generic-password", "-U", "-s", Self.service, "-a", Self.account(for: config), "-l", Self.label, "-X", hex]
        if let keychain { words.append(keychain.path) }
        let line = words.map(Self.interactiveQuoted).joined(separator: " ") + "\n"
        let added = try await OneShot.run(Self.tool, arguments: ["-i"], timeout: 120, input: Data(line.utf8))
        let readBack = try? await OneShot.run(Self.tool, arguments: lookupArguments(for: config, revealing: true), timeout: 60)
        guard readBack?.exitCode == 0, readBack?.text.trimmingCharacters(in: .newlines) == password else {
            throw RcloneConfigError.keychainFailed(readBack?.exitCode ?? added.exitCode)
        }
    }

    /// Parola yoksa rastgele bir parola üretip yazar.
    public func ensurePassword(for config: URL) async throws {
        if await hasPassword(for: config) { return }
        try await store(Secret.token(bytes: 32), for: config)
    }
}

/// rclone yapılandırmasını anahtar zincirindeki parolayla şifreler ya da şifresini çözer (`rclone config encryption`).
/// `rclone rcd` aynı dosyayla çalışırken kullanılmaz.
public struct RcloneConfigVault: Sendable {
    public let executable: URL
    public let config: URL
    public let keychain: RcloneKeychain
    /// Madde 520 (b): verilirse rclone burada da kum havuzunda çalışır (ağ yok; yalnızca yapılandırma dosyasına ve yanındaki
    /// geçici adlara yazar, yalnızca parola komutunun anahtar zinciri dosyalarını okur, yalnızca `security`'yi çalıştırır).
    /// nil: rclone'un kum havuzu kapalı.
    public let sandbox: (home: URL, launcher: URL)?

    public init(executable: URL, config: URL, keychain: RcloneKeychain, sandbox: (home: URL, launcher: URL)? = nil) {
        self.executable = executable
        self.config = config
        self.keychain = keychain
        self.sandbox = sandbox
    }

    /// Şifreler (dosya yoksa şifreli boş bir dosya oluşturur). Düz metin dosya önce yedeklenir.
    /// - Returns: Yedeğin yeri; yedek gerekmediyse nil.
    @discardableResult
    public func encrypt(backupDirectory: URL) async throws -> URL? {
        let state = RcloneConfigFile.state(of: config)
        if state == .encrypted { return nil }
        var backup: URL?
        if state != .missing, (try? Data(contentsOf: config))?.isEmpty == false {
            backup = try RcloneConfigFile.backup(config, into: backupDirectory)
        }
        try await keychain.ensurePassword(for: config)
        // Parola yoksa rclone komutu bir kez, RCLONE_PASSWORD_CHANGE=1 ile çağırır ve dönen parolayla şifreler.
        try await run(["config", "encryption", "set"])
        guard RcloneConfigFile.state(of: config) == .encrypted else { throw RcloneConfigError.encryptionFailed("") }
        return backup
    }

    /// Şifreyi çözer: dosya yeniden düz metin olur (parolalar gizlenmiş, belirteçler açık). Parola anahtar zincirinde kalır.
    public func decrypt() async throws {
        guard RcloneConfigFile.state(of: config) == .encrypted else { return }
        guard await keychain.hasPassword(for: config) else { throw RcloneConfigError.passwordMissing }
        try await run(["config", "encryption", "remove"])
        guard RcloneConfigFile.state(of: config) != .encrypted else { throw RcloneConfigError.encryptionFailed("") }
    }

    private func run(_ arguments: [String]) async throws {
        var profile: EngineSandbox?
        if let sandbox {
            // Kum havuzundaki rclone yapılandırmanın klasörünü oluşturamaz (`RcloneService.start` ile aynı).
            let folder = config.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            profile = EngineSandbox.oneShot(executable: executable, helpers: [RcloneKeychain.tool], writableFiles: [config],
                                            home: sandbox.home, readableItems: await keychain.keychainFiles(home: sandbox.home))
        }
        let output = try await OneShot.run(executable, arguments: arguments + [
            "--config", config.path, "--password-command", keychain.passwordCommandValue(for: config), "--log-level", "NOTICE",
        ], timeout: 180, sandbox: profile, launcher: sandbox?.launcher ?? EngineSandbox.launcher)
        guard output.exitCode == 0 else { throw RcloneConfigError.encryptionFailed(OneShot.lastLines(output.text)) }
    }
}

/// Bir dosyayı ve klasörünü izler; değişince (art arda olaylar birleştirilerek) `onChange` çağrılır. rclone ve çoğu
/// düzenleyici dosyayı yeni bir dosya yazıp yeniden adlandırarak kaydeder: bu yüzden klasör de izlenir ve dosya izi her
/// olayda yeniden kurulur. Klasör henüz yoksa var olan en yakın üst klasör izlenir.
public final class FileChangeWatcher: @unchecked Sendable {
    public let url: URL
    private let debounce: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.babadogantech.descarcator.file-watcher")
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private var stopped = false

    public init(url: URL, debounce: TimeInterval = 0.4, onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit {
        for source in sources { source.cancel() }
    }

    public func start() { queue.async { self.rearm() } }

    public func stop() {
        queue.sync {
            stopped = true
            pending?.cancel()
            for source in sources { source.cancel() }
            sources = []
        }
    }

    private func rearm() {
        guard !stopped else { return }
        for source in sources { source.cancel() }
        sources = []
        var directory = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.path), directory.pathComponents.count > 1 {
            directory = directory.deletingLastPathComponent()
        }
        watch(directory, events: .write)
        watch(url, events: [.write, .extend, .delete, .rename])
    }

    private func watch(_ target: URL, events: DispatchSource.FileSystemEvent) {
        let descriptor = open(target.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler { [weak self] in self?.changed() }
        source.setCancelHandler { close(descriptor) }
        sources.append(source)
        source.resume()
    }

    private func changed() {
        guard !stopped else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.rearm()
            self.onChange()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
