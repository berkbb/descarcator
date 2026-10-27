// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import DescarcatorCore
import Foundation
import UniformTypeIdentifiers

/// Launch Services'te varsayılan uygulamayı değiştiren çağrılar (madde 63). Testler sahtesini verir; gerçek
/// `setDefaultApplication` testlerde asla çağrılmaz (kullanıcının gerçek varsayılan uygulamalarını değiştirirdi).
protocol DefaultAppControl {
    func setDefaultApplication(at appURL: URL, toOpen type: UTType) async throws
    func setDefaultApplication(at appURL: URL, toOpenURLsWithScheme scheme: String) async throws
}

/// `NSWorkspace` ile gerçek çağrılar; yalnızca gerçek uygulama paketinde (paket kimliği Descarcator'ınki) çalışır, test
/// süreçlerinde (paket kimliği başka) hiçbir şeyi değiştirmeden hata verir.
struct WorkspaceDefaultApp: DefaultAppControl {
    var bundleIdentifier: String? = Bundle.main.bundleIdentifier

    var canChangeDefaults: Bool { bundleIdentifier == AppInfo.bundleIdentifier }

    func setDefaultApplication(at appURL: URL, toOpen type: UTType) async throws {
        guard canChangeDefaults else { throw CocoaError(.featureUnsupported) }
        try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type)
    }

    func setDefaultApplication(at appURL: URL, toOpenURLsWithScheme scheme: String) async throws {
        guard canChangeDefaults else { throw CocoaError(.featureUnsupported) }
        try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: scheme)
    }
}

/// Descarcator'ın varsayılan uygulama olacağı türler ve şemalar.
enum DefaultAppTargets {
    /// Info.plist'in içe aktardığı türler (UTImportedTypeDeclarations) ve gösterilen uzantıları.
    static let declaredTypes: [(identifier: String, fileExtension: String)] = [
        ("org.bittorrent.torrent", "torrent"), ("org.metalinker.metalink", "metalink"),
    ]
    /// Bu uzantıların Launch Services'te çözüldüğü türler de eklenir: başka bir uygulama `.meta4`'ü (ya da `.torrent`'ı)
    /// başka bir tür kimliğiyle bildirmiş olabilir; Finder o dosyalar için o türün varsayılanına bakar.
    static let fileExtensions = ["torrent", "metalink", "meta4"]
    static let urlSchemes = ["magnet"]

    struct TypeTarget: Equatable {
        var type: UTType
        /// Hata iletisinde gösterilen ad (ör. ".meta4"); dosya biçimi adıdır, çevrilmez.
        var label: String
    }

    /// Bildirilen türler, sonra uzantılardan çözülen türler; kimliğe göre tekilleştirilir. Dinamik türler (`dyn.`, hiçbir
    /// uygulamanın bildirmediği uzantılar) ve sistemin genel türleri (`public.*`) atlanır: Descarcator onların
    /// varsayılanını asla devralmaz.
    static func types(identifier: (String) -> UTType? = { UTType($0) },
                      fileExtension: (String) -> UTType? = { UTType(filenameExtension: $0) }) -> [TypeTarget] {
        var targets: [TypeTarget] = []
        func add(_ type: UTType?, label: String) {
            guard let type, !type.isDynamic, !type.identifier.hasPrefix("dyn."), !type.identifier.hasPrefix("public."),
                  !targets.contains(where: { $0.type.identifier == type.identifier }) else { return }
            targets.append(TypeTarget(type: type, label: label))
        }
        for declared in declaredTypes {
            // Bildirilmemişse (kayıt yoksa) tür yine kimliğiyle denenir; Launch Services reddederse hata gösterilir.
            add(identifier(declared.identifier) ?? UTType(importedAs: declared.identifier), label: "." + declared.fileExtension)
        }
        for ext in fileExtensions { add(fileExtension(ext), label: "." + ext) }
        return targets
    }
}

// MARK: - Varsayılan uygulama (madde 63)

extension AppModel {
    /// Ayarlar › Genel'in düğmesi: .torrent, .metalink, .meta4 dosyaları ve magnet: bağlantıları için Descarcator'ı
    /// varsayılan uygulama yapar (kullanıcı isteyince).
    func makeDefaultApp() {
        Task { await applyDefaultApp() }
    }

    /// Her türü ve şemayı sırayla dener; biri başarısız olsa da ötekiler yine ayarlanır. Hepsi başarılıysa bildirim,
    /// bazıları başarısızsa hangilerinin ayarlanamadığını ve ötekilerin ayarlandığını söyleyen uyarı, hepsi başarısızsa
    /// yalnızca hata gösterilir.
    func applyDefaultApp() async {
        let appURL = Bundle.main.bundleURL
        let types = DefaultAppTargets.types()
        var failures: [(label: String, error: any Error)] = []
        var changed: [String] = []
        for target in types {
            do {
                try await defaultApp.setDefaultApplication(at: appURL, toOpen: target.type)
                changed.append(target.type.identifier)
            } catch {
                failures.append((target.label, error))
            }
        }
        for scheme in DefaultAppTargets.urlSchemes {
            do {
                try await defaultApp.setDefaultApplication(at: appURL, toOpenURLsWithScheme: scheme)
                changed.append(scheme + ":")
            } catch {
                failures.append((scheme + ":", error))
            }
        }
        if !changed.isEmpty {
            appLog.info(.app, "Default app set for \(changed.count) of \(types.count + DefaultAppTargets.urlSchemes.count) types and URL schemes",
                        detail: changed.joined(separator: "\n"))
        }
        guard !failures.isEmpty else {
            showToast(settings.t(.toastDefaultApp), systemImage: "checkmark.circle.fill")
            return
        }
        var reasons: [String] = []
        for failure in failures {
            let reason = OpenSafety.visibleName(failure.error.localizedDescription)
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        let message = changed.isEmpty
            ? reasons.joined(separator: "\n")
            : settings.t(.defaultAppPartlyFailed, failures.map(\.label).joined(separator: ", ")) + "\n" + reasons.joined(separator: "\n")
        alert = AlertItem(title: settings.t(.errorTitle), message: message)
    }
}
