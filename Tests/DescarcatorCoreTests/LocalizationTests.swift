// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import UniformTypeIdentifiers
import Testing
@testable import DescarcatorCore

private let resources = packageRoot.appendingPathComponent("Resources")

private func table(_ code: String, _ name: String = "Localizable") throws -> [String: String] {
    try #require(StringTable.load(contentsOf: resources.appendingPathComponent("\(code).lproj/\(name).strings")))
}

/// "%@", "%ld", "%1$@" gibi biçim belirteçleri.
private func specifiers(_ text: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: "%(\\d+\\$)?(@|ld|d)")
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).map { String(text[Range($0.range, in: text)!]) }.sorted()
}

@Test(arguments: AppLanguage.supportedCodes)
func everyKeyIsTranslated(code: String) throws {
    let strings = try table(code)
    let expected = Set(LKey.allCases.map(\.rawValue))
    let actual = Set(strings.keys)
    #expect(expected.subtracting(actual).sorted() == [], "\(code) dilinde eksik anahtarlar")
    #expect(actual.subtracting(expected).sorted() == [], "\(code) dilinde fazla anahtarlar")
    #expect(strings.values.allSatisfy { !$0.isEmpty })
}

@Test(arguments: ["tr", "ro"])
func formatSpecifiersMatchEnglish(code: String) throws {
    let english = try table("en")
    let other = try table(code)
    for key in LKey.allCases {
        #expect(specifiers(english[key.rawValue] ?? "") == specifiers(other[key.rawValue] ?? ""), "\(code): \(key.rawValue)")
    }
}

/// Çeviri yerine İngilizce bırakılmış metin yakalanır (ürün adları ve dilde gerçekten aynı yazılan sözcükler hariç).
@Test(arguments: ["tr", "ro"])
func translationsAreNotEnglishFallbacks(code: String) throws {
    let english = try table("en")
    let other = try table(code)
    // Dilde gerçekten aynı yazılanlar: "OK", "General" (ro), "Port" (ro), birimler ve hız biçimi.
    let sameEverywhere: Set<String> = ["appName", "buttonOK", "settingsGeneral", "fieldPort", "speedFormat", "unitKBps"]
    let identical = LKey.allCases.map(\.rawValue).filter { key in
        guard let value = other[key], value == english[key], !sameEverywhere.contains(key) else { return false }
        return value.contains(where: \.isLetter)
    }
    #expect(identical == [], "\(code) tablosunda çevrilmemiş görünen metinler")
}

/// Her dilin kendi dosyaları vardır; Info.plist adları her dilde aynı anahtarlarla bulunur.
@Test func eachSupportedLanguageHasDedicatedFiles() throws {
    var infoKeys: [Set<String>] = []
    for code in AppLanguage.supportedCodes {
        for name in ["Localizable", "InfoPlist", "AppShortcuts", "ServicesMenu"] {
            let url = resources.appendingPathComponent("\(code).lproj/\(name).strings")
            #expect(FileManager.default.fileExists(atPath: url.path), "\(code).lproj/\(name).strings")
        }
        let info = try table(code, "InfoPlist")
        #expect(info["CFBundleDisplayName"] == "Descarcator" && info["CFBundleName"] == "Descarcator")
        #expect(info["NSHumanReadableCopyright"]?.contains("GPL-3.0-only") == true)
        infoKeys.append(Set(info.keys))
    }
    #expect(Set(infoKeys).count == 1)
}

/// Info.plist'teki belge türü ve bağlantı adları dil dosyalarında çevrilir.
@Test func infoPlistNamesAreLocalized() throws {
    let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(Set(plist["CFBundleLocalizations"] as? [String] ?? []) == Set(AppLanguage.supportedCodes))
    let documents = (plist["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).compactMap { $0["CFBundleTypeName"] as? String }
    let urls = (plist["CFBundleURLTypes"] as? [[String: Any]] ?? []).compactMap { $0["CFBundleURLName"] as? String }
    #expect(documents.count == 2 && urls == ["Magnet Link", "Descarcator Link"])
    for code in AppLanguage.supportedCodes {
        let info = try table(code, "InfoPlist")
        for name in documents + urls { #expect(info[name] != nil, "\(code): \(name)") }
    }
}

/// Madde 451: klasör ve disk izinlerinin gerekçeleri Info.plist'te (İngilizce, en tablosuyla aynı) ve her dilde çevrilidir.
@Test func folderAndDiskUsageDescriptionsAreLocalized() throws {
    let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let english = try table("en", "InfoPlist")
    // Madde 516: Otomasyon izninin gerekçesi de üç dilde ve Info.plist ile aynı.
    let appleEvents = try #require(plist["NSAppleEventsUsageDescription"] as? String)
    #expect(appleEvents == english["NSAppleEventsUsageDescription"])
    for language in ["tr", "ro"] {
        #expect(try table(language, "InfoPlist")["NSAppleEventsUsageDescription"]?.isEmpty == false, "\(language)")
    }
    for key in ["NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription", "NSDownloadsFolderUsageDescription",
                "NSRemovableVolumesUsageDescription", "NSNetworkVolumesUsageDescription"] {
        let text = try #require(plist[key] as? String, "Info.plist: \(key)")
        #expect(text == english[key], "\(key): Info.plist ile en tablosu")
        #expect(text.contains("sandbox"), "\(key)")
        for code in AppLanguage.supportedCodes {
            let value = try table(code, "InfoPlist")[key]
            #expect(value?.hasPrefix("Descarcator") == true, "\(code): \(key)")
            if code != "en" { #expect(value != text, "\(code): \(key) çevrilmemiş") }
        }
    }
}

@Test func resolvesSystemLanguage() {
    #expect(AppLanguage.system.resolvedCode(preferredLanguages: ["ro-RO", "en-US"]) == "ro")
    #expect(AppLanguage.system.resolvedCode(preferredLanguages: ["de-DE", "tr-TR"]) == "tr")
    #expect(AppLanguage.system.resolvedCode(preferredLanguages: ["de-DE"]) == "en")
    #expect(AppLanguage.tr.resolvedCode(preferredLanguages: ["en-US"]) == "tr")
}

@Test func stringTableFallsBackToEnglish() {
    let strings = StringTable(tables: ["en": ["appName": "Descarcator", "unknown": "Unknown"], "tr": ["unknown": "Bilinmiyor"]])
    #expect(strings.string(.unknown, language: "tr") == "Bilinmiyor")
    #expect(strings.string(.appName, language: "tr") == "Descarcator")
    #expect(strings.string(.buttonOK, language: "tr") == "buttonOK")
}

/// Dil dosyaları tek kaynaktan üretilir; kaynak ile dosyalar ayrışmamalı.
@Test func stringsFilesMatchTheirSource() throws {
    let source = try String(contentsOf: packageRoot.appendingPathComponent("Scripts/dev/strings_source.py"), encoding: .utf8)
    for key in LKey.allCases {
        #expect(source.contains("(\"\(key.rawValue)\", "), "\(key.rawValue) strings_source.py içinde yok")
    }
}

// MARK: - Kestirmeler ve Finder hizmeti (madde 6)

/// `Sources/Descarcator/AppIntents.swift`'teki dizge değişmezleri: Siri cümleleri (`\(.applicationName)` ile) ve
/// Kestirmeler'in başlık, açıklama, parametre adı anahtarları.
private func appIntentsSource() throws -> String {
    try String(contentsOf: packageRoot.appendingPathComponent("Sources/Descarcator/AppIntents.swift"), encoding: .utf8)
}

private func literals(_ pattern: String, in source: String) -> [String] {
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
        Range($0.range(at: 1), in: source).map { String(source[$0]) }
    }
}

/// Siri cümleleri her dilde aynı anahtarlarla (koddaki İngilizce cümleler) çevrilir ve uygulamanın adını bir kez içerir;
/// parametreli cümleler (madde 98: `${pair}`, `${connection}`, `${mode}`) her dilde aynı parametreleri birer kez adlandırır;
/// Hizmetler menüsünün üç adı (Finder hizmeti, seçilen metnin bağlantıları, madde 8, ve yükleme, madde 97) her dilde çevrilir.
@Test func shortcutPhrasesAndServiceTitleAreTranslated1to1() throws {
    let phrases = literals(#""([^"]*\\\(\.applicationName\)[^"]*)""#, in: try appIntentsSource())
        .map { $0.replacingOccurrences(of: "\\(.applicationName)", with: "${applicationName}")
            .replacingOccurrences(of: #"\\\(\\\.\$([A-Za-z]+)\)"#, with: "\\${$1}", options: .regularExpression) }
    #expect(phrases.count == 10)
    func parameters(_ text: String) -> [String] { literals(#"(\$\{[A-Za-z]+\})"#, in: text).sorted() }
    #expect(phrases.filter { parameters($0).count == 2 }.count == 4, "four parameterized phrases")
    let english = try table("en", "AppShortcuts")
    #expect(Set(english.keys) == Set(phrases))
    for code in AppLanguage.supportedCodes {
        let shortcuts = try table(code, "AppShortcuts")
        #expect(Set(shortcuts.keys) == Set(phrases), "\(code)")
        #expect(shortcuts.values.allSatisfy { $0.components(separatedBy: "${applicationName}").count == 2 }, "\(code)")
        #expect(shortcuts.allSatisfy { parameters($0.key) == parameters($0.value) }, "\(code): parametreler 1:1")
        let services = try table(code, "ServicesMenu")
        #expect(Set(services.keys) == ["Download with Descarcator", "Download Links with Descarcator", "Upload with Descarcator"], "\(code)")
        #expect(Set(services.values).count == services.count, "\(code): iki hizmet aynı adla görünmez")
        if code != "en" {
            #expect(shortcuts.allSatisfy { $0.value != english[$0.key] }, "\(code): çevrilmemiş cümle")
            #expect(services.allSatisfy { $0.value != $0.key }, "\(code)")
        }
    }
}

/// Kestirmeler'in başlıkları, açıklamaları ve parametre adları dil tablosunun anahtarlarıdır (Kestirmeler onları
/// `Localizable.strings`'te arar; LKey dışı bir anahtar ekranda anahtar olarak görünürdü). Madde 98'in varlık türlerinin ve
/// alternatif hız seçeneklerinin adları (`AppEntities.swift`) da öyledir.
@Test func appIntentStringsAreLocalizationKeys() throws {
    let source = try appIntentsSource()
    let entities = try String(contentsOf: packageRoot.appendingPathComponent("Sources/Descarcator/AppEntities.swift"), encoding: .utf8)
    let keys = literals(#"LocalizedStringResource = "([^"]+)""#, in: source)
        + literals(#"IntentDescription\("([^"]+)"\)"#, in: source)
        + literals(#"@Parameter\(title: "([^"]+)""#, in: source)
        + literals(#"shortTitle: "([^"]+)""#, in: source)
    #expect(keys.count == 10 + 10 + 11 + 7)
    let entityKeys = literals(#"TypeDisplayRepresentation\(name: "([^"]+)"\)"#, in: entities)
        + literals(#"\.(?:on|off): "([^"]+)""#, in: entities)
    #expect(entityKeys.count == 4 + 2)
    let known = Set(LKey.allCases.map(\.rawValue))
    for key in keys + entityKeys { #expect(known.contains(key), "\(key) LKey değil") }
}

/// Info.plist'teki Finder hizmeti: yalnızca BitTorrent ve (madde 125) Metalink belgeleri, iletisi `downloadTorrentFiles`, adı
/// ServicesMenu'de.
@Test func finderServiceIsDeclaredForTorrentAndMetalinkFilesOnly() throws {
    let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let services = try #require(plist["NSServices"] as? [[String: Any]])
    #expect(services.count == 3)
    let service = try #require(services.first { $0["NSMessage"] as? String == "downloadTorrentFiles" })
    #expect(service["NSMessage"] as? String == "downloadTorrentFiles")
    #expect(service["NSPortName"] as? String == "Descarcator")
    #expect(service["NSSendFileTypes"] as? [String] == ["org.bittorrent.torrent", "org.metalinker.metalink"])
    #expect(service["NSSendTypes"] == nil && service["NSReturnTypes"] == nil, "metin ya da dönüş türü yok")
    #expect((service["NSMenuItem"] as? [String: String])?["default"] == "Download with Descarcator")
    let imported = (plist["UTImportedTypeDeclarations"] as? [[String: Any]] ?? []).compactMap { $0["UTTypeIdentifier"] as? String }
    #expect(imported.contains("org.bittorrent.torrent") && imported.contains("org.metalinker.metalink"))
}

// MARK: - Seçilen metnin bağlantıları ve tarayıcı eklentisinin şeması (madde 8)

/// "Bağlantıları Descarcator ile İndir" yalnızca metin türlerini ister: dosya türü yok ve hiçbir türü bir dosya seçimine
/// uymaz (Finder'ın seçimleri `public.file-url` öğeleridir ve o `public.url`'ye uyar; `public.url` istenseydi hizmet Finder'da
/// her dosyada torrent hizmetinin yanında görünürdü). Adı torrent hizmetinden farklıdır ve her dilde çevrilir.
@Test func linkServiceNeverMatchesFileSelections() throws {
    let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let services = try #require(plist["NSServices"] as? [[String: Any]])
    let links = try #require(services.first { $0["NSMessage"] as? String == "downloadLinks" })
    let torrents = try #require(services.first { $0["NSMessage"] as? String == "downloadTorrentFiles" })
    #expect(links["NSSendFileTypes"] == nil && links["NSReturnTypes"] == nil && links["NSPortName"] as? String == "Descarcator")
    #expect(links["NSRequiredContext"] as? [String: Any] != nil, "bağlama duyarlı: Hizmetler menüsünde açık gelir")
    let sendTypes = try #require(links["NSSendTypes"] as? [String])
    #expect(sendTypes == ["public.utf8-plain-text", "public.rtf", "public.html"])
    #expect(UTType.fileURL.conforms(to: .url), "Finder'ın dosya seçimleri public.url'ye uyar")
    for identifier in sendTypes {
        let type = try #require(UTType(identifier), "\(identifier)")
        for selection in [UTType.fileURL, .url, .folder, .item, .data, UTType(importedAs: "org.bittorrent.torrent")] {
            #expect(!selection.conforms(to: type), "\(selection.identifier) → \(identifier)")
        }
        #expect(!type.conforms(to: .url) && ![UTType.item, .data, .content, .url, .fileURL].contains(type), "\(identifier)")
    }
    let titles = [links, torrents].compactMap { ($0["NSMenuItem"] as? [String: String])?["default"] }
    #expect(titles == ["Download Links with Descarcator", "Download with Descarcator"])
    for code in AppLanguage.supportedCodes {
        let table = try table(code, "ServicesMenu")
        #expect(Set(table.keys) == Set(titles + ["Upload with Descarcator"]), "\(code)")
        #expect(table["Download Links with Descarcator"] != table["Download with Descarcator"], "\(code)")
    }
}

/// "Descarcator ile Yükle" (madde 97) Finder'ın dosya ve klasör seçimlerine (`public.item`) uyar, metin almaz ve hiçbir şey
/// döndürmez; adı öbür iki hizmetten farklıdır ve her dilde çevrilir.
@Test func uploadServiceTakesFilesAndFolders() throws {
    let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let services = try #require(plist["NSServices"] as? [[String: Any]])
    let upload = try #require(services.last)
    #expect(upload["NSMessage"] as? String == "uploadFiles" && upload["NSPortName"] as? String == "Descarcator")
    #expect(upload["NSSendFileTypes"] as? [String] == ["public.item"])
    #expect(upload["NSSendTypes"] == nil && upload["NSReturnTypes"] == nil)
    #expect((upload["NSMenuItem"] as? [String: String])?["default"] == "Upload with Descarcator")
    for selection in [UTType.folder, .plainText, .data, .package, UTType(importedAs: "org.bittorrent.torrent")] {
        #expect(selection.conforms(to: .item), "\(selection.identifier)")
    }
    for code in AppLanguage.supportedCodes {
        let table = try table(code, "ServicesMenu")
        #expect(Set(table.values).count == 3, "\(code)")
        if code != "en" { #expect(table["Upload with Descarcator"] != "Upload with Descarcator", "\(code)") }
    }
}

/// Uygulama yalnızca magnet ve descarcator şemalarını üstlenir: http ve https hiçbir zaman (tarayıcıların yerine geçmez).
@Test func urlSchemesAreMagnetAndDescarcatorOnly() throws {
    let data = try Data(contentsOf: packageRoot.appendingPathComponent("Support/Info.plist"))
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let schemes = (plist["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    #expect(schemes == ["magnet", BrowserLinkRequest.scheme])
}
