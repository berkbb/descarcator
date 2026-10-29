// SPDX-License-Identifier: GPL-3.0-or-later
import DescarcatorShared
import Foundation

/// Hızlı Bakış eklentisinin metinleri ve biçimleri (madde 123). Eklenti kum havuzunda çalışır ve uygulamanın dil seçimini
/// (Descarcator'ın UserDefaults'u) okuyamaz: macOS'in tercih edilen dillerini izler (Türkçe, İngilizce ya da Romence; başka bir
/// dilde İngilizce). Tablolar eklenti paketine kopyalanan `<dil>.lproj/Localizable.strings` dosyalarıdır; boyutlar ve tarihler
/// aynı dilde biçimlenir (uygulamanın `AppSettings.bytes` ve `date` biçimleri).
struct PreviewStrings {
    let table: StringTable
    let language: String
    let locale: Locale

    init(table: StringTable, language: String) {
        self.table = table
        self.language = language
        locale = Locale(identifier: language)
    }

    init(bundle: Bundle = .main, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.init(table: StringTable(bundle: bundle), language: AppLanguage.system.resolvedCode(preferredLanguages: preferredLanguages))
    }

    func t(_ key: LKey) -> String {
        table.string(key, language: language)
    }

    func t(_ key: LKey, _ arguments: any CVarArg...) -> String {
        String(format: t(key), locale: locale, arguments: arguments)
    }

    func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    func number(_ value: Int64) -> String {
        value.formatted(.number.locale(locale))
    }

    func date(_ value: Date) -> String {
        value.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }
}
