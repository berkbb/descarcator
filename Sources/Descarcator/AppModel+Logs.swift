// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorCore
import Foundation

// MARK: - Ayrıntılı motor günlüğü (madde 51)

/// Motorların çıktısı her zaman satır satır arındırılır ve motorun defterine yazılır (son çıktı, İleti Günlüğü).
/// Ayrıntılı günlük açıkken motorlar ayrıntılı düzeyde başlatılır ve defter satırları günlük klasöründeki dönen dosyalara da
/// yazar. Motorlar günlüklerini yalnızca borulara yazar; hiçbir motor dosya açmaz, günlük klasörü kum havuzlarında
/// okunamaz ve yazılamaz (`privateItems`). Ayarın değişmesi motorları ağ ayarlarıyla aynı kuralla, boşaldıklarında yeniden
/// başlatır (`EngineNetworkConfiguration.verboseLog`).
extension AppModel {
    /// Motorun başlatılırken alacağı günlük ayarı: defter ve uygulamanın bildiği gizli değerler (vekil sunucu parolaları).
    func engineLogging(for kind: EngineKind, verbose: Bool) -> EngineLogging {
        EngineLogging(verbose: verbose, book: engineLogs[kind], secrets: engineProxy?.passwords ?? [])
    }

    /// Ayrıntılı günlük açıksa her defter bir dosyaya bağlanır, kapalıysa dosyalar hemen bırakılır (motor henüz yeniden
    /// başlamamış olsa da diske yazılmaz).
    func applyLogFiles() {
        for kind in EngineKind.allCases {
            guard let book = engineLogs[kind] else { continue }
            if settings.verboseEngineLogs {
                if book.currentFile == nil { book.setFile(RotatingLogFile(directory: logDirectory, name: kind.rawValue)) }
            } else {
                book.setFile(nil)
            }
        }
    }

    /// Ayarlar › Motorlar'daki anahtar değişti.
    func verboseLoggingChanged() {
        applyLogFiles()
        Task { await restartEnginesForNetworkChanges() }
    }

    /// Günlük klasörü Finder'da gösterilir (yoksa önce 0700 olarak oluşturulur).
    func revealLogFolder() {
        _ = try? PrivateFiles.directory(logDirectory)
        revealInFinder(logDirectory)
    }
}
