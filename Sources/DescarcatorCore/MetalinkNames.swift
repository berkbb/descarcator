// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Metalink dosyasındaki üst öğelerin hedef klasördeki adları (madde 441). aria2'nin `auto-file-renaming`'i yalnızca tek
/// tek çakışan dosyaları yeniden adlandırır: dosyaları "Proje/" altında olan bir Metalink var olan "Proje/" klasörüne yazar
/// ve içindekilerle karışırdı (aria2 1.37.0 ile ölçüldü: "Proje/a.1.txt" ve "Proje/b.txt" kullanıcının "Proje/other.txt"
/// ve "Proje/a.txt" dosyalarının yanına indi; "proje/" varken de, büyük küçük harf ayrımsız APFS'te). Bu yüzden eklemeden
/// önce hedefte adı kullanılan her üst öğe (klasör ya da tek dosya) belgenin bütün dosya adlarında Finder'daki gibi boş bir
/// adla ("Proje 2") değiştirilir; var olan öğeye dokunulmaz (anayasa 5). Adresi `.meta4` ya da `.metalink` ile biten web
/// bağlantısının belgesini uygulama indirir ve aynı denetimden geçirir (madde 470, `RemoteMetalink`); okuyucunun okumadığı
/// belge aria2'ye verilmez (madde 471); aynı klasörde bitmemiş aria2 indirmelerinin üst öğeleri de kullanılmış sayılır
/// (madde 472: sıradaki Metalink'in klasörü diskte henüz yoktur).
public enum MetalinkNames {
    /// Eklemeye hazır belge: yazılmış veri, yeni adlar ve belgenin hedefteki üst öğe adları (yeni adlarıyla).
    public struct Prepared: Equatable, Sendable {
        public let data: Data
        public let renames: [Rename]
        public let topLevels: [String]
    }

    /// Belgeyi okur ve adı kullanılan üst öğelerini boş adlarla yazar (`plan` ve `rewrite`).
    /// - Parameters:
    ///   - name: Hata iletisindeki ad.
    ///   - excluding: Aynı eklemede verilmiş adlar ve klasördeki bitmemiş aria2 indirmelerinin üst öğeleri.
    /// - Throws: `MetalinkAddError.refused` (okuyucu okumadı: DTD, UTF-8 değil, `maxFiles`'tan çok dosya, bozuk);
    ///   `RemoteFileError.exists` (yazılan belge beklenen adları vermedi).
    public static func prepare(_ data: Data, name: String, in directory: URL, excluding: Set<String> = [], portable: Bool = false,
                               fileManager: FileManager = .default) throws -> Prepared {
        guard let document = try? MetalinkDocument.parse(data, detailedFiles: 0) else { throw MetalinkAddError.refused(name: name) }
        let names = document.files.map(\.name)
        let renames = plan(names: names, in: directory, excluding: excluding, portable: portable, fileManager: fileManager)
        var output = data
        if let first = renames.first {
            guard let rewritten = rewrite(data, renames: renames) else { throw RemoteFileError.exists(first.old) }
            output = rewritten
        }
        let given = Dictionary(renames.map { ($0.old, $0.new) }, uniquingKeysWith: { first, _ in first })
        return Prepared(data: output, renames: renames, topLevels: topLevels(of: names).map { given[$0] ?? $0 })
    }

    /// Klasördeki indirmelerin üst öğe adları (madde 472): `paths` mutlak yollardır; klasörün dışındakiler sayılmaz.
    public static func topLevels(ofPaths paths: [String], in directory: URL) -> Set<String> {
        let prefix = directory.standardizedFileURL.path + "/"
        return Set(paths.compactMap { path -> String? in
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            guard standardized.hasPrefix(prefix) else { return nil }
            return topLevel(of: String(standardized.dropFirst(prefix.count)))
        })
    }

    public struct Rename: Equatable, Sendable {
        /// Belgedeki üst öğe adı.
        public let old: String
        /// Hedefte boş olan yeni ad.
        public let new: String

        public init(old: String, new: String) {
            self.old = old
            self.new = new
        }
    }

    /// Bir dosya adının üst öğesi ("Proje/a.txt" → "Proje", "a.txt" → "a.txt"). aria2'nin kabul etmediği adlar (mutlak yol,
    /// "." ve "..") için nil: onlar zaten indirilmez.
    public static func topLevel(of name: String) -> String? {
        guard !name.hasPrefix("/"), let first = name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first,
              !first.isEmpty, first != ".", first != ".." else { return nil }
        return String(first)
    }

    /// Belgenin üst öğeleri (ilk görülme sırasıyla, tekrarsız).
    public static func topLevels(of names: [String]) -> [String] {
        var seen = Set<String>()
        return names.compactMap(topLevel(of:)).filter { seen.insert($0).inserted }
    }

    /// Yeniden adlandırma planı: hedefte (büyük küçük harf ayrımsız) var olan ya da aynı eklemede başka bir öğeye verilmiş
    /// her üst öğe için boş bir ad. Yeni ad hedefteki hiçbir öğenin ve belgenin öbür üst öğelerinin adı değildir; yalnızca
    /// büyük küçük harfi farklı üst öğeler aynı yeni adı alır (diskte zaten tek klasördürler).
    /// - Parameters:
    ///   - names: Belgedeki dosya adları (`MetalinkFiles.parse`).
    ///   - excluding: Aynı eklemede bu klasörde başka öğelere verilmiş adlar.
    ///   - portable: Klasör FAT ya da exFAT diskte: yeni ad bu disklere de uygundur (`PortableName`).
    public static func plan(names: [String], in directory: URL, excluding: Set<String> = [], portable: Bool = false,
                            fileManager: FileManager = .default) -> [Rename] {
        let tops = topLevels(of: names)
        guard !tops.isEmpty else { return [] }
        // `contentsOfDirectory` "._" ile başlayan dosyaları göstermez; adın kendisi ayrıca `exists` ile denetlenir.
        let listed = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []) + Array(excluding)
        let used = Set(listed.map(UniqueName.caseFolded))
        func inUse(_ name: String) -> Bool {
            used.contains(UniqueName.caseFolded(name)) || TorrentNames.exists(directory.appendingPathComponent(name), fileManager: fileManager)
        }
        let files = Set(names)
        // Altında dosya olan üst öğeler (her üst öğe için bütün adlar yeniden taranmaz: 200 000 adda kareli zaman alırdı).
        let folders = Set(names.compactMap { name in name.firstIndex(of: "/").map { String(name[..<$0]) } })
        var reserved = Set(tops.map(UniqueName.caseFolded))
        var given: [String: String] = [:]
        var renames: [Rename] = []
        for top in tops {
            let key = UniqueName.caseFolded(top)
            if let new = given[key] {
                renames.append(Rename(old: top, new: new))
                continue
            }
            guard inUse(top) else { continue }
            // Belgede hem dosya hem klasör olan ad klasör sayılır (uzantı bölünmez).
            let isFile = files.contains(top) && !folders.contains(top)
            let new = freeName(for: portable ? PortableName.sanitized(top) : top, isFile: isFile) { candidate in
                !reserved.contains(UniqueName.caseFolded(candidate)) && !inUse(candidate)
            }
            reserved.insert(UniqueName.caseFolded(new))
            given[key] = new
            renames.append(Rename(old: top, new: new))
        }
        return renames
    }

    /// Belgenin dosya adlarında planın üst öğelerini değiştirir; belgenin geri kalanı aynı kalır. Okuyucunun (`MetalinkFiles`)
    /// okuyamadığı belge ya da sonucu beklenen adları vermeyen yazım için nil (o zaman belge eklenmez).
    public static func rewrite(_ data: Data, renames: [Rename]) -> Data? {
        guard !renames.isEmpty else { return data }
        let names = MetalinkFiles.parse(data).map(\.name)
        guard !names.isEmpty, let document = try? XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever]),
              let root = document.rootElement() else { return nil }
        let map = Dictionary(renames.map { ($0.old, $0.new) }, uniquingKeysWith: { first, _ in first })
        func renamed(_ name: String) -> String {
            guard let top = topLevel(of: name), let new = map[top] else { return name }
            return new + name.dropFirst(top.count)
        }
        // Okuyucunun kuralı: `metalink` ya da `files` öğesinin doğrudan çocuğu olan, başka bir `file`'ın içinde olmayan `file`.
        func visit(_ element: XMLElement, parent: String) {
            let local = localName(element)
            if local == "file", parent == "metalink" || parent == "files" {
                if let attribute = element.attribute(forName: "name"), let value = attribute.stringValue, !value.isEmpty {
                    attribute.stringValue = renamed(value)
                }
                return
            }
            for child in element.children ?? [] {
                if let child = child as? XMLElement { visit(child, parent: local) }
            }
        }
        for child in root.children ?? [] {
            if let child = child as? XMLElement { visit(child, parent: localName(root)) }
        }
        let output = document.xmlData(options: [.nodePreserveAll])
        guard MetalinkFiles.parse(output).map(\.name) == names.map(renamed) else { return nil }
        return output
    }

    private static func localName(_ element: XMLElement) -> String {
        let name = element.name ?? ""
        return name.split(separator: ":").last.map(String.init) ?? name
    }

    /// Finder'daki gibi ilk boş ad: önce adın kendisi, sonra "ad 2", dosyada "ad 2.uzantı".
    private static func freeName(for name: String, isFile: Bool, isFree: (String) -> Bool) -> String {
        let safe = UniqueName.sanitized(name)
        if isFree(safe) { return safe }
        let ext = (safe as NSString).pathExtension
        let splits = isFile && !ext.isEmpty && !(safe.hasPrefix(".") && !safe.dropFirst().contains("."))
        let stem = splits ? (safe as NSString).deletingPathExtension : safe
        let suffix = splits ? "." + ext : ""
        for number in 2...10_000 {
            let candidate = "\(stem) \(number)\(suffix)"
            if isFree(candidate) { return candidate }
        }
        return "\(stem) \(UUID().uuidString)\(suffix)"
    }
}
