// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorCore
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

/// Gösterilen tanılama raporu (madde 118).
struct DiagnosticReport: Identifiable {
    let id = UUID()
    var text: String
}

extension AppModel {
    /// Raporda en çok kaç Uygulama Günlüğü kaydı yer alır (en yeniler).
    static let diagnosticLogLimit = 500

    /// Yardım › Tanılama Raporunu Kaydet…: raporu hazırlar; pencere onu kaydetmeden önce tam olarak gösterir. Rapor yalnızca
    /// bu Mac'te oluşturulur, kullanıcı kaydetmedikçe hiçbir yere yazılmaz ve uygulama onu hiçbir yere göndermez.
    func prepareDiagnosticReport() {
        diagnosticReport = DiagnosticReport(text: diagnosticReportText())
    }

    /// Hata bildirimleri için düz metin: sürümler, motorlar ve kum havuzları, izinler, ayarlar (`SettingsTransfer`'ın
    /// hiçbir zaman dışa aktarılmayan anahtarları olmadan) ve Uygulama Günlüğü. Kullanıcı adı, ev klasörü, disk, klasör ve
    /// dosya adları her raporda yeni bir tuzla maskelenir, süzgeç desenleri yazılmaz. Biçim teknik ve İngilizcedir.
    func diagnosticReportText(now: Date = Date(), masker given: DiagnosticMasker? = nil) -> String {
        let masker = given ?? DiagnosticMasker(home: sandboxHome.path, userNames: [NSUserName(), NSFullUserName()])
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var architecture = "unknown"
        #if arch(arm64)
        architecture = "arm64"
        #elseif arch(x86_64)
        architecture = "x86_64"
        #endif
        let iso = ISO8601DateFormatter()
        var lines = [
            "Descarcator diagnostic report",
            "Created: " + iso.string(from: now),
            "Descarcator: \(AppInfo.version) (\(AppInfo.build)) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(architecture)",
            "sandbox-exec: " + (FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") ? "available" : "missing"),
            "",
            "Engines:",
        ]
        for kind in EngineKind.allCases {
            let state: String = switch engineStates[kind] ?? .stopped {
            case .stopped: "stopped"
            case .starting: "starting"
            case .running(let version): "running " + version
            case .failed(let message): "failed: " + masker.text(message)
            }
            lines.append("  \(kind.rawValue): \(state) · sandbox \(settings.isSandboxed(kind) ? "on" : "off")"
                + " · custom engine \(settings.customEnginePath(kind) == nil ? "no" : "yes")"
                + (kind == .rclone ? " · in-app update copy \(usesManagedEngine(kind) ? "yes" : "no")" : ""))
        }
        let notifications = notificationAuthorization.map { "\($0)" } ?? "unknown"
        let login = switch loginItemStatus {
        case .enabled: "enabled"
        case .requiresApproval: "requires approval"
        case .notRegistered: "not registered"
        case .notFound: "not found"
        @unknown default: "unknown"
        }
        lines += ["", "Permissions: notifications=\(notifications) · open at login=\(login)", "", "Settings:"]
        for key in AppSettings.storedKeys.sorted() where !SettingsTransfer.isNeverExported(key) {
            lines.append("  \(key)=" + Self.diagnosticValue(settings.storedValue(key), masker: masker))
        }
        lines.append("  labels: \(settings.labelGroups.count) (\(settings.labelGroups.filter { $0.downloadFolder != nil }.count) with a folder)")
        lines.append("  folder rules: \(settings.folderRules.count) (\(settings.folderRulesEnabled ? "on" : "off"))")
        lines.append("  transfer exclusions: \(settings.transferExclusionPatterns.count) \(DiagnosticMasker.maskedPattern)")
        lines.append("Transfers: \(transfers.count)")
        let entries = appLog.entries
        let shown = entries.suffix(Self.diagnosticLogLimit)
        lines += ["", "App Log (last \(shown.count) of \(entries.count)):"]
        for entry in shown {
            lines.append(iso.string(from: entry.date) + " \(entry.level.rawValue) \(entry.category.rawValue) " + masker.text(entry.message))
            if let detail = entry.detail, !detail.isEmpty {
                lines += detail.split(whereSeparator: \.isNewline).map { "    " + masker.text(String($0)) }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Bir ayarın raporlanan değeri: sayılar ve açık/kapalı olduğu gibi, yollar maskelenmiş, kısa adlar (dil, sıralama)
    /// açık; listeler ve veriler yalnızca boyutlarıyla (içlerindeki adlar ve desenler yazılmaz).
    static func diagnosticValue(_ value: Any?, masker: DiagnosticMasker) -> String {
        switch value {
        case nil: return "default"
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "on" : "off") : number.stringValue
        case let text as String:
            if text.hasPrefix("/") || text.hasPrefix("~") { return masker.path(text) }
            let plain = text.count <= 32 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
            return plain ? text : masker.name(text)
        case let date as Date: return ISO8601DateFormatter().string(from: date)
        case let data as Data: return "‹data, \(data.count) bytes›"
        case let array as [Any]: return "‹\(array.count) items›"
        case let dictionary as [String: Any]: return "‹\(dictionary.count) entries›"
        default: return "‹value›"
        }
    }

    /// Gösterilen raporu kullanıcının seçtiği bir metin dosyasına yazar.
    func saveDiagnosticReport() {
        guard let report = diagnosticReport,
              let url = filePanels.save(settings, settings.t(.diagnosticsFileName), [.plainText]) else { return }
        do {
            try Data(report.text.utf8).write(to: url, options: .atomic)
            appLog.info(.app, "Diagnostic report saved")
        } catch {
            alert = AlertItem(title: settings.t(.diagnosticsSaveFailed), message: error.localizedDescription)
        }
    }
}
