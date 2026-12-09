// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Saklanan sürümlerin ve eşitleme yedeklerinin tutma kuralı (madde 100; Copiator'ın anlık görüntü saklaması ve restic'in
/// `--keep-*` seçenekleri gibi): son N öğe ve daha eskiler için günde, haftada, ayda bir öğe. 0 o kuralı kapatır; bütün
/// kurallar kapalıysa hiçbir şey kaldırılmaz (varsayılan).
public struct RetentionRule: Codable, Equatable, Sendable {
    /// En yeni bu kadar öğe kalır.
    public var keepLast: Int
    /// Öğesi olan son bu kadar günün her birinden en yenisi kalır.
    public var keepDaily: Int
    /// Öğesi olan son bu kadar haftanın (ISO 8601) her birinden en yenisi kalır.
    public var keepWeekly: Int
    /// Öğesi olan son bu kadar ayın her birinden en yenisi kalır.
    public var keepMonthly: Int

    public static let range = 0...999
    public static let off = RetentionRule()

    public init(keepLast: Int = 0, keepDaily: Int = 0, keepWeekly: Int = 0, keepMonthly: Int = 0) {
        self.keepLast = Self.clamped(keepLast)
        self.keepDaily = Self.clamped(keepDaily)
        self.keepWeekly = Self.clamped(keepWeekly)
        self.keepMonthly = Self.clamped(keepMonthly)
    }

    /// Eksik ya da geçersiz alanlar 0 (kapalı) okunur.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> Int { Self.clamped((try? container.decodeIfPresent(Int.self, forKey: key)) ?? 0) }
        self.init(keepLast: value(.keepLast), keepDaily: value(.keepDaily), keepWeekly: value(.keepWeekly), keepMonthly: value(.keepMonthly))
    }

    private enum CodingKeys: String, CodingKey { case keepLast, keepDaily, keepWeekly, keepMonthly }

    static func clamped(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    /// En az bir kural açık: bir şey kaldırılabilir.
    public var isActive: Bool { keepLast > 0 || keepDaily > 0 || keepWeekly > 0 || keepMonthly > 0 }

    /// Madde 231: bu kural `other`'ın tuttuğu her öğeyi tutar (kapalı kural her şeyi tutar; her alt kural sayısıyla
    /// büyür ve tutulanlar birleşimdir, bu yüzden alan alan büyük ya da eşit olmak yeter). Değilse kural düşürülmüştür ve
    /// önce önizlenir.
    public func keepsAtLeast(_ other: RetentionRule) -> Bool {
        guard isActive else { return true }
        guard other.isActive else { return false }
        return keepLast >= other.keepLast && keepDaily >= other.keepDaily && keepWeekly >= other.keepWeekly
            && keepMonthly >= other.keepMonthly
    }
}

public enum Retention {
    /// Uygulamanın kendi tarihli adları. Bu biçime tam uymayan hiçbir ad seçilmez.
    public enum NameFormat: Equatable, Sendable {
        /// Eşitleme yedeğinin klasörü: `FolderSync.stamp` ("2026-10-26 17.33.00.123", yerel saat).
        case syncBackup
        /// `name` dosyasının ".descarcator-versions" içindeki sürümü: `RemoteBackup.versionName` ("rapor-v2026-10-25-121000-000.pdf", UTC).
        case version(of: String)
    }

    /// Haftalar ISO 8601'e göre (pazartesi başlar), günler ve aylar `timeZone`'a göre.
    public static func calendar(timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        return calendar
    }

    /// `FolderSync.stamp`: "2026-10-26 17.33.00.123".
    private static let stampPattern = try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2}) (\d{2})\.(\d{2})\.(\d{2})\.(\d{3})$"#)
    /// `RemoteBackup.versionName`: "<ad>-v2026-10-25-121000-000<uzantı>" (uzantı rclone'a göre önde de kalabilir).
    private static let versionPattern = try! NSRegularExpression(pattern: #"^(.*)-v(\d{4})-(\d{2})-(\d{2})-(\d{2})(\d{2})(\d{2})-(\d{3})(.*)$"#)

    /// Adın tarihi; ad biçime tam uymuyorsa nil. Takvimde olmayan ya da taşan değerler ("2026-02-30 …",
    /// "-v2026-10-25-250000-000") reddedilir: tam saniyeli tarihin bileşenleri adınkilerle aynı olmalıdır (biçimleyiciyle
    /// geri yazmak milisaniyelerde kayan nokta yuvarlamasına takılabilirdi).
    public static func date(of name: String, format: NameFormat, timeZone: TimeZone = .current) -> Date? {
        let (pattern, first, zone): (NSRegularExpression, Int, TimeZone) = switch format {
        case .syncBackup: (stampPattern, 1, timeZone)
        case .version: (versionPattern, 2, TimeZone(identifier: "UTC")!)
        }
        guard let match = pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: name).map { String(name[$0]) } ?? "" }
        if case .version(let file) = format {
            guard !group(1).isEmpty, group(1) + group(9) == file else { return nil }
        }
        let fields = (first..<first + 7).map { Int(group($0)) ?? -1 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(year: fields[0], month: fields[1], day: fields[2], hour: fields[3], minute: fields[4],
                                        second: fields[5])
        guard let date = calendar.date(from: components) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let written = [back.year, back.month, back.day, back.hour, back.minute, back.second].map { $0 ?? -2 }
        guard written == Array(fields.prefix(6)) else { return nil }
        return date.addingTimeInterval(Double(fields[6]) / 1000)
    }

    /// Kurala göre kaldırılacak adlar (verilen sırayla). Biçime uymayan adlar hiç sayılmaz ve hiçbir zaman seçilmez; en
    /// yeni öğe her açık kuralda kalır. Aynı tarihli öğeler ada göre sıralanır (sonuç her zaman aynı).
    /// `protecting`: bu adlar hiçbir zaman seçilmez (biten çalışmanın ve geri alma kayıtlarının yedekleri; yerel saatli
    /// adlar saat geri alınınca ya da yaz saati bitince tekrarlanan saatte yeni yedeği eski gösterebilir).
    public static func removals(_ names: [String], format: NameFormat, rule: RetentionRule,
                                calendar: Calendar = Retention.calendar(), protecting: Set<String> = []) -> [String] {
        guard rule.isActive else { return [] }
        let dated = Set(names).compactMap { name in date(of: name, format: format, timeZone: calendar.timeZone).map { (name, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 > $1.0 }
        var kept = Set(dated.prefix(rule.keepLast).map { $0.0 }).union(protecting)
        let buckets: [(Int, (Date) -> [Int])] = [
            (rule.keepDaily, { let c = calendar.dateComponents([.year, .month, .day], from: $0); return [c.year ?? 0, c.month ?? 0, c.day ?? 0] }),
            (rule.keepWeekly, { let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: $0); return [c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0] }),
            (rule.keepMonthly, { let c = calendar.dateComponents([.year, .month], from: $0); return [c.year ?? 0, c.month ?? 0] }),
        ]
        for (count, key) in buckets where count > 0 {
            var seen: [[Int]] = []
            for (name, date) in dated {
                let bucket = key(date)
                guard seen.last != bucket else { continue }
                guard seen.count < count else { break }
                seen.append(bucket)
                kept.insert(name)
            }
        }
        let removed = Set(dated.map { $0.0 }).subtracting(kept)
        var emitted = Set<String>()
        return names.filter { removed.contains($0) && emitted.insert($0).inserted }
    }

    /// Sürüm adının ait olduğu dosyanın adı ("rapor-v2026-10-25-121000-000.pdf" → "rapor.pdf"); ad sürüm biçimine tam
    /// uymuyorsa ya da tarihi takvimde yoksa nil.
    public static func versionedFile(of name: String) -> String? {
        guard let match = versionPattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: name).map { String(name[$0]) } ?? "" }
        let file = group(1) + group(9)
        return date(of: name, format: .version(of: file)) != nil ? file : nil
    }

    /// Madde 230: bir sürüm ağacındaki (".descarcator-versions" ya da bir klasör yüklemesinin
    /// ".descarcator-versions/<klasör>" ağacı) dosyaların kurala göre kaldırılacak sürümleri. Her dosyanın sürümleri kendi
    /// klasöründe ve kendi adıyla ayrı ayrı sayılır; yollar ağaca göredir ("alt/rapor-v….pdf"). Biçime uymayan adlar ve
    /// "..", "." ya da boş parçalı yollar hiç sayılmaz.
    public static func versionRemovals(_ paths: [String], rule: RetentionRule, calendar: Calendar = Retention.calendar()) -> [String] {
        guard rule.isActive else { return [] }
        var groups: [[String]: [String]] = [:]
        for path in Set(paths) where RemotePath.normalized(path) == path {
            let components = RemotePath.components(path)
            guard let name = components.last, let file = versionedFile(of: name) else { continue }
            groups[components.dropLast() + [file], default: []].append(name)
        }
        return groups.flatMap { key, names in
            removals(names.sorted(), format: .version(of: key.last ?? ""), rule: rule, calendar: calendar)
                .map { (key.dropLast() + [$0]).joined(separator: "/") }
        }.sorted()
    }
}

/// Madde 232: dosyaları bu Mac'te duran bir bağlantıdaki saklama klasörü (".descarcator-versions", onun altındaki bir
/// klasör yüklemesi ağacı ya da ".descarcator-sync-backups"), gerçek yoluyla. Klasörün kendisi ve üst klasörden sonraki
/// parçaları bağlantı (symlink) olamaz: gerçek yolu, üst klasörün gerçek yoluna bu adların eklenmesiyle aynı olmalıdır.
/// Öğeler yalnızca bu klasörün içindeyse Çöp Sepeti'ne gider.
public struct LocalRetentionFolder: Equatable, Sendable {
    /// Klasörün gerçek yolu (`realpath`).
    public let path: String

    /// - Parameters:
    ///   - root: Bağlantının yerel kökü (`LocalFolderNameCase.roots`).
    ///   - base: Saklama klasörünü içeren uzak klasör ("docs"; köke göre).
    ///   - inside: `base`'in altındaki saklama klasörü parçaları ([".descarcator-versions"] ya da
    ///     [".descarcator-versions", "klasör"]).
    public init?(root: String, base: String, inside: [String]) {
        guard !inside.isEmpty, inside.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }),
              let real = Self.resolved((root as NSString).appendingPathComponent(RemotePath.normalized(base))) else { return nil }
        let expected = ([real == "/" ? "" : real] + inside).joined(separator: "/")
        guard let folder = Self.resolved(expected), folder == expected, Self.type(of: folder) == S_IFDIR else { return nil }
        path = folder
    }

    /// Klasörün içindeki öğe: göreli yol "..", "." ya da boş parça içermez; öğe bir bağlantı değil, beklenen türdedir ve
    /// üst klasörünün gerçek yolu bu klasör ya da onun altıdır. - Returns: Öğenin gerçek yolu; uymuyorsa nil.
    public func item(_ relative: String, isDirectory: Bool) -> URL? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let parent = Self.resolved(((path + "/" + relative) as NSString).deletingLastPathComponent),
              parent == path || parent.hasPrefix(path + "/"),
              Self.type(of: parent + "/" + last) == (isDirectory ? S_IFDIR : S_IFREG) else { return nil }
        return URL(fileURLWithPath: parent + "/" + last, isDirectory: isDirectory)
    }

    /// Doğrudan içindeki sıradan dosyaların (`directories` ise gerçek klasörlerin) adları; bağlantılar sayılmaz.
    public func names(directories: Bool) -> [String] {
        (DirectoryEntries.names(atPath: path) ?? []).filter { Self.type(of: path + "/" + $0) == (directories ? S_IFDIR : S_IFREG) }
    }

    /// Altındaki bütün sıradan dosyalar, klasöre göre yollarıyla (bağlantılar izlenmez).
    public func regularFiles(limit: Int = 20_000) -> [String] {
        DirectoryEntries.regularFiles(under: path, limit: limit).map(\.path)
    }

    static func resolved(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    static func type(of path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }
}

/// Saklama kuralının bir bağlantıda uygulanacağı yer (madde 232).
public enum RetentionLocation: Equatable, Sendable {
    /// Dosyaları bu Mac'te, tek bir yerel klasörde (`local` ya da yerel bir klasörde biten `alias` zinciri): fazlası Çöp
    /// Sepeti'ne taşınır.
    case mac(root: String)
    /// Dosyaları bu Mac'te ama adlar ya da yollar yerel bir klasörden okunamaz (crypt, chunker, compress, union, combine…):
    /// hiçbir şey kaldırılmaz.
    case unresolvedMac
    /// Sunucu: kaldırmak kalıcıdır, yalnızca bağlantıya onay verildiyse.
    case server
}

/// Dosyaları bu Mac'te duran bağlantılar (madde 100): `local`, `alias` ve yerel bir yolu ya da böyle bir bağlantıyı saran
/// her bağlantı (crypt, chunker, hasher, compress, union, combine…: `remote` ve `upstreams` değerleri izlenir). Mac'teki
/// veri hiçbir zaman kalıcı olarak silinmez; saklama kuralı bu bağlantılarda sunucu tarafında hiçbir şey kaldırmaz.
/// Belirsiz her durum (bölüm yok, tür yok, bilinmeyen bağlantı adı, döngü, yerinde tanımlanan arka uç) "bu Mac'te" sayılır.
public enum RemoteLocality {
    public static let localTypes: Set<String> = ["local", "alias"]
    static let maxDepth = 8

    /// - Parameter sections: `config/dump` bölümleri (yalnızca `type`, `remote`, `upstreams` okunur).
    public static func isOnThisMac(_ name: String, sections: [String: [String: String]]) -> Bool {
        isOnThisMac(name, sections: sections, depth: 0)
    }

    static func isOnThisMac(_ name: String, sections: [String: [String: String]], depth: Int) -> Bool {
        guard depth < maxDepth, let section = sections[name], let type = section["type"], !type.isEmpty else { return true }
        if localTypes.contains(type) { return true }
        let upstreams = ["remote", "upstreams"].compactMap { section[$0] }
            .flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        return upstreams.contains { isLocal(upstream: $0, sections: sections, depth: depth + 1) }
    }

    /// Bir `remote` ya da `upstreams` öğesi: "/yol", "~/yol", "göreli/yol", "ad:yol", "ad=ad2:yol" (combine), "ad:yol:ro"
    /// (union), ":tür,…:yol" (yerinde arka uç).
    static func isLocal(upstream: String, sections: [String: [String: String]], depth: Int) -> Bool {
        var value = upstream.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return false }
        func startsLocal(_ text: String) -> Bool { ["/", "~", "$", ":"].contains { text.hasPrefix($0) } }
        if startsLocal(value) { return true }
        // combine'ın "ad=üye" biçimi; "bulut,region=x:kova" bağlantı dizesinde "=" bir virgülden sonra gelir.
        if let equals = value.firstIndex(of: "="), let colon = value.firstIndex(of: ":"), equals < colon, !value[..<equals].contains(",") {
            value = String(value[value.index(after: equals)...])
            if startsLocal(value) { return true }
        }
        guard let colon = value.firstIndex(of: ":") else { return true }
        let name = String(value[..<colon].split(separator: ",", maxSplits: 1).first ?? "")
        return name.isEmpty || isOnThisMac(name, sections: sections, depth: depth)
    }

    /// `config/dump` çıktısından yalnızca gereken değerler.
    public static func sections(from dump: JSONValue) -> [String: [String: String]] {
        (dump.object ?? [:]).mapValues { section in
            (section.object ?? [:]).filter { ["type", "remote", "upstreams"].contains($0.key) }.compactMapValues(\.string)
        }
    }
}

extension RcloneClient {
    /// Dosyaları bu Mac'te duran bağlantıların adları.
    public func remotesOnThisMac() async throws -> Set<String> {
        let sections = RemoteLocality.sections(from: try await call("config/dump"))
        return Set(sections.keys.filter { RemoteLocality.isOnThisMac($0, sections: sections) })
    }

    /// Bağlantının dosyaları bu Mac'te mi; yapılandırma okunamazsa ya da bağlantı yoksa true (hiçbir şey kaldırılmaz).
    public func isOnThisMac(_ name: String) async -> Bool {
        guard let dump = try? await call("config/dump") else { return true }
        return RemoteLocality.isOnThisMac(name, sections: RemoteLocality.sections(from: dump))
    }

    /// Saklama kuralının bu bağlantıda uygulanacağı yer; yapılandırma her seferinde yeniden okunur, okunamazsa nil.
    /// - Parameter workingDirectory: rclone'un çalışma klasörü (`local` bağlantının kökü).
    public func retentionLocation(of name: String, workingDirectory: URL?) async -> RetentionLocation? {
        guard let dump = try? await call("config/dump") else { return nil }
        guard RemoteLocality.isOnThisMac(name, sections: RemoteLocality.sections(from: dump)) else { return .server }
        return LocalFolderNameCase.roots(from: dump, workingDirectory: workingDirectory)[name].map { .mac(root: $0) } ?? .unresolvedMac
    }
}
