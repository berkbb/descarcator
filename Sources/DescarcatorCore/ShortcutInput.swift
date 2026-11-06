// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation
import UniformTypeIdentifiers

/// Kestirmeler ve Siri (madde 6) ile Finder hizmetinden gelen girdi. Bu girdiye güvenilmez: bilgisayardaki herhangi bir
/// otomasyon bir kestirmeyi çalıştırabilir ya da bir hizmeti çağırabilir. Bu yüzden yalnızca uygulamanın zaten kabul ettiği
/// bağlantılar (http, https, ftp, magnet) ve klasörler alınır; söylenen ad kimlik bilgisi taşımaz.
public enum ShortcutInput {
    /// "Bağlantı Ekle"nin kabul ettiği şemalar: Bağlantı Ekle penceresinin aria2'ye ve Transmission'a verdiği bağlantılar.
    /// sftp:// gibi sunucu adresleri Bağlantılar'dan açılır; yalın bilgi özeti, yerel yollar ve file:// kabul edilmez
    /// (dosyalar Aç, Finder ve Finder hizmetiyle gelir).
    public static let linkSchemes: Set<String> = ["http", "https", "ftp", "magnet"]

    public enum Rejection: Error, Equatable, Sendable {
        /// Boş girdi.
        case empty
        /// Desteklenmeyen şema ya da biçim (birden çok satır, çok uzun, magnet olmayan magnet).
        case unsupported
    }

    /// Kestirmeden gelen tek bağlantıyı doğrular ve Bağlantı Ekle penceresiyle aynı biçimde sınıflandırır.
    public static func link(_ raw: String) -> Result<ClassifiedLink, Rejection> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard !text.isEmpty else { return .failure(.empty) }
        // Tek bağlantı: satır sonu, sekme ya da denetim karakteri içeren metin bir bağlantı değildir.
        guard text.count <= LinkClassifier.maxLength,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              let colon = text.firstIndex(of: ":") else { return .failure(.unsupported) }
        let scheme = text[..<colon].lowercased()
        guard linkSchemes.contains(scheme), let link = LinkClassifier.classify(text) else { return .failure(.unsupported) }
        switch link.kind {
        case .web, .torrentURL, .magnet: return .success(link)
        case .torrentFile, .metalinkFile, .unsupported: return .failure(.unsupported)
        }
    }

    /// Kestirmenin sonucunda söylenen ad: kullanıcı adı, parola, sorgu (izleyici anahtarları, imzalı adresler) ve parça
    /// hiçbir zaman söylenmez. Dosya adı, yoksa sunucu adı; magnet bağlantısında `dn` adı ya da bilgi özetinin başı.
    public static func displayName(of link: ClassifiedLink) -> String {
        let name: String
        if link.kind == .magnet {
            let info = MagnetInfo(link.text)
            name = info.name ?? info.infoHash.map { String($0.prefix(12)) + "…" } ?? "magnet"
        } else if var components = URLComponents(string: link.text) {
            components.user = nil
            components.password = nil
            components.query = nil
            components.fragment = nil
            let last = components.url?.lastPathComponent ?? ""
            name = !last.isEmpty && last != "/" ? (last.removingPercentEncoding ?? last) : (components.host ?? "")
        } else {
            name = ""
        }
        // Adda kalan bilinen gizli bilgi biçimleri (ör. `user:pass@`, `token=`) de arındırılır; ad kısaltılır.
        return limited(OpenSafety.visibleName(LogScrubber().scrub(name)))
    }

    /// Kestirmeler'in seçicisinde ve yanıtlarında görünen aktarım, eşitleme çifti ya da bağlantı adı (madde 98). Adresle
    /// adlandırılmış bir aktarımın (adı henüz bilinmeyen indirme, magnet) adı `displayName(of:)` gibi kısaltılır: kullanıcı
    /// adı, parola, sorgu ve parça söylenmez; öbür adlar bilinen gizli bilgi biçimlerinden arındırılır ve görünür kılınır.
    public static func entityName(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("magnet:") { return displayName(of: ClassifiedLink(text: text, kind: .magnet, line: 1)) }
        if text.contains("://") { return displayName(of: ClassifiedLink(text: text, kind: .web, line: 1)) }
        return limited(OpenSafety.visibleName(LogScrubber().scrub(text)))
    }

    /// Söylenen adın en çok karakteri.
    public static let maxNameLength = 120

    /// Görünür ad en çok `maxNameLength` karakter. Gizli karakterlerin yer tutucuları (`⟦U+202E⟧`) da sayılır ve hiçbiri
    /// bölünmez: kısaltma önce yapılıp ad sonra görünür kılındığında yüzde kodlu biçim karakterleriyle dolu bir ad 800
    /// karakteri aşıyordu (madde 135'in bulanıklık testi buldu).
    static func limited(_ visible: String) -> String {
        guard visible.count > maxNameLength else { return visible }
        var cut = String(visible.prefix(maxNameLength - 1))
        if let open = cut.lastIndex(of: "⟦"), !cut[open...].contains("⟧") { cut = String(cut[..<open]) }
        return cut + "…"
    }

    /// Kestirmenin verdiği indirme klasörü kabul edilir mi. Var olan bir klasör olmalı ve (simgesel bağlar çözülünce)
    /// izin verilen köklerden birinin içinde bulunmalı: varsayılan indirme klasörü, etiket gruplarının klasörleri, ev klasörü
    /// ve `/Volumes`. Motorların hiçbir zaman yazamayacağı yerler (`~/Library`, ev klasörünün gizli öğeleri, uygulama
    /// klasörleri, `/opt`, `/usr/local`) ve kişisel veri klasörleri reddedilir: oraya inen bir dosya oturum açılışında program
    /// başlatabilir ya da kimlik bilgilerinin yanına düşerdi. Kullanıcının Bağlantı Ekle penceresinde kendisi seçtiği klasör
    /// bu denetimden geçmez; kestirmenin girdisi geçer.
    public static func folderIsAcceptable(_ url: URL, home: URL, trustedFolders: [URL]) -> Bool {
        guard url.isFileURL else { return false }
        let resolved = EngineSandbox.resolved(url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        let path = EngineSandbox.key(resolved.path)
        let mounts = EngineSandbox.localNFSMounts()
        let refusedRules = EngineSandbox.protectedFromWriting(home: home, mounts: mounts) + EngineSandbox.personalData(home: home, mounts: mounts)
        let refused = { (candidate: String) in refusedRules.contains { $0.matches(candidate) || $0.matches(candidate + "/descarcator-folder-probe") } }
        // Kullanıcının kendi seçtiği klasörler ve içleri kabul edilir; seçilen klasör (ör. ev klasörü) korunan bir yeri
        // içeriyorsa o yer yine reddedilir, seçilen klasörün kendisi korunan bir yerdeyse kullanıcı onu bilerek seçmiştir.
        for folder in trustedFolders {
            let trusted = EngineSandbox.key(EngineSandbox.resolved(folder).path)
            if EngineSandbox.Rule.subpath(trusted).matches(path), !refused(path) || refused(trusted) { return true }
        }
        let homePath = EngineSandbox.key(EngineSandbox.resolved(home).path)
        // Ev klasörünün ya da `/Volumes`'un kendisi değil, içlerindeki bir klasör.
        guard [homePath, "/Volumes"].contains(where: { path != $0 && EngineSandbox.Rule.subpath($0).matches(path) }) else { return false }
        return !refused(path)
    }

    // MARK: Yalnızca içeriği verilen dosyalar (madde 490)

    /// Kestirmenin adı vermediği dosyanın adı.
    public static let defaultFileName = "file"

    /// Diskte yolu olmayan, yalnızca içeriği verilen bir dosyanın geçici kopyasının adı (girdiye güvenilmez): yol ayırıcıları
    /// ("/", ":") ve denetim karakterleri "_" olur; boş ad, "." ve ".." `defaultFileName` olur; ad 255 baytı aşmaz (baştan
    /// kısaltılır, uzantı kalır).
    public static func stagedFileName(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            scalars.append(scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) ? "_" : scalar)
        }
        var name = String(scalars)
        if name.isEmpty || name == "." || name == ".." { name = defaultFileName }
        while name.utf8.count > 255 { name.removeFirst() }
        return name
    }

    // MARK: Finder hizmeti

    /// Finder hizmetinin ("Descarcator ile İndir") kabul ettiği dosyalar: `.torrent`, `.metalink` ya da `.meta4` uzantılı
    /// (ya da türü `org.bittorrent.torrent` ya da `org.metalinker.metalink` olan; madde 125), simgesel bağ olmayan sıradan
    /// dosyalar. Klasörler, paketler ve başka türler atlanır.
    public static func serviceFiles(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls where url.isFileURL && result.count < LinkClassifier.maxLinks {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let byExtension = serviceExtensions.contains(url.pathExtension.lowercased())
            let byType = values.contentType.map { type in [torrentType, metalinkType].contains { type.conforms(to: $0) } } ?? false
            if byExtension || byType { result.append(url) }
        }
        return result
    }

    /// Info.plist'in bildirdiği BitTorrent belge türü.
    public static let torrentType = UTType(importedAs: "org.bittorrent.torrent")
    /// Info.plist'in bildirdiği Metalink belge türü (madde 125; `public.xml`'e uyar).
    public static let metalinkType = UTType(importedAs: "org.metalinker.metalink", conformingTo: .xml)
    /// Finder hizmetinin uzantıları (küçük harf).
    public static let serviceExtensions: Set<String> = ["torrent", "metalink", "meta4"]
}
