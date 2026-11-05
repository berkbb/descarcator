// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import DescarcatorCore
import Foundation
import UniformTypeIdentifiers

/// Kaydet, Aç ve klasör seçme panelleri (madde 84, 118). Testler sahte paneller verir; hiçbir panel açılmaz.
struct FilePanels {
    var save: (_ settings: AppSettings, _ suggestedName: String, _ types: [UTType]) -> URL?
    var open: (_ settings: AppSettings, _ types: [UTType]) -> URL?
    var folder: (_ settings: AppSettings, _ current: URL?) -> URL?

    static let system = FilePanels(
        save: { _, name, types in
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.allowedContentTypes = types
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.url : nil
        },
        open: { settings, types in
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = types
            panel.prompt = settings.t(.settingsImportButton)
            return panel.runModal() == .OK ? panel.url : nil
        },
        folder: { settings, current in
            TorrentPanels.chooseFolder(settings: settings, current: current ?? AppSettings.systemDownloadsDirectory)
        })
}

/// İçe aktarma önizlemesi (madde 84): dosyadan okunanlar, seçilen yöntem (Birleştir varsayılan) ve bu Mac'te bulunmayan
/// klasörler. Onaylanana kadar hiçbir ayar değişmez.
struct SettingsImportPreview: Identifiable {
    let id = UUID()
    var contents: SettingsTransfer.Contents
    var mode: SettingsTransfer.Mode = .merge
    var missing: [SettingsTransfer.Place]
    /// Korunan bir yer yeniden seçildi: seçim alınmadı.
    var refusedChoice = false
}

extension AppModel {
    /// Ayar dosyası `.json` uzantısıyla yazılır.
    static let settingsFileTypes: [UTType] = [.json]

    /// Ayarlar › Genel › Dışa Aktar…: taşınabilir ayarları, etiketleri ve indirme klasörü kurallarını bir dosyaya yazar.
    func exportSettings() {
        guard let url = filePanels.save(settings, settings.t(.settingsExportFileName) + ".json", Self.settingsFileTypes) else { return }
        do {
            let data = try SettingsTransfer.export(values: settings.portableValues, labels: settings.labelGroups,
                                                   folderRules: settings.folderRules, home: sandboxHome)
            try data.write(to: url, options: .atomic)
            appLog.info(.app, "Settings exported", detail: "\(settings.labelGroups.count) labels, \(settings.folderRules.count) folder rules")
            showToast(settings.t(.settingsExportDone), systemImage: "square.and.arrow.up")
        } catch {
            alert = AlertItem(title: settings.t(.settingsExportFailed), message: error.localizedDescription)
        }
    }

    /// Ayarlar › Genel › İçe Aktar…: dosyayı seçtirir ve önizlemeyi açar.
    func importSettings() {
        guard let url = filePanels.open(settings, Self.settingsFileTypes) else { return }
        loadSettingsImport(from: url)
    }

    /// Dosyayı boyut sınırını aşmadan okur; okunamazsa nedenini söyler.
    func loadSettingsImport(from url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        do {
            guard size <= SettingsTransfer.maxSize else { throw SettingsTransfer.Failure.tooLarge }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw SettingsTransfer.Failure.notSettings }
            let contents = try SettingsTransfer.read(data, schema: AppSettings.portableSchema, home: sandboxHome)
            settingsImport = SettingsImportPreview(contents: contents, missing: contents.missingFolders())
            appLog.info(.app, "Settings file read", detail: "\(contents.values.count) settings, \(contents.rejected.count) rejected")
        } catch let failure as SettingsTransfer.Failure {
            alert = AlertItem(title: settings.t(.settingsImportFailed), message: settingsImportFailureText(failure))
        } catch {
            alert = AlertItem(title: settings.t(.settingsImportFailed), message: error.localizedDescription)
        }
    }

    func settingsImportFailureText(_ failure: SettingsTransfer.Failure) -> String {
        switch failure {
        case .notSettings: settings.t(.settingsImportNotSettings)
        case .unsupportedVersion(let version): settings.t(.settingsImportVersion, version, SettingsTransfer.version)
        case .tooLarge: settings.t(.settingsImportTooLarge, settings.bytes(Int64(SettingsTransfer.maxSize)))
        }
    }

    /// Önizlemede gösterilen sonuç.
    func settingsImportPlan(_ preview: SettingsImportPreview) -> SettingsTransfer.Plan {
        SettingsTransfer.plan(preview.contents, mode: preview.mode, values: settings.portableValues, labels: settings.labelGroups,
                              folderRules: settings.folderRules)
    }

    /// Bulunmayan bir klasörü yeniden seçtirir; motorların yazamayacağı bir yer alınmaz.
    func chooseImportFolder(_ place: SettingsTransfer.Place) {
        guard var preview = settingsImport else { return }
        let current = preview.contents.folder(at: place).map { URL(fileURLWithPath: $0, isDirectory: true).deletingLastPathComponent() }
        guard let url = filePanels.folder(settings, current) else { return }
        preview.refusedChoice = !preview.contents.remap(place, to: url, home: sandboxHome)
        preview.missing = preview.contents.missingFolders()
        settingsImport = preview
    }

    /// Önizlemeyi onaylar: ayarlar, etiketler ve kurallar yazılır, çalışan motorlara uygulanır.
    func applySettingsImport() {
        guard let preview = settingsImport else { return }
        let plan = settingsImportPlan(preview)
        let proxyBefore = settings.useSystemProxy
        let timeoutsBefore = (settings.aria2Timeouts, settings.rcloneTimeouts)
        settings.applyPortable(preview.contents.values)
        settings.labelGroups = plan.labels
        settings.folderRules = plan.folderRules
        settingsImport = nil
        applyEngineSettings()
        if settings.useSystemProxy != proxyBefore {
            systemProxySettingChanged()
        } else if (settings.aria2Timeouts, settings.rcloneTimeouts) != timeoutsBefore {
            timeoutsChanged()
        }
        appLog.info(.app, "Settings imported", detail: "\(plan.changedSettings.count) settings, +\(plan.addedLabels) labels, +\(plan.addedRules) rules, mode \(preview.mode.rawValue)")
        showToast(settings.t(.settingsImportDone), systemImage: "square.and.arrow.down")
    }
}
