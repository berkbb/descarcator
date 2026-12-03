// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import os

private let trackedDescarcatorDefaults = OSAllocatedUnfairLock(initialState: [(suite: String, folder: URL)]())
private let installDescarcatorDefaultsCleanup: Void = {
    atexit {
        for entry in trackedDescarcatorDefaults.withLock({ $0 }) {
            guard FileManager.default.fileExists(atPath: entry.folder.path) else { continue }
            CFPreferencesAppSynchronize(entry.suite as CFString)
            try? FileManager.default.removeItem(at: entry.folder)
        }
    }
}()

/// Bir testin ayar alanı (`UserDefaults`): kullanıcının `~/Library/Preferences` klasörüne hiçbir şey yazmaz.
///
/// Düz bir adla `UserDefaults(suiteName:)` alanı `~/Library/Preferences/<ad>.plist` olarak saklar ve
/// `removePersistentDomain(forName:)` dosyayı silmez, boşaltır: her test 42 baytlık boş bir plist bırakıyordu, erken çıkan
/// alt süreçler (düzen testlerinin bekçisi) anahtarlı dosya; 2026-10-24'ten 2026-10-30'a ~40 000 dosya birikti. Dosya
/// alan kaldırıldıktan sonra silinse de cfprefsd'nin zaman uyumsuz yazması onu yeniden yaratır (ölçüldü, Darwin 27).
///
/// Burada alanın adı geçici bir klasörde mutlak bir yoldur: cfprefsd dosyayı `<yol>.plist` olarak o klasöre yazar,
/// `~/Library/Preferences`'a hiçbir şey yazılmaz (ölçüldü). Ayarlar yine gerçek `UserDefaults` ve cfprefsd üzerinden
/// okunup yazılır: aynı adla yeniden açılan alan (`init(reopening:)`, uygulamanın yeniden açılışı) ve başka süreçler aynı
/// değerleri görür. `remove()` alanı boşaltır, cfprefsd'nin yazmasını eşzamanlar ve klasörü siler; erken çıkan bir alt
/// süreç dosyasını yalnızca geçici klasörde bırakır. Testler alanlarını yalnızca bu türle açar
/// (`TestDefaultsTests.everyTestOpensItsSettingsThroughTestDefaults`), `package.sh` de yeni bir dosya kalırsa durur.
final class TestDefaults: @unchecked Sendable {
    /// `<önek>-<UUID>`: ayar dosyasının adı; testler aynı adı destek klasörleri için de kullanır.
    let name: String
    /// Alanın adı: `folder` içindeki mutlak yol (`<folder>/<name>`; dosya `<folder>/<name>.plist`).
    let suite: String
    /// Alanın klasörü (`DescarcatorDefaults-<UUID>`, geçici klasörde); `remove()` siler.
    let folder: URL
    let defaults: UserDefaults
    private let ownsFolder: Bool

    /// Yeni, boş bir alan. - Parameter prefix: Dosya adının öneki (ör. `DescarcatorLayout`); kalan bir dosyanın hangi
    /// testten geldiği adından okunur.
    convenience init(_ prefix: String) throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DescarcatorDefaults-\(id)", isDirectory: true)
        try self.init(suite: folder.appendingPathComponent("\(prefix)-\(id)").path, ownsFolder: true)
    }

    /// Daha önce açılmış bir alanı yeniden açar (uygulamanın yeniden açılışını sınayan testler; `suite` bu türün verdiği
    /// bir addır).
    convenience init(reopening suite: String) throws {
        try self.init(suite: suite, ownsFolder: false)
    }

    private init(suite: String, ownsFolder: Bool) throws {
        // Düz bir ad `~/Library/Preferences`'a yazardı: yalnızca mutlak yollar kabul edilir.
        guard suite.hasPrefix("/") else { throw CocoaError(.fileWriteInvalidFileName) }
        self.suite = suite
        self.ownsFolder = ownsFolder
        let url = URL(fileURLWithPath: suite)
        name = url.lastPathComponent
        folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileWriteUnknown) }
        self.defaults = defaults
        if ownsFolder {
            _ = installDescarcatorDefaultsCleanup
            trackedDescarcatorDefaults.withLock { $0.append((suite, folder)) }
        }
    }

    /// Alanı boşaltır, cfprefsd'nin yazmasını eşzamanlar (yoksa sonradan gelen yazma silinen klasörü yeniden açar; ölçüldü)
    /// ve klasörü siler. Birden çok kez çağrılabilir.
    func remove() {
        defaults.removePersistentDomain(forName: suite)
        CFPreferencesAppSynchronize(suite as CFString)
        try? FileManager.default.removeItem(at: folder)
    }

    deinit {
        if ownsFolder { remove() }
    }
}
