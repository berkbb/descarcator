// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

// MARK: - Ayrıntılı motor günlüğü (madde 51)

/// Motor çıktısından gizli bilgileri siler (redline 5). Her satır diske, son çıktı satırlarına ve İleti Günlüğü'ne
/// yazılmadan önce buradan geçer.
///
/// Ayrıntılı düzeyde motorlar şunları yazar (paketteki motorlarla görüldü, 2026-10-27):
/// - aria2 1.37.0 `log-level=debug`: indirme adresleri (`kullanıcı:parola@`, sorgu dizesindeki anahtarlar ve imzalar),
///   gönderilen HTTP başlıkları (`Authorization` ve `Cookie`yi aria2 `<snip>` yapar, `X-Api-Key` gibi diğerlerini yazar),
///   GET ile gelen RPC isteklerinin `params=` değeri (base64, `token:<gizli>` içerir);
/// - transmission-daemon 4.1.4 `debug`: RPC parolasının tuzlu özeti ("setting our salted password to '…'"); `trace`
///   düzeyinde izleyici adreslerinin tamamı (yolda ve sorguda passkey) — uygulama `trace` kullanmaz, satırlar yine silinir;
/// - rclone v1.75.2 `DEBUG`: `RCLONE_RC_PASS` değeri, her rc çağrısının parametreleri ve yanıtı (`config/create`'e giden
///   düz parolalar, `config/dump`'taki gizlenmiş parolalar, OAuth belirteçleri, S3 anahtarları, `core/obscure`'un girdisi,
///   `options/set` ile verilen parolalı vekil sunucu), imzalı ya da belirteçli adresler.
/// İzleyici adresleri anahtarın biçimine bakılmadan gizlenir (`maskTrackerAddresses`, madde 138); öbür kurallar bilinen
/// biçimleri siler.
public struct LogScrubber: Sendable {
    public static let redacted = "<redacted>"
    /// Bu uzunluktan kısa bilinen değerler aranmaz (tek harfli bir parola her satırı bozardı).
    public static let minimumSecretLength = 4

    /// Uygulamanın bildiği gizli değerler (her açılışın RPC parolası, vekil sunucu parolası), uzundan kısaya.
    public let secrets: [String]

    public init(secrets: [String] = []) {
        var all = Set<String>()
        for secret in secrets where secret.count >= Self.minimumSecretLength {
            all.insert(secret)
            // Adreslerde yüzde kodlu olarak geçer.
            if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != secret { all.insert(encoded) }
        }
        self.secrets = all.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    }

    public func adding(_ more: [String]) -> LogScrubber { LogScrubber(secrets: secrets + more) }

    /// Satırın gizli bilgilerden arındırılmış hâli.
    public func scrub(_ line: String) -> String {
        var text = line
        for secret in secrets where text.contains(secret) {
            text = text.replacingOccurrences(of: secret, with: Self.redacted)
        }
        text = Self.maskTrackerAddresses(text)
        for rule in Self.rules {
            let range = NSRange(text.startIndex..., in: text)
            guard rule.regex.firstMatch(in: text, range: range) != nil else { continue }
            text = rule.regex.stringByReplacingMatches(in: text, range: range, withTemplate: rule.template)
        }
        return text
    }

    struct Rule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String) {
            // Desenler sabittir; derlenemezse geliştirme sırasında hemen görülür.
            regex = try! NSRegularExpression(pattern: pattern)
            self.template = template
        }
    }

    /// Gizli değer taşıyan yapılandırma anahtarları (rclone arka uçları, aria2 seçenekleri, uygulamanın kendi adları).
    static let secretKeys = [
        "pass", "password", "password2", "pass2", "passwd", "token", "client_secret", "secret_access_key", "session_token",
        "key", "sas_url", "account_key", "api_key", "apikey", "app_key", "2fa", "config_2fa", "config_password", "clear",
        "obscured", "bearer_token", "service_account_credentials", "auth_token", "access_token", "refresh_token", "id_token",
        "httpproxy", "basicpass", "rpc-secret", "rpc-password", "http-proxy-passwd", "https-proxy-passwd", "ftp-proxy-passwd",
        "all-proxy-passwd", "http-passwd", "ftp-passwd", "secret",
    ].joined(separator: "|")

    /// Adres sorgularında gizli değer taşıyan parametreler (izleyici passkey'leri, imzalı adresler, belirteçler).
    static let secretQueryKeys = [
        "passkey", "authkey", "torrent_pass", "pass", "passwd", "password", "pwd", "token", "access_token", "refresh_token",
        "id_token", "auth", "auth_token", "apikey", "api_key", "key", "secret", "client_secret", "code", "state", "sig",
        "signature", "x-amz-signature", "x-amz-credential", "x-amz-security-token", "awsaccesskeyid", "googleaccessid", "uk",
        "params", "rsskey", "uid", "pid",
    ].joined(separator: "|")

    // MARK: İzleyici adresleri (madde 138)

    /// İzleyici adreslerinde gösterilen yol öğeleri (küçük-büyük harf ayrımı yok); öbür her öğe silinir.
    static let trackerPathWords: Set<String> = ["announce", "announce.php", "scrape", "scrape.php"]
    /// Adresin sonundaki noktalama (cümle içindeki adres): adresten sayılmaz, olduğu gibi kalır.
    static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!"]

    /// Adres ya da şemasız yol: (1) şema, (2) sunucu kısmı (kullanıcı adı, parola, IPv6 köşeli ayraçları, kapı), (3) yol,
    /// (4) sorgu, (5) parça. Şemasız yol (ör. "GET /<anahtar>/announce?…") boşluk, tırnak, ayraç, `=`, `,` ya da `:`'dan
    /// sonra `/` ile başlar. Tırnaklar, ayraçlar ve ters bölü adresi bitirir (JSON, Go eşlemeleri, `\"…\"`). Her parça tek bir
    /// karakter kümesinin tekrarıdır (seçenekli tekrarlar ICU'da her karakter için geri dönüş kaydı tutardı) ve şema en çok 32
    /// karakterdir: desen her uzunlukta doğrusal kalır. `<` ve `>` adresin içinde sayılır, böylece daha önce silinmiş bir
    /// parça ("<redacted>") adresi bölmez ve ikinci geçiş aynı sonucu verir.
    static let addressPattern: NSRegularExpression = {
        let pattern = #"(?i)(?:(\b[a-z][a-z0-9+.-]{0,31}://)([^\s/?#"'(){}\\]*)|(?<![^\s"'(\[{=,:])(?=/))"#
            + #"(/[^\s?#"'()\[\]{}\\]*)?(\?[^\s#"'()\[\]{}\\]*)?(#[^\s"'()\[\]{}\\]*)?"#
        // Desen sabittir; derlenemezse geliştirme sırasında hemen görülür.
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// Yolunda `announce` ya da `scrape` ile başlayan bir öğe bulunan her adresi varsayılan olarak gizler (madde 138; Hızlı
    /// Bakış'taki `AddressMask` gibi): bilinen izleyici sözcükleri (`trackerPathWords`) dışındaki her yol öğesi, her sorgu
    /// değeri (değersiz öğenin tamamı: "announce?<anahtar>"), kullanıcı adı ve parolası ve parça `redacted` olur; şema, sunucu,
    /// kapı ve yalnızca harf, `_`, `-`'den oluşan sorgu adları (en çok 24 karakter) kalır. Anahtarın biçimi önemli değildir:
    /// eski kurallar yalnızca announce'un yanındaki en az 16 harf ya da rakamı siliyordu, base64url ve kısa anahtarlar kalıyordu.
    /// İzleyici adresi olmayan satır hiç taranmaz.
    static func maskTrackerAddresses(_ text: String) -> String {
        guard text.range(of: "announce", options: .caseInsensitive) != nil || text.range(of: "scrape", options: .caseInsensitive) != nil
        else { return text }
        let source = text as NSString
        var result = ""
        var copied = 0
        var changed = false
        for match in addressPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            // Şemasız yolda 1. ve 2. grup yoktur.
            let authority = match.range(at: 2)
            let prefixEnd = authority.location == NSNotFound ? match.range.location : NSMaxRange(authority)
            let prefix = source.substring(with: NSRange(location: match.range.location, length: prefixEnd - match.range.location))
            var rest = source.substring(with: NSRange(location: prefixEnd, length: NSMaxRange(match.range) - prefixEnd))
            var trailing = ""
            while let last = rest.last, trailingPunctuation.contains(last) { trailing = String(rest.removeLast()) + trailing }
            guard let masked = maskedTrackerAddress(prefix: prefix, rest: rest) else { continue }
            result += source.substring(with: NSRange(location: copied, length: match.range.location - copied)) + masked + trailing
            copied = NSMaxRange(match.range)
            changed = true
        }
        guard changed else { return text }
        return result + source.substring(from: copied)
    }

    /// `prefix`: şema ve sunucu kısmı (şemasız yolda boş); `rest`: yol, sorgu ve parça. İzleyici adresi değilse nil.
    static func maskedTrackerAddress(prefix: String, rest: String) -> String? {
        let pathEnd = rest.firstIndex { $0 == "?" || $0 == "#" } ?? rest.endIndex
        let segments = rest[..<pathEnd].split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard segments.contains(where: { $0.lowercased().hasPrefix("announce") || $0.lowercased().hasPrefix("scrape") }) else { return nil }
        var masked = prefix
        if let at = prefix.lastIndex(of: "@"), let schemeEnd = prefix.range(of: "://") {
            masked = String(prefix[..<schemeEnd.upperBound]) + redacted + String(prefix[at...])
        }
        for segment in segments {
            masked += "/" + (segment.isEmpty || trackerPathWords.contains(segment.lowercased()) ? String(segment) : redacted)
        }
        let afterPath = rest[pathEnd...]
        let fragmentStart = afterPath.firstIndex(of: "#") ?? afterPath.endIndex
        if afterPath.first == "?" {
            let items = afterPath[afterPath.index(after: afterPath.startIndex)..<fragmentStart].split(separator: "&", omittingEmptySubsequences: false)
            masked += "?" + items.map { item -> String in
                guard !item.isEmpty else { return "" }
                guard let equals = item.firstIndex(of: "=") else { return redacted }
                let name = item[..<equals]
                let plain = !name.isEmpty && name.count <= 24
                    && name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || $0 == "_" || $0 == "-" }
                return (plain ? String(name) : redacted) + "=" + (item[item.index(after: equals)...].isEmpty ? "" : redacted)
            }.joined(separator: "&")
        }
        let fragment = afterPath[fragmentStart...]
        if !fragment.isEmpty { masked += fragment.count > 1 ? "#" + redacted : "#" }
        return masked
    }

    /// Desenler her uzunlukta doğrusal kalmalıdır: bir satır 64 KiB olabilir (`LineSplitter.maxLineBytes`) ve satırlar
    /// uygulama günlüğünde ana iş parçacığında da arındırılır. Başlangıcı bir koşmanın her konumunda olabilen ve sonunda
    /// başka bir parça bekleyen sınırsız tekrarlar (`[a-z0-9-]*` gibi) kareli zaman alıyordu: 16 KiB'lık bir "-----" satırı
    /// 14 sn, 64 KiB'lık satır dakikalar sürerdi (madde 135'in bulanıklık testi buldu). Bu yüzden şema, bayrak ve ortam
    /// değişkeni adları sınırlıdır (32 ve 64 karakter; gerçek adlar çok daha kısadır) ve bir bayrak yalnızca tirelerin
    /// başında başlar (her tire yeniden denenmez).
    static let rules: [Rule] = [
        // rclone: yapılandırma, seçenek ve gizleme çağrılarının parametreleri ve yanıtları bütünüyle.
        Rule(#"(rc: "(?:config/[^"]*|core/obscure|options/[^"]*)": (?:with parameters|reply) ).*"#, "$1\(redacted)"),
        // HTTP başlıkları (aria2 isteklerinin başlık satırları dahil).
        Rule(#"(?i)\b(authorization|proxy-authorization|cookie|set-cookie|x-api-key|x-auth-token|x-amz-security-token|x-transmission-session-id)(\s*[:=]\s*).*"#,
             "$1$2\(redacted)"),
        // Satır içindeki Basic, Bearer ve Digest kimlikleri (rakam ya da base64 işareti içeren değerler).
        Rule(#"(?i)\b(basic|bearer|digest)(\s+)(?=[A-Za-z0-9+/=._~-]*[0-9+/=])[A-Za-z0-9+/=._~-]{8,}"#, "$1$2\(redacted)"),
        // Adreslerdeki "kullanıcı:parola@" parolası.
        Rule(#"(?i)\b([a-z][a-z0-9+.-]{0,31}://[^\s/:@"'<>]*):[^\s/@"'<>]*@"#, "$1:\(redacted)@"),
        // Parolasız kullanıcı adı da gizlidir: erişim anahtarı çoğu kez tek başına oraya yazılır ("https://<anahtar>@sunucu/").
        // "?" ve "#" kullanıcı adında olmaz: yolsuz bir adresin sorgusundaki "@" sunucu adını silmez. "," olabilir
        // (virgüllü bir anahtar gizli kalmalıdır; "adres,e-posta" gibi bir satırda sunucu adının silinmesi göze alınır).
        Rule(#"(?i)\b([a-z][a-z0-9+.-]{0,31}://)[^\s/:@?#"'<>]+@"#, "$1\(redacted)@"),
        // Sorgu parametreleri. Değer en az bir karakterdir: boş değer eşleşseydi zaten arındırılmış bir satır her geçişte bir
        // "<redacted>" daha alırdı ("?passkey=<redacted><redacted>"; madde 135'in bulanıklık testi buldu).
        Rule(#"(?i)((?:[?&;#]|\\u0026|&amp;)(?:\#(secretQueryKeys))=)[^&\s"'#<>\\]+"#, "$1\(redacted)"),
        // İzleyici adreslerinin yolundaki anahtarlar ("/<passkey>/announce", "/announce/<passkey>").
        Rule(#"/[A-Za-z0-9]{16,}(?=/(?:announce|scrape)\b)"#, "/\(redacted)"),
        Rule(#"(?i)(/(?:announce|scrape)(?:\.php)?/)[A-Za-z0-9]{16,}"#, "$1\(redacted)"),
        // aria2 JSON-RPC parametresi "token:<gizli>".
        Rule(#"("token:)[^"]*(")"#, "$1\(redacted)$2"),
        // JSON'daki gizli değerler.
        Rule(#"(?i)("(?:\#(secretKeys)|cookie|authorization)"\s*:\s*)"(?:[^"\\]|\\.)*""#, #"$1"\#(redacted)""#),
        // Bir JSON dizesinin içindeki JSON (ör. `"token": "{\"access_token\":\"…\"}"`).
        Rule(#"(?i)(\\"(?:access_token|refresh_token|id_token)\\"\s*:\s*\\")(?:[^"\\]|\\[^"])*(\\")"#, "$1\(redacted)$2"),
        // Go eşlemeleri ve "anahtar:değer" (rclone'un rc günlükleri): değer bir sonraki "ad:" ya da "]"e, en geç satırın sonuna
        // kadar. Çok satırlı kip (`m`) şart: uygulama günlüğünün ayrıntısı tek metin olarak arındırılır ve `.` satır sonunu
        // geçmediği için değerin ardından satır sonu gelince kural eşleşmiyor, parola kalıyordu (madde 135'in bulanıklık testi).
        Rule(#"(?im)(^|[\[\s{(,])(\#(secretKeys)):(?=\S)(?:\{[^}]*\}|.*?)(?=\s[A-Za-z0-9_.-]+:|\]|$)"#, "$1$2:\(redacted)"),
        // "anahtar=değer" (aria2 seçenekleri, rclone bağlantı dizeleri ":sftp,pass=…:").
        Rule(#"(?i)(^|[\s,;{(\[?&])(\#(secretKeys))=(?:"[^"]*"|'[^']*'|[^\s,;&"'\]]*)"#, "$1$2=\(redacted)"),
        // Tırnaklı değerler: Transmission "setting our salted password to '…'".
        Rule(#"(?i)\b(password|passwd|secret|token)( to |: |=| = )'[^']*'"#, "$1$2'\(redacted)'"),
        // Gizli adlı bayraklar ve ortam değişkenleri: rclone "Setting --rc-pass "…" from environment variable RCLONE_RC_PASS="…"".
        Rule(#"(?i)((?<![a-z0-9-])--[a-z0-9-]{0,64}(?:pass|password|secret|token|key)[a-z0-9-]{0,64}[ =])("[^"]*"|[^\s"]+)"#,
             "$1\(redacted)"),
        Rule(#"\b([A-Z][A-Z0-9_]{0,64}(?:PASS|PASSWORD|SECRET|TOKEN|KEY)[A-Z0-9_]{0,64}=)("[^"]*"|\S+)"#, "$1\(redacted)"),
    ]
}

/// Motor çıktısının bir satırı (İleti Günlüğü'nde gösterilir; metin zaten arındırılmıştır).
public struct EngineLogLine: Identifiable, Equatable, Sendable {
    /// Defterdeki sıra numarası (artan; her motorun defteri 1'den başlar).
    public let sequence: Int
    public let engine: EngineKind
    public let date: Date
    public let text: String

    /// Bütün motorlar arasında tek: birleşik listede iki motorun aynı sıra numarası çakışmaz.
    public var id: String { "\(engine.rawValue):\(sequence)" }

    public init(sequence: Int, engine: EngineKind, date: Date, text: String) {
        self.sequence = sequence
        self.engine = engine
        self.date = date
        self.text = text
    }
}

/// Bir motorun arındırılmış çıktısı: bellekte son `lineLimit` satır (motor yeniden başlasa da sürer) ve ayrıntılı günlük
/// açıkken dönen günlük dosyası. Okuma iş parçacıklarından yazılır, arayüzden okunur.
public final class EngineLogBook: @unchecked Sendable {
    public let engine: EngineKind
    /// Bellekte tutulan en çok satır.
    public static let lineLimit = 5_000

    private let lock = NSLock()
    private var lines: [EngineLogLine] = []
    private var nextID = 1
    private var file: RotatingLogFile?
    private let limit: Int

    public init(engine: EngineKind, lineLimit: Int = EngineLogBook.lineLimit) {
        self.engine = engine
        limit = max(1, lineLimit)
    }

    /// Arındırılmış satırları ekler (ve dosya varsa yazar).
    public func append(_ texts: [String], date: Date = Date()) {
        guard !texts.isEmpty else { return }
        let target: RotatingLogFile? = lock.withLock {
            for text in texts {
                lines.append(EngineLogLine(sequence: nextID, engine: engine, date: date, text: text))
                nextID += 1
            }
            // Dizi ara sıra kısaltılır (her satırda baştan silmek pahalıdır).
            if lines.count > limit + limit / 4 { lines.removeFirst(lines.count - limit) }
            return file
        }
        target?.write(texts)
    }

    /// Son satırlar (en çok `lineLimit`).
    public func snapshot() -> [EngineLogLine] {
        lock.withLock { Array(lines.suffix(limit)) }
    }

    /// Son eklenen satırın numarası (0: henüz satır yok); görünüm yalnızca değişince yeniden çizer.
    public var lastID: Int { lock.withLock { nextID - 1 } }

    /// Ayrıntılı günlük dosyası (nil: diske yazılmaz).
    public func setFile(_ file: RotatingLogFile?) {
        let previous: RotatingLogFile? = lock.withLock {
            defer { self.file = file }
            return self.file === file ? nil : self.file
        }
        previous?.close()
    }

    public var currentFile: RotatingLogFile? { lock.withLock { file } }
}

/// Boyutu sınırlı, dönen günlük dosyası: `<ad>.log`, dolunca `<ad>.1.log`, `<ad>.2.log`… Klasördeki bütün günlükler
/// birlikte `folderCap`'i aşmaz: her dönüşte en eski arşivler silinir; açık dosyalar en çok `maxFileBytes` olabildiği için
/// arşivler `folderCap - açık dosya sayısı × maxFileBytes - reservedBytes` içinde tutulur (`reservedBytes`: aynı klasördeki
/// uygulama günlüğünün payı). Klasör 0700, dosyalar 0600'dür.
public final class RotatingLogFile: @unchecked Sendable {
    public static let defaultMaxFileBytes = 4_000_000
    public static let defaultArchives = 2
    /// Günlük klasörünün toplam üst sınırı (üç motor ve uygulama günlüğü).
    public static let defaultFolderCap = 30_000_000

    public let directory: URL
    public let name: String
    public let maxFileBytes: Int
    public let archives: Int
    public let folderCap: Int
    /// Klasörde uygulama günlüğüne ayrılan pay (`AppLog.reservedBytes`): motor dosyaları `folderCap`'ten bunu düşer.
    public let reservedBytes: Int

    private let lock = NSLock()
    private var handle: FileHandle?
    private var size = 0
    /// Aynı klasördeki dosyalar sınırı birlikte uygular.
    private static let capLock = NSLock()

    public init(directory: URL, name: String, maxFileBytes: Int = RotatingLogFile.defaultMaxFileBytes,
                archives: Int = RotatingLogFile.defaultArchives, folderCap: Int = RotatingLogFile.defaultFolderCap,
                reservedBytes: Int = AppLog.reservedBytes) {
        self.directory = directory
        self.name = name
        self.maxFileBytes = max(1_024, maxFileBytes)
        self.archives = max(0, archives)
        self.folderCap = max(self.maxFileBytes, folderCap)
        self.reservedBytes = max(0, reservedBytes)
    }

    deinit { try? handle?.close() }

    public var currentURL: URL { directory.appendingPathComponent("\(name).log") }
    public func archiveURL(_ index: Int) -> URL { directory.appendingPathComponent("\(name).\(index).log") }

    /// Satırları sonuna ekler; dosya dolacaksa önce döndürür.
    public func write(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        var data = Data(lines.joined(separator: "\n").utf8)
        data.append(0x0A)
        if data.count > maxFileBytes { data = Data(data.suffix(maxFileBytes)) }
        lock.withLock {
            if handle == nil { open() }
            if size > 0, size + data.count > maxFileBytes { rotate() }
            guard let handle else { return }
            do {
                try handle.write(contentsOf: data)
                size += data.count
            } catch {
                try? handle.close()
                self.handle = nil
            }
        }
    }

    public func close() {
        lock.withLock {
            try? handle?.close()
            handle = nil
        }
    }

    private func open() {
        guard (try? PrivateFiles.directory(directory)) != nil else { return }
        let path = currentURL.path
        if !FileManager.default.fileExists(atPath: path) {
            guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
        }
        chmod(path, 0o600)
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        size = Int((try? handle.seekToEnd()) ?? 0)
        self.handle = handle
        // Açılışta da sınır uygulanır (önceki oturumdan büyük arşivler kalmış olabilir).
        Self.enforceCap(in: directory, cap: folderCap, maxFileBytes: maxFileBytes, reserved: reservedBytes)
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        if archives == 0 {
            try? manager.removeItem(at: currentURL)
        } else {
            try? manager.removeItem(at: archiveURL(archives))
            for index in stride(from: archives - 1, through: 1, by: -1) where manager.fileExists(atPath: archiveURL(index).path) {
                try? manager.moveItem(at: archiveURL(index), to: archiveURL(index + 1))
            }
            try? manager.moveItem(at: currentURL, to: archiveURL(1))
        }
        size = 0
        open()
    }

    /// Klasördeki arşivlerden en eskiler, toplam sınırın altına inene kadar silinir. Yalnızca bu uygulamanın günlük
    /// dosyaları (`*.log`) sayılır. Uygulama günlüğünün dosyaları (`Descarcator.log`, `Descarcator.1.log`) kendi sınırını
    /// kendisi uygular: burada silinmez, ayrılan payı (`AppLog.reservedBytes`) bütçeden düşülür.
    static func enforceCap(in directory: URL, cap: Int, maxFileBytes: Int, reserved: Int) {
        capLock.withLock {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
            guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
            let appLogNames: Set<String> = [AppLog.fileName, AppLog.previousFileName]
            let logs = items.filter { $0.pathExtension == "log" && !appLogNames.contains($0.lastPathComponent) }
            let isArchive: (URL) -> Bool = { url in
                let stem = url.deletingPathExtension()
                return Int(stem.pathExtension) != nil
            }
            let current = logs.filter { !isArchive($0) }
            var archived = logs.filter(isArchive).map { url -> (URL, Int, Date) in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
            }.sorted { $0.2 < $1.2 }
            let budget = cap - current.count * maxFileBytes - reserved
            var total = archived.reduce(0) { $0 + $1.1 }
            while total > budget, !archived.isEmpty {
                let oldest = archived.removeFirst()
                try? FileManager.default.removeItem(at: oldest.0)
                total -= oldest.1
            }
        }
    }

    /// Klasördeki günlük dosyalarının toplam boyutu.
    public static func totalSize(of directory: URL) -> Int {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.filter { $0.pathExtension == "log" }.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// Motorun çıktısının gideceği yer ve ayrıntı düzeyi (madde 51).
public struct EngineLogging: Sendable {
    /// Ayrıntılı günlük: aria2 `log-level=debug` (`log=-`, standart çıktıya), Transmission `debug` (`message-level` 5,
    /// standart hataya), rclone `--log-level DEBUG` (standart hataya). Motorlar hiçbir zaman kendileri dosya yazmaz.
    public var verbose: Bool
    /// Arındırılmış satırların defteri (nil: yalnızca sürecin son çıktısı tutulur).
    public var book: EngineLogBook?
    /// Uygulamanın bildiği ek gizli değerler (vekil sunucu parolaları); RPC parolasını servis kendisi ekler.
    public var secrets: [String]

    public init(verbose: Bool = false, book: EngineLogBook? = nil, secrets: [String] = []) {
        self.verbose = verbose
        self.book = book
        self.secrets = secrets
    }
}

/// Bayt akışını satırlara böler (`\n`, `\r` ya da ikisi); boş satırlar atlanır. `maxLineBytes`'tan uzun satır bütünüyle
/// atlanır ve yerine bir not yazılır: bölünseydi içindeki gizli bir değer iki parçaya ayrılıp arındırmadan kaçabilirdi.
struct LineSplitter {
    static let maxLineBytes = 64 << 10
    static let omittedLine = "[line longer than 64 KiB omitted]"

    private var buffer = Data()
    private var discarding = false

    mutating func feed(_ data: Data) -> [String] {
        var lines: [String] = []
        var start = data.startIndex
        for index in data.indices where data[index] == 0x0A || data[index] == 0x0D {
            finish(data[start..<index], into: &lines)
            start = data.index(after: index)
        }
        if start < data.endIndex {
            if !discarding { buffer.append(data[start...]) }
            if buffer.count > Self.maxLineBytes {
                buffer.removeAll()
                discarding = true
            }
        }
        return lines
    }

    /// Akış bitti: yarım kalan satır.
    mutating func flush() -> [String] {
        var lines: [String] = []
        finish(Data(), into: &lines)
        return lines
    }

    /// Henüz bitmemiş satır (son çıktıda gösterilir).
    var pending: String? { discarding || buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self) }

    private mutating func finish(_ part: Data.SubSequence, into lines: inout [String]) {
        if discarding {
            discarding = false
            buffer.removeAll()
            lines.append(Self.omittedLine)
            return
        }
        if buffer.count + part.count > Self.maxLineBytes {
            buffer.removeAll()
            lines.append(Self.omittedLine)
            return
        }
        buffer.append(contentsOf: part)
        defer { buffer.removeAll(keepingCapacity: true) }
        let line = String(decoding: buffer, as: UTF8.self)
        if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
    }
}
