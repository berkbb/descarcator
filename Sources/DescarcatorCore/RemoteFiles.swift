// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Uzak öğelerdeki işlemlerin hataları.
public enum RemoteFileError: Error, Equatable, Sendable {
    /// Hedefte aynı adlı öğe var (üzerine yazılmaz).
    case exists(String)
    /// Öğe izin verilen boyuttan büyük (Hızlı Bakış).
    case tooLarge(Int64)
    /// Ad boş, "." ya da ".." veya "/" içeriyor.
    case invalidName
    /// Ad denetim karakteri içeriyor (NUL, satır sonu, sekme, U+007F, U+0085, U+202E gibi; madde 93).
    case controlCharacters
}

/// Uzak dosya işlemleri: tek öğenin bilgisi, sunucuda yeniden adlandırma, taşıma ve kopyalama, boş dosya, tek dosyanın
/// indirilmesi ve üzerine yazılarak yüklenmesi.
///
/// rclone, değişiklik zamanı ve özeti olmayan arka uçlarda (FTP) aynı boyutlu iki dosyayı aynı sayar: `operations/copyfile`
/// böyle bir hedefi atlar (düzenlenen dosya yüklenmez), `operations/movefile` ise kaynağı siler (denendi, rclone
/// v1.75.2 ve `rclone serve ftp`). Bu yüzden taşıma ve kopyalama yalnızca boş bir ada yapılır; bilerek üzerine yazan
/// yüklemeler `IgnoreTimes` ile gönderilir.
extension RcloneClient {
    /// Öğenin bilgisi (`operations/stat`); yoksa nil.
    public func stat(_ remote: RemoteConnection, path: String) async throws -> RemoteEntry? {
        let result = try await call("operations/stat", ["fs": .string(remote.fs), "remote": .string(RemotePath.normalized(path))],
                                    timeout: 120)
        guard let item = result["item"], item.object != nil else { return nil }
        return Self.entry(item)
    }

    /// Süren işin ilerlemesi bu arayla okunur (`runJobStatus(watch:)`).
    static let watchInterval: Duration = .seconds(1)

    /// İşi arka planda başlatır (`_async`) ve bitene kadar bekler: uzun kopyalar HTTP zaman aşımına takılmaz. Görev iptal
    /// edilirse iş durdurulur.
    /// - Returns: İş kimliği.
    @discardableResult
    public func runJob(_ path: String, _ parameters: [String: JSONValue], poll: Duration = .milliseconds(150),
                       watch: (@Sendable (Int) async -> Void)? = nil) async throws -> Int {
        let (id, status) = try await runJobStatus(path, parameters, poll: poll, watch: watch)
        guard status.success else { throw RPCError.engine(status.error ?? "") }
        return id
    }

    /// `runJob` gibi, ama başarısız iş de hata atmadan döner: iş kimliği ve son durumu (sonucuyla birlikte). Görev iptal
    /// edilirse iş durdurulur ve `CancellationError` atılır.
    /// - Parameter watch: İş sürerken yaklaşık `watchInterval` arayla ve iş bitince bir kez iş kimliğiyle çağrılır (madde
    ///   534: ilerlemeyi okuyan; ör. `stats(job:)`).
    public func runJobStatus(_ path: String, _ parameters: [String: JSONValue], poll: Duration = .milliseconds(150),
                             watch: (@Sendable (Int) async -> Void)? = nil) async throws -> (id: Int, status: JobStatus) {
        var parameters = parameters
        parameters["_async"] = true
        // Madde 531: iş, FTP sunucusunun bağlantı kuyruğundaki yerini bitene kadar tutar.
        return try await queued(ServerRequest(path: path, parameters: .object(parameters))) {
            guard let id = try await call(path, .object(parameters))["jobid"]?.int else { throw RPCError.invalidResponse }
            do {
                var watched = ContinuousClock.now
                while true {
                    try Task.checkCancellation()
                    let status = try await jobStatus(id)
                    if status.finished {
                        await watch?(id)
                        return (id, status)
                    }
                    if let watch, ContinuousClock.now - watched >= Self.watchInterval {
                        await watch(id)
                        watched = .now
                    }
                    try await Task.sleep(for: poll)
                }
            } catch is CancellationError {
                try? await stopJob(id)
                throw CancellationError()
            }
        }
    }

    /// Hedef adın boş olduğunu denetler. Bulunan öğe kaynağın kendisiyse ve sunucu onu kendi adıyla bildirdiyse kabul edilir;
    /// macOS'teki yerel klasör "B.txt" sorulunca "b.txt"yi sorulan adla bildirir (yalnızca harfleri değişen ad: `changeCase`).
    /// - Parameter folderKeepsCase: Madde 340: hedef klasör büyük küçük harfi ayıran bir birimdedir (yerel bağlantı, birimin
    ///   `pathconf` yanıtı). rclone'un yerel arka ucu macOS'te `operations/stat`'ta harf ayrımsız arar ve orada "B.txt"
    ///   sorulunca "b.txt"yi kendi adıyla verir (tam ad varsa onu verir; rclone v1.75.2). Aynı klasörde adı istenen addan
    ///   yalnızca harfleriyle ayrılan sonuç boş sayılır: birim iki adı da tutar ve rclone hedefi tam adla arar.
    func requireFree(_ remote: RemoteConnection, _ path: String, except source: String? = nil,
                     folderKeepsCase: Bool = false) async throws {
        guard let existing = try await stat(remote, path: path) else { return }
        if let source, RemotePath.normalized(existing.path) == RemotePath.normalized(source) { return }
        let name = RemotePath.lastComponent(path)
        let found = RemotePath.lastComponent(existing.path)
        if folderKeepsCase, found != name, UniqueName.caseFolded(found) == UniqueName.caseFolded(name),
           RemotePath.parent(existing.path) == RemotePath.parent(RemotePath.normalized(path)) { return }
        throw RemoteFileError.exists(name)
    }

    /// Öğeyi aynı bağlantıda taşır ya da adını değiştirir (dosyada `operations/movefile`, klasörde `sync/move`; destekleyen
    /// arka uçlarda sunucuda). Hedef boş olmalıdır.
    /// - Parameter folderKeepsCase: Hedef klasör büyük küçük harfi ayıran yerel bir birimde (madde 340, `requireFree`).
    public func move(_ remote: RemoteConnection, from source: String, to destination: String, isDirectory: Bool,
                     folderKeepsCase: Bool = false) async throws {
        let source = RemotePath.normalized(source)
        let destination = RemotePath.normalized(destination)
        guard !source.isEmpty, !destination.isEmpty, source != destination else { throw RemoteFileError.invalidName }
        try await requireFree(remote, destination, except: source, folderKeepsCase: folderKeepsCase)
        if isDirectory {
            try await runJob("sync/move", ["srcFs": .string(remote.fs + source), "dstFs": .string(remote.fs + destination),
                                           "createEmptySrcDirs": true, "deleteEmptySrcDirs": true])
        } else {
            try await runJob("operations/movefile", [
                "srcFs": .string(remote.fs), "srcRemote": .string(source), "dstFs": .string(remote.fs), "dstRemote": .string(destination),
            ])
        }
    }

    /// Yalnızca harfleri değişen ad (madde 149: "b.txt" → "B.txt"), büyük küçük harf ayrımsız sunucularda: öğe önce aynı
    /// klasörde boş bir geçici ada (".b.txt.descarcator-rename-<uuid>"), sonra yeni adına taşınır; iki adım da `move`
    /// gibi boş ad ister. Doğrudan taşıma güvenilmez (rclone v1.75.2, APFS üzerinde `alias`): `operations/stat` "B.txt"
    /// sorulunca "b.txt"yi bulur, `sync/move` "Docs" → "docs"yi örtüşen uzaklar diye reddeder ve `operations/movefile` kendi
    /// geçici adını yalnızca arka uç `CaseInsensitive` dediğinde kullanır; demeyen arka uçta hedefi kaynağın kendisi sayıp
    /// "değişmemiş" diye kaynağı siler (`case_sensitive = true` yerel uzakta APFS klasörü boş kaldı). İkinci adım başarısız
    /// olursa öğe eski adına döndürülür; o da olmazsa geçici adıyla klasörde kalır.
    public func changeCase(_ remote: RemoteConnection, from source: String, to destination: String, isDirectory: Bool) async throws {
        let source = RemotePath.normalized(source)
        let destination = RemotePath.normalized(destination)
        let folder = RemotePath.parent(source)
        guard !source.isEmpty, source != destination, RemotePath.parent(destination) == folder,
              UniqueName.caseFolded(source) == UniqueName.caseFolded(destination) else { throw RemoteFileError.invalidName }
        let stem = String(RemotePath.lastComponent(source).prefix(100))
        let temporary = RemotePath.join(folder, ".\(stem).descarcator-rename-\(UUID().uuidString)")
        try await move(remote, from: source, to: temporary, isDirectory: isDirectory)
        do {
            try await move(remote, from: temporary, to: destination, isDirectory: isDirectory)
        } catch {
            try? await move(remote, from: temporary, to: source, isDirectory: isDirectory)
            throw error
        }
    }

    /// Öğeyi aynı bağlantıda kopyalar (dosyada `operations/copyfile`, klasörde `sync/copy`; sunucuda kopyalayabilen arka
    /// uçlarda sunucuda, diğerlerinde indirip yükleyerek). Hedef boş olmalıdır.
    /// - Parameter folderKeepsCase: Hedef klasör büyük küçük harfi ayıran yerel bir birimde (madde 340, `requireFree`).
    public func copy(_ remote: RemoteConnection, from source: String, to destination: String, isDirectory: Bool,
                     folderKeepsCase: Bool = false) async throws {
        let source = RemotePath.normalized(source)
        let destination = RemotePath.normalized(destination)
        guard !source.isEmpty, !destination.isEmpty, source != destination else { throw RemoteFileError.invalidName }
        try await requireFree(remote, destination, folderKeepsCase: folderKeepsCase)
        if isDirectory {
            try await runJob("sync/copy", ["srcFs": .string(remote.fs + source), "dstFs": .string(remote.fs + destination),
                                           "createEmptySrcDirs": true])
        } else {
            try await runJob("operations/copyfile", [
                "srcFs": .string(remote.fs), "srcRemote": .string(source), "dstFs": .string(remote.fs), "dstRemote": .string(destination),
            ])
        }
    }

    /// Boş dosya oluşturur: `staging` klasöründeki 0 baytlık dosya yüklenir. Hedef boş olmalıdır.
    public func createEmptyFile(_ remote: RemoteConnection, path: String, staging: URL, folderKeepsCase: Bool = false) async throws {
        try await createFile(remote, path: path, contents: Data(), staging: staging, folderKeepsCase: folderKeepsCase)
    }

    /// Küçük bir dosya oluşturur (ör. eşitlemenin işaret dosyası): içerik `staging` klasöründe yazılıp yüklenir. Hedef
    /// boş olmalıdır.
    /// - Parameter folderKeepsCase: Hedef klasör büyük küçük harfi ayıran yerel bir birimde (madde 340, `requireFree`).
    public func createFile(_ remote: RemoteConnection, path: String, contents: Data, staging: URL,
                           folderKeepsCase: Bool = false) async throws {
        let path = RemotePath.normalized(path)
        let name = RemotePath.lastComponent(path)
        guard !name.isEmpty else { throw RemoteFileError.invalidName }
        try await requireFree(remote, path, folderKeepsCase: folderKeepsCase)
        try PrivateFiles.directory(staging)
        let empty = staging.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: empty.path, contents: contents, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: empty) }
        try await runJob("operations/copyfile", [
            "srcFs": .string(staging.path), "srcRemote": .string(empty.lastPathComponent),
            "dstFs": .string(remote.fs + RemotePath.parent(path)), "dstRemote": .string(name),
        ])
    }

    /// Tek uzak dosyayı yerel bir dosyaya indirir (yerel hedef yoksa). `maxBytes` verilirse rclone o kadar veriden sonra
    /// durur (`MaxTransfer`); boyutu bilinmeyen dosyalar da sınırı aşamaz.
    public func download(_ remote: RemoteConnection, path: String, to file: URL, maxBytes: Int64? = nil) async throws {
        guard !FileManager.default.fileExists(atPath: file.path) else { throw RemoteFileError.exists(file.lastPathComponent) }
        var parameters: [String: JSONValue] = [
            "srcFs": .string(remote.fs), "srcRemote": .string(RemotePath.normalized(path)),
            "dstFs": .string(file.deletingLastPathComponent().path), "dstRemote": .string(file.lastPathComponent),
        ]
        if let maxBytes { parameters["_config"] = ["MaxTransfer": .number(Double(maxBytes))] }
        try await runJob("operations/copyfile", parameters)
    }

    /// Yerel dosyayı uzak dosyanın üzerine yükler (kullanıcı bunu açıkça istedi ya da onayladı). Boyutlar aynı olsa da
    /// yüklenir (`IgnoreTimes`); `backup` verilirse eski dosya önceki sürüm olarak saklanır.
    public func replace(_ remote: RemoteConnection, path: String, with file: URL, backup: RemoteBackup?) async throws {
        let path = RemotePath.normalized(path)
        var config: [String: JSONValue] = ["IgnoreTimes": true]
        backup?.config.forEach { config[$0.key] = $0.value }
        try await runJob("operations/copyfile", [
            "srcFs": .string(file.deletingLastPathComponent().path), "srcRemote": .string(file.lastPathComponent),
            "dstFs": .string(remote.fs + RemotePath.parent(path)), "dstRemote": .string(RemotePath.lastComponent(path)),
            "_config": .object(config),
        ])
    }

    /// Çalışan bir klasör aktarımının dosyaları: biten (`core/transferred`) ve süren (`core/stats` → `transferring`)
    /// dosyalar, klasöre göre yollarıyla.
    public func files(job id: Int) async throws -> [TransferFile] {
        let group = JSONValue.object(["group": .string("job/\(id)")])
        async let finished = call("core/transferred", group)
        async let running = call("core/stats", group)
        var files: [String: TransferFile] = [:]
        var order: [String] = []
        func add(_ item: JSONValue, done: Bool) {
            guard let name = item["name"]?.string, !name.isEmpty else { return }
            let size = max(0, item["size"]?.int64 ?? 0)
            var completed = max(0, item["bytes"]?.int64 ?? 0)
            // Sunucuda kopyalanan dosyalarda "bytes" 0 kalır; hatasız biten dosya tamamlanmıştır.
            if done, (item["error"]?.string ?? "").isEmpty { completed = size }
            if files[name] == nil { order.append(name) }
            files[name] = TransferFile(path: name, length: size, completed: min(completed, size), isWanted: true)
        }
        let done = try await finished
        let current = try await running
        for item in done["transferred"]?.array ?? [] where item["what"]?.string != "checking" { add(item, done: true) }
        for item in current["transferring"]?.array ?? [] { add(item, done: false) }
        return order.compactMap { files[$0] }
    }
}

extension UniqueName {
    /// Alınmış adlar arasında boş ad: "rapor.pdf" alınmışsa "rapor 2.pdf" (Finder'daki gibi).
    /// - Parameter ignoringCase: "Rapor.pdf" alınmışsa "rapor.pdf" de alınmış sayılır (yüklemeler, madde 86: yerel diskler ve
    ///   çoğu bulut sunucusu büyük küçük harfi ayırmaz).
    public static func free(_ name: String, taken: Set<String>, ignoringCase: Bool = false) -> String {
        let safe = sanitized(name)
        let used = ignoringCase ? Set(taken.map(caseFolded)) : taken
        func isTaken(_ candidate: String) -> Bool { used.contains(ignoringCase ? caseFolded(candidate) : candidate) }
        if !isTaken(safe) { return safe }
        let ext = (safe as NSString).pathExtension
        let stem = ext.isEmpty || safe.hasPrefix(".") && !safe.dropFirst().contains(".") ? safe : (safe as NSString).deletingPathExtension
        let suffix = stem == safe ? "" : "." + ext
        for number in 2...10_000 {
            let candidate = "\(stem) \(number)\(suffix)"
            if !isTaken(candidate) { return candidate }
        }
        return "\(stem) \(UUID().uuidString)\(suffix)"
    }

    /// Büyük küçük harf ayrımsız karşılaştırmanın anahtarı (dile bağlı değil: Türkçe "I" da "i" olur, "ı" olmaz).
    public static func caseFolded(_ name: String) -> String { name.folding(options: [.caseInsensitive], locale: nil) }

    /// Kopya adı: "rapor.pdf" → "rapor kopya.pdf" (kopya sözcüğü dile göre verilir), alınmışsa "rapor kopya 2.pdf".
    public static func copyName(of name: String, word: String, taken: Set<String>) -> String {
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty || name.hasPrefix(".") && !name.dropFirst().contains(".") ? name : (name as NSString).deletingPathExtension
        let suffix = stem == name ? "" : "." + ext
        return free("\(stem) \(word)\(suffix)", taken: taken)
    }

    /// Kullanıcının yazdığı tek bileşenlik uzak ad geçerli mi ("/" yok, boş değil, "." ya da ".." değil, denetim karakteri
    /// yok).
    public static func isValidRemoteName(_ name: String) -> Bool { remoteNameProblem(name) == nil }

    /// Yazılan adın (baştaki ve sondaki boşluklar atılmış) sorunu; nil: ad kullanılabilir. Denetim karakterli ad ayrı bir
    /// iletiyle reddedilir (madde 93).
    public static func remoteNameProblem(_ name: String) -> RemoteFileError? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", !trimmed.contains("/"), trimmed.count <= 255 else { return .invalidName }
        return hasControlCharacters(trimmed) ? .controlCharacters : nil
    }

    /// Yazılan adlarda (ve sunucu yollarında) kabul edilmeyen karakterler var mı (madde 93): denetim karakterleri (Cc: NUL,
    /// satır sonu, sekme, U+007F, U+0080…U+009F ve U+0085), satır ve paragraf ayırıcıları (U+2028, U+2029) ve görünmez
    /// biçim denetimleri (Cf: U+202E gibi yön işaretleri, U+200B, U+FEFF, yumuşak tire, etiket karakterleri). NUL içeren
    /// bir ad Arhivar'ın motorunu çökertmişti; satır sonu ve yön işaretleri sunucuda adı başka gösterir. Emoji dizilerini
    /// ve bazı yazıları birleştiren U+200C ve U+200D kabul edilir (yazıyı yeniden sıralamaz, uzantı gizlemez).
    public static func hasControlCharacters(_ name: String) -> Bool {
        name.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: true
            case .format: !allowedJoiners.contains(scalar.value)
            default: false
            }
        }
    }

    /// Sıfır genişlikli birleştirici ve ayırıcı (U+200D, U+200C).
    static let allowedJoiners: Set<UInt32> = [0x200C, 0x200D]
}

/// Sunucunun adları nasıl karşılaştırdığı: `operations/fsinfo` → `Features.CaseInsensitive` (madde 136).
public enum RemoteNameCase: Equatable, Sendable {
    /// "Rapor.pdf" ile "rapor.pdf" iki ayrı öğedir (rclone v1.75.2: S3, WebDAV, HTTP, adları şifreleyen crypt, memory).
    case sensitive
    /// İkisi tek öğedir; birini yüklemek ötekinin içeriğini değiştirir (macOS'te yerel klasörler ve onlara giden alias,
    /// SMB, OneDrive, Dropbox, Box).
    case insensitive
    /// rclone yanıtında bu özellik yoktu.
    case unreported

    /// Yüklemelerde sunucudaki adlar büyük küçük harf ayrımsız karşılaştırılır. Yalnızca açık bir `false` ayrımlı sayılır:
    /// eksik ya da okunamayan yanıt güvenli taraftır (fazladan bir soru, hiçbir zaman sessizce üzerine yazma).
    public var ignoresCase: Bool { self != .sensitive }
}

/// `operations/fsinfo` yanıtındaki `Features`: açık olanlar (ör. `PublicLink`) ve ad karşılaştırması.
public struct RemoteFeatureSet: Equatable, Sendable {
    public var enabled: Set<String>
    public var nameCase: RemoteNameCase

    public init(enabled: Set<String> = [], nameCase: RemoteNameCase = .unreported) {
        self.enabled = enabled
        self.nameCase = nameCase
    }

    public init(fsinfo: JSONValue) {
        let features = fsinfo["Features"]?.object ?? [:]
        enabled = Set(features.compactMap { $0.value.bool == true ? $0.key : nil })
        // Yalnızca gerçek bir JSON mantık değeri (`JSONValue.bool` metni ve sayıyı da çevirirdi): "false" metni ya da 0
        // ayrımlı bir sunucu sayılmaz.
        switch features["CaseInsensitive"] {
        case .bool(true)?: nameCase = .insensitive
        case .bool(false)?: nameCase = .sensitive
        default: nameCase = .unreported
        }
    }
}

/// Madde 150: rclone'un yerel arka ucu `CaseInsensitive`'i birime göre değil işletim sistemine göre söyler (macOS'te her
/// zaman `true`; rclone v1.75.2, büyük küçük harf ayrımlı APFS disk görüntüsünde de `true` dedi, oysa `copyto Rapor.pdf`
/// "rapor.pdf"nin yanında iki dosya bıraktı). `local` ve yerel bir klasöre giden `alias` bağlantılarında klasörün birimi
/// kendi kuralını söyler.
public enum LocalFolderNameCase {
    /// `local` bağlantıların ve zinciri yerel bir klasörde biten `alias` bağlantılarının kök klasörleri (`config/dump`),
    /// bağlantı adına göre. crypt, union gibi arka uçlar, bağlantı dizgeleri ve okunamayan yollar listede yoktur (rclone'un
    /// yanıtı geçerli kalır).
    /// - Parameter workingDirectory: rclone'un çalışma klasörü: `local` bağlantının kökü ve göreli yollar ona göredir.
    public static func roots(from dump: JSONValue, workingDirectory: URL?) -> [String: String] {
        let sections = dump.object ?? [:]
        return sections.keys.reduce(into: [:]) { result, name in
            result[name] = root(of: name, in: sections, workingDirectory: workingDirectory, depth: 0)
        }
    }

    private static func root(of name: String, in sections: [String: JSONValue], workingDirectory: URL?, depth: Int) -> String? {
        guard depth < 16, let section = sections[name]?.object else { return nil }
        switch section["type"]?.string {
        case "local":
            return workingDirectory?.standardizedFileURL.path
        case "alias":
            guard let target = section["remote"]?.string?.trimmingCharacters(in: .whitespaces), !target.isEmpty else { return nil }
            // İki nokta üst üstesiz değer yerel yoldur (rclone `fspath.Parse`); "ad:yol" adlı bağlantının kökünün altıdır.
            guard !target.hasPrefix("/"), let colon = target.firstIndex(of: ":") else {
                return path(target, base: workingDirectory)
            }
            let remote = String(target[..<colon])
            let rest = String(target[target.index(after: colon)...])
            guard !remote.isEmpty, !remote.contains(","), let type = sections[remote]?["type"]?.string else { return nil }
            if type == "local" { return path(rest, base: workingDirectory) }
            guard let base = root(of: remote, in: sections, workingDirectory: workingDirectory, depth: depth + 1) else { return nil }
            // rclone `fspath.JoinRootPath`: alt yol her zaman köke eklenir.
            return URL(fileURLWithPath: (base as NSString).appendingPathComponent(rest)).standardizedFileURL.path
        default:
            return nil
        }
    }

    /// Mutlak yol ya da çalışma klasörüne göre göreli yol. rclone "~" ve ortam değişkenlerini açmaz: böyle değerler
    /// okunmaz.
    private static func path(_ text: String, base: URL?) -> String? {
        guard !text.hasPrefix("~"), !text.hasPrefix("$"), !text.contains("\n") else { return nil }
        if text.hasPrefix("/") { return URL(fileURLWithPath: text).standardizedFileURL.path }
        guard let base else { return nil }
        return URL(fileURLWithPath: (base.path as NSString).appendingPathComponent(text)).standardizedFileURL.path
    }

    /// Klasörün biriminin kuralı (`pathconf(_PC_CASE_SENSITIVE)`, sembolik bağlar izlenir). Klasör yoksa ya da birim
    /// söylemezse nil (rclone'un yanıtı geçerli kalır).
    public static func volumeRule(at path: String) -> RemoteNameCase? {
        switch pathconf(path, _PC_CASE_SENSITIVE) {
        case 1: .sensitive
        case 0: .insensitive
        default: nil
        }
    }
}

extension RcloneClient {
    /// Arka ucun özellikleri (`operations/fsinfo`).
    public func featureSet(_ remote: RemoteConnection) async throws -> RemoteFeatureSet {
        RemoteFeatureSet(fsinfo: try await call("operations/fsinfo", ["fs": .string(remote.fs)], timeout: 60))
    }
}

/// Bir uzak klasördeki öğeler, yüklenen bir adın sunucuda hangi öğeyle karşılaşacağına göre (madde 136): büyük küçük harf
/// ayrımsız sunucuda "Rapor.pdf" sunucudaki "rapor.pdf" ile karşılaşır.
public struct RemoteNameIndex: Sendable {
    public let ignoresCase: Bool
    /// Sunucudaki bütün adlar, olduğu gibi.
    public let names: Set<String>
    private let byKey: [String: RemoteEntry]

    public init(_ entries: [RemoteEntry], ignoringCase: Bool) {
        ignoresCase = ignoringCase
        names = Set(entries.map(\.name))
        byKey = Dictionary(entries.map { (ignoringCase ? UniqueName.caseFolded($0.name) : $0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Bu adla yüklenen öğenin karşılaşacağı sunucu öğesi.
    public func entry(named name: String) -> RemoteEntry? { byKey[ignoresCase ? UniqueName.caseFolded(name) : name] }
}
