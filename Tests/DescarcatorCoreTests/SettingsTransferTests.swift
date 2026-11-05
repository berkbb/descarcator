// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import DescarcatorCore

/// Madde 84: ayar dosyası (sürümlü JSON, `~/` yolları, hiçbir zaman yazılmayan anahtarlar, hoşgörülü okuma, korunan
/// klasörler) ve madde 118: tanılama maskeleyicisi.
@Suite struct SettingsTransferTests {
    typealias Value = SettingsTransfer.Value

    /// Sahte bir ev klasörü (İndirilenler ve Filmler var); gerçek ev klasörüne dokunulmaz.
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsTransferTests-\(UUID().uuidString)", isDirectory: true)
        for name in ["Downloads", "Movies"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        return home
    }

    private let schema: [String: SettingsTransfer.Kind] = [
        "maxActiveDownloads": .integer(1...20), "dht": .bool, "seedRatioLimit": .decimal(0.1...100), "downloadDirectory": .folder,
    ]

    private func document(_ body: String, version: Int = SettingsTransfer.version) -> Data {
        Data("{\"format\": \"descarcator-settings\", \"version\": \(version), \(body)}".utf8)
    }

    @Test func exportThenReadRoundTripsWithoutNeverExportedKeys() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let downloads = home.appendingPathComponent("Downloads").path
        let movies = home.appendingPathComponent("Movies").path
        let portable: [String: Value] = [
            "maxActiveDownloads": .number(7), "dht": .bool(false), "seedRatioLimit": .number(1.5), "downloadDirectory": .text(downloads),
        ]
        // Listede olanlar ve adı gizli bilgi andıran bir anahtar (değerler sahtedir).
        let never: [String: Value] = [
            "unsandboxedEngines": .text("aria2"), "customEnginePaths": .text("/opt/engines/aria2c"),
            "blocklistURL": .text("https://example.invalid/list?key=not-a-real-key"), "remoteStartFolders": .text("server-dummy"),
            "proxyPasswordDummy": .text("dummy-value-not-a-secret"),
        ]
        let labels = [LabelGroup(name: "Films", downloadFolder: movies), LabelGroup(name: "Misc")]
        let rules = [DownloadFolderRule(kind: .video, folder: movies),
                     DownloadFolderRule(isEnabled: false, kind: nil, extensions: ["iso"], folder: "/Volumes/Archive Disk/ISO images")]

        let data = try SettingsTransfer.export(values: portable.merging(never) { $1 }, labels: labels, folderRules: rules, home: home)
        let json = String(decoding: data, as: UTF8.self)
        for key in never.keys { #expect(!json.contains(key), "\(key) yazıldı") }
        #expect(!json.contains("not-a-real-key") && !json.contains("dummy-value") && !json.contains("server-dummy"))
        #expect(!json.contains(home.path), "ev klasörü yazıldı")
        #expect(json.contains("\"~/Downloads\"") && json.contains("\"~/Movies\""))

        let contents = try SettingsTransfer.read(data, schema: schema, home: home)
        #expect(contents.sourceVersion == SettingsTransfer.version)
        #expect(contents.values == portable)
        #expect(contents.labels == labels)
        #expect(contents.folderRules.map(\.folder) == rules.map(\.folder))
        #expect(contents.folderRules.map(\.kindName) == rules.map(\.kindName))
        #expect(contents.folderRules.map(\.isEnabled) == [true, false])
        // İçe aktarılan kurallar yeni kimlik alır.
        #expect(Set(contents.folderRules.map(\.id)).isDisjoint(with: rules.map(\.id)))
        #expect(contents.rejected.isEmpty)
        // Bu Mac'te bulunmayan tek klasör yeniden seçilebilir.
        let missing = contents.missingFolders()
        #expect(missing == [.rule(contents.folderRules[1].id)])
        var remapped = contents
        let chosen = remapped.remap(missing[0], to: home.appendingPathComponent("Downloads"), home: home)
        #expect(chosen)
        #expect(remapped.missingFolders().isEmpty)

        // Birleştir varsayılandır: var olan etiket kalır, aynı kural yeniden eklenmez; Değiştir dosyadakileri alır.
        let current = [LabelGroup(name: "Work")]
        let merge = SettingsTransfer.plan(contents, mode: .merge, values: [:], labels: current, folderRules: [rules[0]])
        #expect(merge.labels.map(\.name) == ["Work", "Films", "Misc"] && merge.folderRules.count == 2 && merge.addedRules == 1)
        #expect(merge.changedSettings == portable.keys.sorted())
        let replace = SettingsTransfer.plan(contents, mode: .replace, values: portable, labels: current, folderRules: [rules[0]])
        #expect(replace.labels.map(\.name) == ["Films", "Misc"] && replace.removedLabels == 1 && replace.changedSettings.isEmpty)
    }

    @Test func anOldOrUnknownVersionOrBrokenFileGivesAReason() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for version in [0, SettingsTransfer.version + 1, 99] {
            #expect(throws: SettingsTransfer.Failure.unsupportedVersion(version)) {
                try SettingsTransfer.read(document("\"settings\": {}", version: version), schema: schema, home: home)
            }
        }
        #expect(throws: SettingsTransfer.Failure.notSettings) {
            try SettingsTransfer.read(Data("{\"format\": \"copiator-setup\", \"version\": 1}".utf8), schema: schema, home: home)
        }
        #expect(throws: SettingsTransfer.Failure.notSettings) { try SettingsTransfer.read(Data("not json".utf8), schema: schema, home: home) }
        #expect(throws: SettingsTransfer.Failure.tooLarge) {
            try SettingsTransfer.read(Data(count: SettingsTransfer.maxSize + 1), schema: schema, home: home)
        }

        // Hoşgörülü okuma: okunamayan her giriş nedeniyle reddedilir, geri kalanı alınır.
        let body = """
        "settings": {"dht": "yes", "maxActiveDownloads": 99, "futureSetting": true, "rcloneConfigPath": "/x", "seedRatioLimit": 2},
        "labels": [{"name": ""}, 5, {"name": "Kept"}],
        "folderRules": [{"kind": "video", "folder": "relative/path"}, {"kind": "video"}, "x", {"extensions": [], "folder": "~/Movies"}],
        "comesFromANewerBuild": {"ignored": true}
        """
        let contents = try SettingsTransfer.read(document(body), schema: schema, home: home)
        #expect(contents.values == ["seedRatioLimit": .number(2)])
        #expect(contents.labels.map(\.name) == ["Kept"])
        #expect(contents.folderRules.isEmpty && contents.hasFolderRules)
        let reasons = contents.rejected.map { "\($0.entry):\($0.reason)" }
        #expect(reasons == [
            "dht:invalidValue", "futureSetting:unknownSetting", "maxActiveDownloads:invalidValue", "rcloneConfigPath:neverImported",
            ":invalidEntry", ":invalidEntry", "relative/path:notAbsolute", ":invalidEntry", ":invalidEntry", "~/Movies:invalidEntry",
        ])
    }

    @Test func foldersInsideProtectedPlacesAreRejected() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let body = """
        "settings": {"downloadDirectory": "~/Library/Downloads"},
        "labels": [{"name": "Apps", "downloadFolder": "/Applications/Stuff"}, {"name": "Hidden", "downloadFolder": "~/.config/files"},
                   {"name": "Fine", "downloadFolder": "~/Movies"}],
        "folderRules": [{"kind": "video", "folder": "/usr/local/movies"}, {"kind": "archive", "folder": "/opt/archives"},
                        {"extensions": ["iso"], "folder": "~/Applications/Images"}, {"extensions": ["iso"], "folder": "~/Downloads"}]
        """
        let contents = try SettingsTransfer.read(document(body), schema: schema, home: home)
        #expect(contents.values.isEmpty)
        #expect(contents.labels.map(\.name) == ["Fine"])
        #expect(contents.folderRules.map(\.folder) == [home.appendingPathComponent("Downloads").path])
        #expect(contents.rejected.map(\.entry) == ["downloadDirectory", "Apps", "Hidden", "/usr/local/movies", "/opt/archives", "~/Applications/Images"])
        #expect(contents.rejected.allSatisfy { $0.reason == .protectedFolder })
        // Yeniden seçilen klasör de korunan bir yerde olamaz.
        var remapped = contents
        let place = SettingsTransfer.Place.rule(contents.folderRules[0].id)
        let refused = !remapped.remap(place, to: home.appendingPathComponent("Library/Elsewhere"), home: home)
        #expect(refused)
        #expect(remapped == contents)
    }

    @Test func maskerHidesTheUserHomeAndNamesWithASaltPerReport() {
        let home = "/Users/jdoe-sample"
        let names = ["jdoe-sample", "Jane Sampleton"]
        let first = DiagnosticMasker(home: home, userNames: names)
        let second = DiagnosticMasker(home: home, userNames: names)
        let line = "Saved \"/Users/jdoe-sample/Downloads/Secret Project/plan.pdf\" to /Volumes/BackupDisk/Archive for Jane Sampleton"
        let masked = first.text(line)
        for hidden in ["jdoe", "Jane", "Sampleton", "Secret", "Project", "plan", "BackupDisk", "Archive", home] {
            #expect(!masked.contains(hidden), "\(hidden): \(masked)")
        }
        #expect(masked.contains("\"~/Downloads/‹name-") && masked.contains(".pdf\"") && masked.contains("/Volumes/‹name-"))
        #expect(masked.contains(DiagnosticMasker.maskedUser))
        // Aynı ad bir raporda aynı özeti alır; tuz her raporda başkadır.
        #expect(first.name("Secret Project") == first.name("Secret Project"))
        #expect(first.name("Secret Project") != second.name("Secret Project"))
        #expect(first.path("/Users/jdoe-sample/Library/Logs") == "~/Library/Logs")
    }
}
