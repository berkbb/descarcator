// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Descarcator

/// Testler kullanıcının `~/Library/Preferences` klasörüne ayar dosyası bırakmaz (`TestDefaults`): alanın dosyası testin
/// geçici klasöründedir, yeniden açılan alan aynı değerleri görür ve `remove()` hiçbir şey bırakmaz. Bütün testler
/// alanlarını yalnızca `TestDefaults` ile açar (kaynak taraması); `package.sh` de koşudan sonra yeni bir dosya kalırsa durur.
@Suite struct TestDefaultsTests {
    static let preferences = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences", isDirectory: true)

    @Test @MainActor func settingsStayInTheTestsTemporaryFolder() async throws {
        let store = try TestDefaults("DescarcatorDefaultsCheck")
        defer { store.remove() }
        let file = store.folder.appendingPathComponent(store.name + ".plist")
        let userFile = Self.preferences.appendingPathComponent(store.name + ".plist")
        #expect(store.suite.hasPrefix(FileManager.default.temporaryDirectory.path))

        let settings = AppSettings(defaults: store.defaults, bundle: .main)
        settings.removeFinishedSeeding = true
        settings.peerPort = 51_413
        CFPreferencesAppSynchronize(store.suite as CFString)
        #expect(FileManager.default.fileExists(atPath: file.path), "cfprefsd writes the file into the test's folder")
        #expect(!FileManager.default.fileExists(atPath: userFile.path), "nothing reaches ~/Library/Preferences")

        // Uygulamanın yeniden açılışı: aynı adla açılan alan aynı değerleri okur.
        let reopened = try TestDefaults(reopening: store.suite)
        let reread = AppSettings(defaults: reopened.defaults, bundle: .main)
        #expect(reread.removeFinishedSeeding && reread.peerPort == 51_413)

        store.remove()
        reopened.remove()
        // cfprefsd geç yazsaydı klasörü yeniden açardı: kısa bir süre sonra da yoktur.
        try await Task.sleep(for: .milliseconds(500))
        CFPreferencesAppSynchronize(store.suite as CFString)
        #expect(!FileManager.default.fileExists(atPath: store.folder.path), "remove() leaves nothing, also when called twice")
        #expect(!FileManager.default.fileExists(atPath: userFile.path))
    }

    @Test func aPlainSuiteNameIsRefused() {
        #expect(throws: CocoaError.self) { try TestDefaults(reopening: "DescarcatorTests-\(UUID().uuidString)") }
    }

    /// Kaynak taraması: `UserDefaults` alanları yalnızca `TestDefaults.swift`'te açılır. Düz bir adla açılan alan
    /// `~/Library/Preferences`'ta dosya bırakır; bu denetim onu koşmadan yakalar (`package.sh` koşudan sonra). Ana aktörde
    /// çalışmaz: tam takımda ana aktördeki canlı testlerin süreleri duvar saatiyle ölçülür.
    @Test func everyTestOpensItsSettingsThroughTestDefaults() throws {
        let forbidden = try NSRegularExpression(pattern: #"(UserDefaults|NSUserDefaults)\s*(\.init)?\s*\(\s*suiteName|CFPreferencesSet(App)?Value|UserDefaults\.standard\.(set|removeObject|setValue)"#)
        let tests = packageRoot.appendingPathComponent("Tests", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50, "the scan reaches the test sources")
        var offenders: [String] = []
        for file in files where file.lastPathComponent != "TestDefaults.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            // Düzenli ifade yalnızca adayı olan dosyalarda çalışır.
            guard ["suiteName", "CFPreferencesSet", "UserDefaults.standard"].contains(where: { text.contains($0) }) else { continue }
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                if forbidden.firstMatch(in: line, range: range) != nil {
                    offenders.append("\(file.lastPathComponent):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(offenders.isEmpty, "open test settings with TestDefaults:\n\(offenders.joined(separator: "\n"))")
    }
}
