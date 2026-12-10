// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Chrome ve Edge eklentisi (madde 8): kaynağı depoda `BrowserExtension/Chromium`, uygulama paketinde
/// `Contents/Resources/BrowserExtension/Chromium` (sürümü uygulamanınkidir; `Scripts/stage-browser-extension.sh` yazar).
/// Tarayıcılar paketlenmemiş bir eklentiyi kalıcı bir klasörden yükler: Ayarlar › Genel'deki düğme eklentiyi uygulamanın
/// destek klasörüne (`installFolderName`) kopyalar ve Finder'da gösterir; açılışta var olan daha eski, eksik ya da aynı
/// sürümde paketteki dosyalardan farklı bir kopya paketteki eklentiyle değiştirilir (kopya yoksa hiçbir şey yazılmaz): tarayıcının
/// yüklediği, imzalı paketteki eklentinin aynısıdır. Klasör Descarcator'ındır: yalnızca eklentinin dosyalarını tutar ve
/// yenilenirken bütünüyle değiştirilir.
public enum BrowserExtension {
    /// Paketin `Contents/Resources` klasörüne göre yeri.
    public static let resourcePath = "BrowserExtension/Chromium"
    /// Destek klasöründeki kopyanın adı (kullanıcı tarayıcıda bu klasörü seçer).
    public static let installFolderName = "Browser Extension"
    /// Firefox eklentisi: aynı dosyalar (`files`), yalnızca `manifest.json`'ı başkadır (depoda
    /// `BrowserExtension/Firefox/manifest.json`: olay sayfası olarak `background.scripts`, Mozilla'nın imza için istediği
    /// `browser_specific_settings.gecko.id` ve "veri toplamaz" bildirimi). Kendi klasörüne kopyalanır; Firefox imzasız
    /// eklentiyi yalnızca `about:debugging` üzerinden, kapanana kadar yükler.
    public static let firefoxResourcePath = "BrowserExtension/Firefox"
    public static let firefoxInstallFolderName = "Browser Extension (Firefox)"
    public static let firefoxIdentifier = "descarcator-firefox@babadogantech"
    public static let manifestFile = "manifest.json"
    public static let locales = ["en", "tr", "ro"]
    public static let iconSizes = [16, 32, 48, 128]
    /// Eklentinin izinleri: bağlantıların ve seçimin sağ tık menüsü; madde 141'den beri seçimin bağlantılarını okumak için
    /// `activeTab` (yalnızca tıklanan sekmede, tıklamadan sonra) ve `scripting` (eklentinin kendi işlevi, bir kez). Ana makine
    /// izni yok. Sekmeyi yönlendirmek (`chrome.tabs.update`) izin istemez.
    public static let permissions = ["contextMenus", "activeTab", "scripting"]
    /// Eklentinin bütün dosyaları; kopya yalnızca bunları içerir.
    public static let files = [manifestFile, "background.js"] + locales.map { "_locales/\($0)/messages.json" }
        + iconSizes.map { "icons/icon\($0).png" }
    /// Okunan en büyük `manifest.json`.
    static let maxManifestBytes = 64 << 10

    /// Klasördeki eklentinin sürümü (`manifest.json` okunamıyorsa ya da sürüm geçersizse nil).
    public static func version(at folder: URL) -> String? {
        let url = folder.appendingPathComponent(manifestFile)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxManifestBytes,
              let data = try? Data(contentsOf: url),
              let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = manifest["version"] as? String, isValidVersion(version) else { return nil }
        return version
    }

    /// Chrome'un sürüm biçimi: noktayla ayrılmış 1–4 sayı, her biri 0…65535, başında sıfır olmadan.
    public static func isValidVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count) && parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 5, part.allSatisfy({ $0.isASCII && $0.isNumber }), part == "0" || !part.hasPrefix("0"),
                  let value = Int(part) else { return false }
            return value <= 65_535
        }
    }

    /// `candidate`, `installed`'dan yeni mi (sayı sayı; eksik sayılar sıfırdır: "1.2" = "1.2.0").
    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let new = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let old = installed.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(new.count, old.count) {
            let lhs = index < new.count ? new[index] : 0
            let rhs = index < old.count ? old[index] : 0
            if lhs != rhs { return lhs > rhs }
        }
        return false
    }

    /// Klasörde eklentinin bütün dosyaları sıradan dosya olarak var ve sürümü okunuyor.
    public static func isComplete(_ folder: URL) -> Bool {
        version(at: folder) != nil && files.allSatisfy { isRegularFile(folder.appendingPathComponent($0)) }
    }

    static func isRegularFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    public enum Outcome: Equatable, Sendable {
        /// Klasör yoktu; kopyalandı.
        case copied(version: String)
        /// Daha eski ya da eksik bir kopya yenilendi (`from`: okunabildiyse eski sürüm).
        case updated(from: String?, to: String)
        /// Kopya zaten bu sürümde (ya da daha yeni).
        case upToDate(version: String)

        public var version: String {
            switch self {
            case .copied(let version), .upToDate(let version): version
            case .updated(_, let version): version
            }
        }

        /// Günlük satırı (yalnızca sürümler; yol yok).
        public var logDescription: String {
            switch self {
            case .copied(let version): "copied version \(version)"
            case .updated(let old, let new): "updated from \(old ?? "an incomplete copy") to \(new)"
            case .upToDate(let version): "version \(version) already in place"
            }
        }
    }

    public enum InstallError: Error, Equatable, Sendable {
        /// Pakette eklenti yok ya da eksik (ör. `swift run` ile çalışan bir derleme).
        case sourceMissing
    }

    /// Ayarlar'daki düğme: klasör yoksa kopyalar; eski, eksik ya da aynı sürümde paketteki dosyalardan farklıysa (bozulmuş ya
    /// da değiştirilmiş) yeniler; güncelse ya da daha yeni bir sürümse dokunmaz.
    @discardableResult
    public static func install(from source: URL, to destination: URL) throws -> Outcome {
        guard isComplete(source), let bundled = version(at: source) else { throw InstallError.sourceMissing }
        let exists = FileManager.default.fileExists(atPath: destination.path)
        let installed = exists ? version(at: destination) : nil
        if let installed, isComplete(destination), !isNewer(bundled, than: installed),
           installed != bundled || hasSameFiles(source, destination) {
            return .upToDate(version: installed)
        }
        try copy(from: source, to: destination)
        return exists ? .updated(from: installed, to: bundled) : .copied(version: bundled)
    }

    /// İki klasörde eklentinin bütün dosyaları bayt bayt aynı mı (dosyalar küçüktür; simgeler birkaç KB).
    static func hasSameFiles(_ lhs: URL, _ rhs: URL) -> Bool {
        files.allSatisfy { file in
            guard let left = try? Data(contentsOf: lhs.appendingPathComponent(file)),
                  let right = try? Data(contentsOf: rhs.appendingPathComponent(file)) else { return false }
            return left == right
        }
    }

    /// Açılışta: yalnızca var olan, daha eski, eksik ya da aynı sürümde değiştirilmiş bir kopya yenilenir. - Returns:
    /// Yenilendiyse sonucu; kopya yoksa, güncelse ya da pakette eklenti yoksa nil.
    public static func refreshIfStale(from source: URL, at destination: URL) throws -> Outcome? {
        guard FileManager.default.fileExists(atPath: destination.path), isComplete(source) else { return nil }
        let outcome = try install(from: source, to: destination)
        if case .upToDate = outcome { return nil }
        return outcome
    }

    /// Dosyalar önce yanındaki gizli bir klasöre kopyalanır, sonra eski klasörün yerine tek adımda geçer: tarayıcı hiçbir
    /// zaman yarım bir eklenti okumaz.
    static func copy(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(destination.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        for file in files {
            let from = source.appendingPathComponent(file)
            guard isRegularFile(from) else { throw InstallError.sourceMissing }
            let target = staging.appendingPathComponent(file)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: from, to: target)
        }
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
    }
}
