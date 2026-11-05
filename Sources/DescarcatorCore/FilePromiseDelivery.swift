// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics
import Foundation

/// Başka bir uygulamaya (Mail, Mesajlar, Word…) sürüklenen uzak öğenin hataları (madde 457).
public enum FilePromiseError: Error, Equatable, Sendable {
    /// Klasörler yalnızca Finder'a sürüklenebilir (tek bir klasörün bitmesini beklemek alan uygulamayı uzun süre bekletirdi).
    case folder(String)
    /// Aktarım bu sürede (saniye) bitmedi.
    case timedOut(Int)
}

/// Finder dışındaki bir uygulamaya bırakılan uzak dosyanın sözü (madde 457): dosya önce uygulamanın özel klasörüne
/// indirilir, karantinaya alınır, sonra sözün verdiği yere taşınır; söz ancak dosya orada tamken (ya da hatayla) biter.
///
/// Finder sözü hemen tamamlanınca dosyayı sonradan da bekler; Mail, Mesajlar ve Word ise tamamlanma anında dosyayı okur:
/// hemen tamamlanan söz onlara hiçbir şey vermezdi. rclone sözün yerine doğrudan yazmaz: o yer çoğu zaman alan uygulamanın
/// kabındadır (kum havuzundaki rclone'a verilmiş bir klasör değil, `EngineSandbox.personalDataFolders`) ve motor meşgulken
/// yeni bir klasör izni aktarımı bekletirdi.
public enum FilePromiseDelivery {
    /// Alan uygulamanın en çok bekleyeceği süre; sonra söz hatayla biter ve aktarım durdurulur.
    public static let timeout: Duration = .seconds(1800)

    /// Dosyayı `transfer` ile `staging` klasörüne indirir, karantinaya alır ve `destination`'a taşır. Var olan bir öğenin
    /// üzerine hiçbir zaman yazılmaz. `staging` her durumda silinir.
    /// - Parameters:
    ///   - transfer: Verilen yerel yola indirir (rclone `operations/copyfile`; testlerde sahte aktarım). Zaman aşımında
    ///     iptal edilir; iptali dinlemelidir.
    ///   - origin: Karantina kaydının kaynağı (diğer indirmelerdeki gibi `fs` + yol).
    public static func deliver(to destination: URL, staging: URL, origin: String?, timeout: Duration = timeout,
                               transfer: @escaping @Sendable (URL) async throws -> Void) async throws {
        let fileManager = FileManager.default
        guard !exists(destination) else { throw RemoteFileError.exists(destination.lastPathComponent) }
        try PrivateFiles.directory(staging)
        defer { try? fileManager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(UniqueName.sanitized(destination.lastPathComponent))
        try await withTimeout(timeout) { try await transfer(staged) }
        var info = stat()
        guard lstat(staged.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileNoSuchFile) }
        // Alan uygulama dosyayı görmeden işaretlenir; taşıma başka bir diske kopyalarsa hedef yeniden işaretlenir.
        DownloadQuarantine.apply(to: staged, agent: "Descarcator", origin: origin)
        // `moveItem` var olan hedefin üzerine yazmaz (hata verir).
        try fileManager.moveItem(at: staged, to: destination)
        DownloadQuarantine.apply(to: destination, agent: "Descarcator", origin: origin)
    }

    /// `deliver`'ı arka planda çalıştırır ve `completion`'ı tam bir kez çağırır: dosya yerindeyken nil, değilse hatayla.
    @discardableResult
    public static func fulfil(to destination: URL, staging: URL, origin: String?, timeout: Duration = timeout,
                              transfer: @escaping @Sendable (URL) async throws -> Void,
                              completion: @escaping @Sendable (Error?) -> Void) -> Task<Void, Never> {
        Task {
            do {
                try await deliver(to: destination, staging: staging, origin: origin, timeout: timeout, transfer: transfer)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    /// İşlem süresinde bitmezse iptal edilir ve `FilePromiseError.timedOut` atılır (grup iptal edilen işlemi bekler).
    static func withTimeout(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await operation()
                return true
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return false
            }
            defer { group.cancelAll() }
            guard let finished = try await group.next() else { throw CancellationError() }
            if !finished { throw FilePromiseError.timedOut(Int(timeout.components.seconds)) }
        }
    }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}

/// Bırakılan yerin penceresinin sahibi (madde 457): Finder'a bırakılan sözler eskisi gibi hemen tamamlanır.
/// `CGWindowListCopyWindowInfo` sahibin süreç kimliğini, katmanını ve sınırlarını ekran kaydı izni olmadan verir.
public enum DropTarget {
    public struct Window: Equatable, Sendable {
        public let ownerPID: Int32
        public let ownerName: String
        public let bounds: CGRect
        public let alpha: Double

        public init(ownerPID: Int32, ownerName: String = "", bounds: CGRect, alpha: Double = 1) {
            self.ownerPID = ownerPID
            self.ownerName = ownerName
            self.bounds = bounds
            self.alpha = alpha
        }
    }

    /// `CGWindowListCopyWindowInfo` sözlükleri (önden arkaya sıralı).
    public static func windows(_ list: [[String: Any]]) -> [Window] {
        list.compactMap { item in
            guard let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return Window(ownerPID: pid, ownerName: item[kCGWindowOwnerName as String] as? String ?? "", bounds: rect,
                          alpha: (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    /// Noktayı (ana ekranın sol üst köşesine göre, CG koordinatları) içeren en öndeki pencerenin sahibi. Saydam pencereler,
    /// pencere sunucusununkiler (sürükleme görüntüsü) ve `excluding` (Descarcator'ın kendisi) atlanır.
    public static func owner(at point: CGPoint, in windows: [Window], excluding pid: Int32) -> Int32? {
        windows.first { window in
            window.ownerPID != pid && window.alpha > 0 && window.ownerName != "Window Server" && window.bounds.contains(point)
        }?.ownerPID
    }
}
