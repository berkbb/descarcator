// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import DescarcatorShared
import Foundation

/// Dosya ya da klasörden .torrent oluşturma (madde 5). Paketteki `transmission-create` (Transmission 4.1.4'ün aracı,
/// `Scripts/build-transmission.sh` derler) ayrı bir süreç olarak, kendi kum havuzunda çalışır: yalnızca seçilen öğeyi
/// okuyabilir ve yalnızca uygulamanın özel hazırlık klasöründeki .torrent dosyasına (ve onun geçici kopyasına) yazabilir;
/// ağ, başka programlar ve kullanıcının öbür dosyaları kapalıdır.
///
/// İzleyici adresleri ve yorum komut satırına yazılmaz (özel izleyicilerin adresi bir parola anahtarı, "passkey",
/// taşır; komut satırı aynı Mac'teki başka kullanıcılara `ps` ile görünür): araç onları hiç görmez, uygulama oluşan
/// dosyanın üst düzey alanlarına ekler (`TorrentMetainfo.rewritingTopLevel`; bilgi sözlüğü ve özeti değişmez). Özel
/// torrent için araç en az bir izleyici ister; ona yer tutucu bir adres verilir ve sonra gerçek adreslerle değiştirilir.
///
/// transmission-create çıktıyı `<ad>.tmp.XXXXXX` adlı geçici dosyaya yazıp yeniden adlandırır; var olan bir dosyanın
/// üzerine yazardı. Bu yüzden önce hazırlık klasörüne yazar, uygulama dosyayı kullanıcının seçtiği yere taşır (Kaydet
/// panelinde değiştirme onaylandıysa eski dosya Çöp Sepeti'ne gider).
public struct TorrentCreation: Equatable, Sendable {
    public var source: URL
    /// Her satır bir izleyici (her biri ayrı katman).
    public var trackers: [String]
    public var comment: String
    public var isPrivate: Bool
    /// KiB; nil: Transmission'ın seçtiği (yaklaşık 1024 parça).
    public var pieceSizeKiB: Int?

    public init(source: URL, trackers: [String] = [], comment: String = "", isPrivate: Bool = false, pieceSizeKiB: Int? = nil) {
        self.source = source
        self.trackers = trackers
        self.comment = comment
        self.isPrivate = isPrivate
        self.pieceSizeKiB = pieceSizeKiB
    }

    /// Özel torrent için araca verilen ve sonra değiştirilen adres (hiçbir zaman duyurulmaz).
    public static let placeholderTracker = "http://127.0.0.1/descarcator-placeholder"
    /// Sunulan parça boyutları (KiB): 16 KiB … 16 MiB.
    public static let pieceSizesKiB = (4...14).map { 1 << $0 }

    /// Boş satırlar ve baştaki/sondaki boşluklar atılır; yalnızca http, https ve udp adresleri kalır.
    public var cleanTrackers: [String] {
        trackers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { line in
            guard let scheme = URL(string: line)?.scheme?.lowercased() else { return false }
            return ["http", "https", "udp"].contains(scheme)
        }
    }

    /// Özel torrent izleyicisiz olamaz.
    public var isValid: Bool { !isPrivate || !cleanTrackers.isEmpty }

    /// transmission-create'in argümanları: yalnızca yollar ve seçenekler; izleyici adresleri ve yorum yok.
    public func arguments(output: URL) -> [String] {
        var arguments = ["-o", output.path]
        if isPrivate { arguments += ["-p", "-t", Self.placeholderTracker] }
        if let pieceSizeKiB { arguments += ["-s", String(pieceSizeKiB)] }
        arguments.append(source.standardizedFileURL.path)
        return arguments
    }
}

public enum TorrentCreatorError: Error, Equatable {
    /// transmission-create bulunamadı (paket eksik ya da özel Transmission yolu kullanılıyor).
    case toolMissing
    /// Araç hata verdi; son satırları.
    case failed(String)
    case cancelled
    /// Madde 360: korunan öğeler dışarıda bırakılınca paylaşılacak hiçbir dosya kalmadı.
    case onlyProtectedItems
}

/// transmission-create'in kum havuzu: SBPL profili. Motorlarınkinden sıkıdır: okuma da yalnızca seçilen öğeye açıktır.
public enum CreatorSandbox {
    /// Kullanıcı verisinin bulunabileceği yerler: buralardan yalnızca seçilen öğe okunabilir. Sistem kitaplıkları
    /// (`/System`, `/usr/lib`) açıktır; meta veri (stat) her yerde okunabilir, içerik okunamaz.
    public static func deniedReadRoots(home: URL) -> [String] {
        EngineSandbox.unique([EngineSandbox.resolved(home).path, "/Users", "/Volumes", "/private/var/folders", "/private/tmp",
                              "/Library", "/opt", "/usr/local", "/Applications"])
    }

    /// - Parameters:
    ///   - tree: Madde 360: korunan öğeler dışarıda bırakılınca aracın okuduğu hazırlık ağacı (klasörler ve bağlantılar).
    ///   - leftOut: Dışarıda bırakılan öğelerin gerçek yolları: ağaçta onlara bağlantı yoktur, ikinci kat olarak içerikleri
    ///     de okunamaz (son eşleşen kural geçerlidir).
    public static func profileText(executable: URL, source: URL, output: URL, home: URL, tree: URL? = nil,
                                   leftOut: [String] = []) -> String {
        let tool = EngineSandbox.resolved(executable).path
        let item = EngineSandbox.resolved(source)
        let target = EngineSandbox.resolved(output).path
        let itemRule = EngineSandbox.isDirectory(item) ? "(subpath \(EngineSandbox.quoted(item.path)))" : "(literal \(EngineSandbox.quoted(item.path)))"
        let temporary = "^" + EngineSandbox.regexEscaped(target) + "\\.tmp\\.[^/]+$"
        let lines = [
            "(version 1)",
            ";; Descarcator torrent creator sandbox (generated; see TorrentCreator.swift). Last matching rule wins.",
            "(allow default)",
            ";; 1. No network: transmission-create only hashes local files.",
            "(deny network*)",
            ";; 2. Writes only to the .torrent target and its temporary copy.",
            "(deny file-write*)",
            "(allow file-write*",
            "    (subpath \"/dev\")",
            "    (literal \(EngineSandbox.quoted(target)))",
            "    (regex \(EngineSandbox.quoted(temporary))))",
            ";; 3. No file contents where user data lives, except the chosen item and the tool itself.",
            "(deny file-read-data",
        ] + deniedReadRoots(home: home).map { "    (subpath \(EngineSandbox.quoted($0)))" } + [
            "    )",
            "(allow file-read-data",
            "    \(itemRule)",
        ] + (tree.map { ["    (subpath \(EngineSandbox.quoted(EngineSandbox.resolved($0).path)))"] } ?? []) + [
            "    (literal \(EngineSandbox.quoted(tool))))",
        ] + (leftOut.isEmpty ? [] : [";; 3b. Protected items left out of the torrent stay unreadable (item 360)."]
            + ["(deny file-read-data"] + leftOut.map { "    (subpath \(EngineSandbox.quoted($0)))" } + ["    )"]) + [
            ";; 4. No other programs, documents, Apple events, launchd jobs or clipboard.",
            "(deny process-exec*)",
            "(allow process-exec (literal \(EngineSandbox.quoted(tool))))",
            "(deny lsopen)",
            "(deny appleevent-send)",
            "(deny job-creation)",
            "(deny mach-lookup",
            "    (global-name \"com.apple.coreservices.launchservicesd\")",
            "    (global-name \"com.apple.coreservices.appleevents\")",
            "    (global-name \"com.apple.pasteboard.1\"))",
        ]
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Madde 360: transmission-create bir öğeyi dışlayamaz; korunan öğeleri dışarıda bırakmak için araç kaynağın yerine özel bir
/// ağacı okur: gerçek klasörler ve izin verilen her dosya için kaynaktaki yerini gösteren mutlak bir sembolik bağlantı.
/// Dışarıda bırakılan öğelere (ve altlarına) hiçbir bağlantı kurulmaz. 4.1.4 bağlantıları izler ve dosyaların içeriği
/// aynıdır: bilgi özeti kaynağın gerçek bir kopyasından oluşturulanla aynı çıkar (domain wiki'de ölçüldü), bu yüzden torrent
/// kaynağın bulunduğu klasörden gönderilir. "." ile başlayan adlar (araç zaten okumaz) ve özel dosyalar atlanır; kaynaktaki
/// bir bağlantı kaynaktaki adını gösteren bir bağlantı olur (araç onu bugünkü gibi izler, kum havuzu bugünkü gibi karar verir).
public enum CreatorStaging {
    /// - Returns: Ağacın kökü (`tree/<kaynağın adı>`) ve kurulan bağlantı sayısı.
    public static func build(source: URL, leavingOut leftOut: [String], in tree: URL) throws -> (root: URL, links: Int) {
        let manager = FileManager.default
        let origin = EngineSandbox.resolved(source).path
        let excluded = Set(leftOut)
        try PrivateFiles.directory(tree)
        let root = tree.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        var links = 0
        func walk(_ relative: String) throws {
            let folder = relative.isEmpty ? origin : origin + "/" + relative
            guard let names = DirectoryEntries.names(atPath: folder) else { throw CocoaError(.fileReadNoPermission) }
            for name in names.sorted() where !name.hasPrefix(".") {
                let path = relative.isEmpty ? name : relative + "/" + name
                guard !excluded.contains(path) else { continue }
                var info = stat()
                guard lstat(folder + "/" + name, &info) == 0 else { continue }
                let target = root.path + "/" + path
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    try manager.createDirectory(atPath: target, withIntermediateDirectories: false)
                    try walk(path)
                case S_IFREG, S_IFLNK:
                    try manager.createSymbolicLink(atPath: target, withDestinationPath: folder + "/" + name)
                    links += 1
                default:
                    continue
                }
            }
        }
        try walk("")
        return (root, links)
    }
}

/// transmission-create'i çalıştırır ve ilerlemesini bildirir.
public enum TorrentCreator {
    /// Paketteki araç: Transmission'ın yanında (`Contents/MacOS` ya da geliştirmede `Vendor/transmission`).
    public static func locate(next daemon: URL?, bundle: Bundle = .main) -> URL? {
        let candidates = [
            daemon?.deletingLastPathComponent().appendingPathComponent("transmission-create"),
            bundle.bundleURL.appendingPathComponent("Contents/MacOS/transmission-create"),
            bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("transmission-create"),
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// "Piece 12/100 ..." satırından ilerleme.
    static func progress(in text: String) -> (done: Int, total: Int)? {
        guard let range = text.range(of: "Piece ", options: .backwards) else { return nil }
        let rest = text[range.upperBound...]
        let numbers = rest.prefix { $0.isNumber || $0 == "/" }.split(separator: "/")
        guard numbers.count == 2, let done = Int(numbers[0]), let total = Int(numbers[1]), total > 0 else { return nil }
        return (done, total)
    }

    /// Torrenti hazırlık klasöründe oluşturur, izleyicileri ve yorumu ekler ve dosyanın içeriğini döndürür.
    /// - Parameters:
    ///   - staging: Uygulamanın özel klasörü (0700, her oluşturmada yeni); çıktı `<staging>/<ad>.torrent`.
    ///   - sandbox: Profilin yazılacağı klasör ve korunan ev klasörü; nil: kum havuzu yok (Ayarlar'da Transmission için
    ///     kapatıldıysa).
    ///   - launcher: `sandbox-exec` (testler bulunmayan bir yol vererek kum havuzunun başlatılamadığı durumu dener).
    ///   - gracePeriod: İptalde SIGTERM'den sonra SIGKILL'e kadar beklenen süre (madde 92; motorlarınkiyle aynı).
    ///   - leavingOut: Madde 360: torrente girmeyecek korunan öğeler (kaynağa göre yollar). Boş değilse araç kaynağın
    ///     kendisini değil, `<staging>/tree/<kaynağın adı>` hazırlık ağacını okur (`CreatorStaging`).
    public static func create(_ creation: TorrentCreation, tool: URL, staging: URL, name: String,
                              sandbox: (profileDirectory: URL, home: URL)?, launcher: URL = EngineSandbox.launcher,
                              gracePeriod: TimeInterval = EngineProcess.terminateGracePeriod, leavingOut: [String] = [],
                              onProgress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Data {
        try PrivateFiles.directory(staging)
        let output = staging.appendingPathComponent(UniqueName.sanitized(name))
        var tree: URL?
        var toolCreation = creation
        if !leavingOut.isEmpty {
            let folder = staging.appendingPathComponent("tree", isDirectory: true)
            let built = try CreatorStaging.build(source: creation.source, leavingOut: leavingOut, in: folder)
            guard built.links > 0 else { throw TorrentCreatorError.onlyProtectedItems }
            tree = folder
            toolCreation.source = built.root
        }
        var executable = tool
        var arguments = toolCreation.arguments(output: output)
        if let sandbox {
            let profile = sandbox.profileDirectory.appendingPathComponent("transmission-create.sb")
            let root = EngineSandbox.resolved(creation.source).path
            try PrivateFiles.directory(sandbox.profileDirectory)
            try PrivateFiles.write(Data(CreatorSandbox.profileText(executable: tool, source: creation.source, output: output,
                                                                   home: sandbox.home, tree: tree,
                                                                   leftOut: leavingOut.map { root + "/" + $0 }).utf8), to: profile)
            executable = launcher
            arguments = ["-f", profile.path, tool.path] + arguments
        }
        let text = try await run(executable, arguments: arguments, gracePeriod: gracePeriod, onProgress: onProgress)
        guard let data = try? Data(contentsOf: output), !data.isEmpty else {
            throw TorrentCreatorError.failed(OneShot.lastLines(text))
        }
        let tiers = creation.cleanTrackers.map { [$0] }
        return try TorrentMetainfo.rewritingTopLevel(of: data, trackers: tiers, comment: creation.comment)
    }

    /// Aracı çalıştırır; görev iptal edilirse süreci durdurur: SIGTERM, `gracePeriod` içinde çıkmazsa SIGKILL (madde 92;
    /// okurken takılan bir araç, ör. yavaş ya da ölü bir birimde, iptali sonsuza dek bekletmesin). Süreç
    /// `ChildProcessGuard`'a kaydedilir.
    static func run(_ executable: URL, arguments: [String], gracePeriod: TimeInterval = EngineProcess.terminateGracePeriod,
                    onProgress: @escaping @Sendable (Int, Int) -> Void) async throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = EngineProcess.baseEnvironment()
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let collected = CreatorOutput()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            // Boş veri: borunun sonu. Çıktının tek okuyucusu budur; sonuç metni bu işaretten sonra kurulur.
            guard !data.isEmpty else { return collected.finish() }
            if let progress = progress(in: collected.append(data)) { onProgress(progress.done, progress.total) }
        }
        do { try process.run() } catch { throw EngineError.launchFailed(error.localizedDescription) }
        ChildProcessGuard.register(process.processIdentifier, name: "transmission-create")
        defer {
            ChildProcessGuard.unregister(process.processIdentifier)
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        await withTaskCancellationHandler {
            var killAt: Date?
            while process.isRunning {
                guard Task.isCancelled else {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                // İptal edilmiş görevde `Task.sleep` hemen döner: bekleme ayrı bir görevde yapılır (döngü boşa dönmesin).
                let now = Date()
                if let deadline = killAt {
                    if now >= deadline { kill(process.processIdentifier, SIGKILL) }
                } else {
                    killAt = now.addingTimeInterval(gracePeriod)
                }
                await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
            }
        } onCancel: {
            process.terminate()
        }
        // Boruyu ikinci bir okuyucu (`readToEnd()`) okumaz: son satırı `readabilityHandler` alırsa metinde yer almazdı ve
        // hata (ör. "sandbox-exec:") iletisiz kalırdı.
        await collected.waitUntilFinished(timeout: 2)
        let text = collected.text
        if Task.isCancelled { throw TorrentCreatorError.cancelled }
        guard process.terminationStatus == 0 else {
            if text.contains("sandbox-exec:") { throw EngineError.sandboxFailed(OneShot.lastLines(text)) }
            throw TorrentCreatorError.failed(OneShot.lastLines(text))
        }
        return text
    }
}

/// Aracın çıktısı (en çok 1 MiB tutulur).
final class CreatorOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var done = false

    /// Ekler ve şimdiye kadarki metnin son kısmını döndürür.
    func append(_ chunk: Data) -> String {
        lock.withLock {
            data.append(chunk)
            if data.count > OneShot.maxOutputBytes { data = data.suffix(OneShot.maxOutputBytes / 2) }
            return String(decoding: data.suffix(4096), as: UTF8.self)
        }
    }

    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }

    /// Borunun sonuna gelindi.
    func finish() { lock.withLock { done = true } }

    /// Borunun sonu okunana kadar bekler (en çok `timeout` saniye: boruyu açık tutan bir alt süreç sonsuza dek bekletmesin).
    func waitUntilFinished(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        // İptal edilmiş görevde `Task.sleep` hemen döner: bekleme ayrı bir görevde yapılır.
        while !lock.withLock({ done }), Date() < deadline { await Task.detached { try? await Task.sleep(for: .milliseconds(10)) }.value }
    }
}

/// Kaynağın dosyalarının boyutu ve değişiklik zamanı: oluşturmadan önce alınır, göndermeden önce yeniden alınır. Değişen
/// veri Transmission'a hiç verilmez: doğrulaması eksik çıkan torrentin dosyalarını Transmission ".part" olarak yeniden
/// adlandırır (`rename-partial-files`) ve başlatılırsa eşlerden gelen parçaları üzerlerine yazar.
public struct SourceSnapshot: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var size: Int64
        public var modified: Date?
    }

    public var entries: [String: Entry]

    /// En çok `limit` dosya okunur; daha fazlası varsa nil (karşılaştırma yapılamaz, gönderilmez).
    /// - Parameter leftOut: Madde 504: yalnızca torrente giren dosyalar karşılaştırılır. Dışarıda bırakılan korunan öğeler
    ///   (madde 360; kaynağa göre yollar) ve aracın hiç okumadığı "." ile başlayan adlar (ör. Finder'ın `.DS_Store`'u)
    ///   ve altları alınmaz: değişmeleri torrentin verisini değiştirmez.
    public static func take(_ source: URL, leavingOut leftOut: [String] = [], limit: Int = 200_000) -> SourceSnapshot? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        func entry(_ url: URL) -> Entry? {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return Entry(size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate)
        }
        let root = source.standardizedFileURL
        if let single = entry(root) { return SourceSnapshot(entries: [root.path: single]) }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return nil }
        let excluded = Set(leftOut)
        var entries: [String: Entry] = [:]
        for case let url as URL in enumerator {
            // Kaynağa göre yol: numaralandırıcının derinliği kadar son bileşen (kökün yazılışından bağımsız).
            let relative = url.pathComponents.suffix(enumerator.level).joined(separator: "/")
            if url.lastPathComponent.hasPrefix(".") || excluded.contains(relative) {
                enumerator.skipDescendants()
                continue
            }
            guard let value = entry(url) else { continue }
            entries[url.standardizedFileURL.path] = value
            if entries.count > limit { return nil }
        }
        return SourceSnapshot(entries: entries)
    }
}
