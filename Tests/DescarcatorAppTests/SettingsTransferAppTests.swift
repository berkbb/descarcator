// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Descarcator
@testable import DescarcatorCore

/// Madde 84 ve 118: Ayarlar › Genel › Dışa Aktar… ile yazılan dosya başka bir Mac'in ayarlarına İçe Aktar… ile alınır
/// (paneller sahtedir); hiçbir zaman yazılmayan ayarlar dosyada yoktur ve alan Mac'te değişmez. Tanılama raporu aynı
/// listeyi kullanır, kullanıcı adını ve ev klasörünü göstermez.
@MainActor @Suite struct SettingsTransferAppTests {
    private struct Mac {
        let model: AppModel
        let settings: AppSettings
        let store: TestDefaults
    }

    private func makeMac(_ prefix: String, root: URL, home: URL) throws -> Mac {
        let store = try TestDefaults(prefix)
        let settings = AppSettings(defaults: store.defaults, bundle: Bundle(url: packageRoot.appendingPathComponent("Resources")) ?? .main)
        settings.language = .en
        let support = root.appendingPathComponent(store.name, isDirectory: true)
        let model = AppModel(settings: settings, supportDirectory: support,
                             keychain: RcloneKeychain(keychain: support.appendingPathComponent("unused.keychain")), appLog: AppLog(directory: nil))
        model.sandboxHome = home
        return Mac(model: model, settings: settings, store: store)
    }

    @Test func exportedSettingsImportOnAnotherMacWithoutTheNeverExportedOnes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsTransferApp-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        for name in ["Downloads/Incoming", "Movies"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let file = root.appendingPathComponent("Descarcator Settings.json")
        let source = try makeMac("DescarcatorExport", root: root, home: home)
        let target = try makeMac("DescarcatorImport", root: root, home: home)
        defer {
            source.store.remove()
            target.store.remove()
            try? FileManager.default.removeItem(at: root)
        }
        // Taşınabilir anahtarlar saklanan anahtarlardır; hiçbiri yazılmayanlar listesinde değildir.
        #expect(Set(AppSettings.portableFields.keys).isSubset(of: AppSettings.storedKeys))
        #expect(!AppSettings.portableFields.keys.contains(where: SettingsTransfer.isNeverExported))

        let movies = home.appendingPathComponent("Movies").path
        let a = source.settings
        a.maxActiveDownloads = 9
        a.dht = false
        a.seedRatioLimit = 1.5
        a.encryption = .required
        a.altSpeedScheduled = true
        a.altSpeedStart = 8 * 60
        a.downloadDirectory = home.appendingPathComponent("Downloads/Incoming", isDirectory: true)
        a.labelGroups = [LabelGroup(name: "Films", downloadFolder: movies)]
        a.folderRules = [DownloadFolderRule(kind: .video, folder: movies)]
        // Hiçbir zaman yazılmayanlar (sahte değerler).
        a.setSandboxed(false, for: .aria2)
        a.setCustomEnginePath("/opt/dummy/rclone", for: .rclone)
        a.blocklistURL = "https://example.invalid/list?key=dummy-not-a-key"
        a.remoteStartFolders = ["dummy-server": "/srv/data"]
        source.model.filePanels = FilePanels(save: { _, _, _ in file }, open: { _, _ in nil }, folder: { _, _ in nil })
        source.model.exportSettings()

        let json = try String(contentsOf: file, encoding: .utf8)
        for hidden in ["unsandboxedEngines", "customEnginePaths", "/opt/dummy", "blocklistURL", "dummy-not-a-key", "remoteStartFolders",
                       "dummy-server", home.path] {
            #expect(!json.contains(hidden), "\(hidden) yazıldı")
        }
        #expect(json.contains("\"~/Downloads/Incoming\"") && json.contains("\"version\" : 1"))

        let b = target.settings
        b.labelGroups = [LabelGroup(name: "Work")]
        target.model.filePanels = FilePanels(save: { _, _, _ in nil }, open: { _, _ in file }, folder: { _, _ in nil })
        target.model.importSettings()
        let preview = try #require(target.model.settingsImport)
        #expect(preview.mode == .merge && preview.missing.isEmpty && preview.contents.rejected.isEmpty)
        let plan = target.model.settingsImportPlan(preview)
        #expect(plan.addedLabels == 1 && plan.addedRules == 1 && plan.removedLabels == 0)
        target.model.applySettingsImport()

        #expect(target.model.settingsImport == nil)
        #expect(b.maxActiveDownloads == 9 && !b.dht && b.seedRatioLimit == 1.5 && b.encryption == .required)
        #expect(b.altSpeedScheduled && b.altSpeedStart == 8 * 60)
        #expect(b.downloadDirectory.path == a.downloadDirectory.path)
        #expect(b.labelGroups.map(\.name) == ["Work", "Films"] && b.labelGroups.last?.downloadFolder == movies)
        #expect(b.folderRules.map(\.folder) == [movies] && b.folderRules.first?.id != a.folderRules.first?.id)
        #expect(b.isSandboxed(.aria2) && b.customEnginePath(.rclone) == nil && b.blocklistURL.isEmpty && b.remoteStartFolders.isEmpty)

        // Tanılama raporu: aynı liste ayar bölümünden çıkarılır; ev klasörü ve kullanıcı adı görünmez, tuz her raporda başka.
        source.model.appLog.info(.app, "Test entry", detail: "Saved \"\(home.path)/Downloads/Private Holiday.dmg\"")
        let report = source.model.diagnosticReportText()
        #expect(report.hasPrefix("Descarcator diagnostic report"))
        #expect(report.contains("maxActiveDownloads=9") && report.contains("dht=off") && report.contains("App Log (last 2 of 2)"))
        #expect(report.contains("Settings exported") && report.contains("Test entry"), "\(report)")
        for hidden in ["customEnginePaths=", "unsandboxedEngines=", "blocklistURL=", "dummy-not-a-key", "remoteStartFolders=", home.path,
                       "Private Holiday", "Incoming"] {
            #expect(!report.contains(hidden), "\(hidden) raporda")
        }
        if NSUserName().count >= 3 { #expect(!report.contains(NSUserName())) }
        #expect(report.contains("aria2: stopped · sandbox off"))
        #expect(source.model.diagnosticReportText() != report, "tuz her raporda yenilenmeli")
    }
}

/// Madde 84 ve 118: içe aktarma önizlemesi (iki yöntem, bulunmayan klasörler, nedenleriyle reddedilen uzun girişler),
/// Ayarlar › Genel'deki Dışa Aktar…/İçe Aktar… satırı ve tanılama raporu penceresi üç dilde genişliklerini aşmaz.
@Suite struct SettingsTransferLayoutTests {
    @Test(arguments: ["tr", "en", "ro"])
    func importPreviewAndDiagnosticReportLayOut(language: String) async {
        await LayoutProcessSlots.shared.acquire()
        defer { Task { await LayoutProcessSlots.shared.release() } }
        let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) { [language = language as String] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(97) }
            let code = await MainActor.run { WindowLayoutHarness.runSettingsTransfer(language: language) }
            exit(code)
        }
        NetworkLayoutTests.report(result)
    }
}

extension WindowLayoutHarness {
    /// - Returns: 0 başarı; 6 bir görünüm genişliğini aştı ya da boş; 44 önizleme kurulamadı.
    static func runSettingsTransfer(language: String) -> Int32 {
        withLogModel(language: language) { model, settings in
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutHome-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let long = "A very long folder name that keeps going so the row has to truncate somewhere in the middle"
            let body = """
            {"format": "descarcator-settings", "version": 1,
             "settings": {"maxActiveDownloads": 4, "aSettingFromAMuchNewerDescarcatorWithAVeryLongName": true, "rcloneConfigPath": "/x",
                          "downloadDirectory": "~/\(long)/Downloads"},
             "labels": [{"name": "Films", "downloadFolder": "/Volumes/\(long)/Films"}, {"name": "Apps", "downloadFolder": "/Applications/Stuff"}],
             "folderRules": [{"kind": "video", "folder": "~/Library/\(long)"}, {"extensions": ["iso"], "folder": "relative/\(long)"}]}
            """
            guard let contents = try? SettingsTransfer.read(Data(body.utf8), schema: AppSettings.portableSchema, home: home) else { return 44 }
            settings.labelGroups = [LabelGroup(name: "Work"), LabelGroup(name: "Music")]
            for mode in SettingsTransfer.Mode.allCases {
                var preview = SettingsImportPreview(contents: contents, missing: contents.missingFolders())
                preview.mode = mode
                preview.refusedChoice = mode == .replace
                model.settingsImport = preview
                let sheet = AnyView(SettingsImportSheet(preview: preview).environment(model).environment(settings))
                let code = fitsWidth(sheet, width: Int(SettingsImportSheet.width), minimumHeight: 250, name: "\(language)-settings-import-\(mode.rawValue)")
                if code != 0 { return code }
            }
            let section = AnyView(Form { SettingsTransferSection(model: model, settings: settings) }.formStyle(.grouped))
            let sectionCode = fitsWidth(section, width: 600, minimumHeight: 40, name: "\(language)-settings-transfer-section")
            if sectionCode != 0 { return sectionCode }
            model.diagnosticReport = DiagnosticReport(text: model.diagnosticReportText())
            let report = AnyView(DiagnosticReportView().environment(model).environment(settings))
            return fitsWidth(report, width: Int(DiagnosticReportView.minWidth), minimumHeight: DiagnosticReportView.minHeight - 1,
                             name: "\(language)-diagnostic-report")
        }
    }
}
