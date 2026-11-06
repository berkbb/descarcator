// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import DescarcatorCore
import Foundation
import UniformTypeIdentifiers

// Kestirmeler ve Siri eylemleri (madde 6). Kestirmeler uygulamayı `Contents/Resources/Metadata.appintents`'ten tanır;
// bu dosyayı Xcode'un `appintentsmetadataprocessor`'ı derleyicinin çıkardığı sabit değerlerden üretir
// (`Scripts/build_app.sh`). Bu yüzden başlıklar, açıklamalar ve parametre adları derleme anında okunabilen düz dizgeler
// olmalıdır: her biri `Localizable.strings`'teki bir LKey anahtarıdır (Kestirmeler onu uygulamanın dil tablosunda arar;
// `ShortcutsMetadataTests` anahtarların LKey'de olduğunu denetler). Siri cümleleri `AppShortcuts.strings`'ten çevrilir.
//
// Çalışma kipi: "Bağlantı Ekle" uygulamayı öne getirir (`.foreground`): eklenen bağlantı, ekleme penceresi ve olası
// uyarılar kullanıcının önünde olur; kestirmenin girdisine güvenilmediği için ekleme görünür kalmalıdır. "Tümünü
// Duraklat" ve "Tümünü Sürdür" arka planda, çalışan uygulamayla yapılır (`.background`); uygulama kapalıysa sistem onu
// açar ve eylem motorlar başlayınca yapılır.

struct AddLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "intentAddLinkTitle"
    static let description = IntentDescription("intentAddLinkDescription")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "intentLinkParameter")
    var link: String

    @Parameter(title: "intentFolderParameter", supportedContentTypes: [.folder])
    var folder: IntentFile?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let message = try await ShortcutActions.addLink(link, folder: folder?.fileURL, model: ShortcutActions.model())
            return .result(dialog: IntentDialog(LocalizedStringResource("\(message)")))
        } catch let failure as ShortcutActions.Failure {
            throw ShortcutIntentError(message: failure.message)
        }
    }
}

struct PauseAllIntent: AppIntent {
    static let title: LocalizedStringResource = "intentPauseAllTitle"
    static let description = IntentDescription("intentPauseAllDescription")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let message = try await ShortcutActions.pauseAll(model: ShortcutActions.model())
            return .result(dialog: IntentDialog(LocalizedStringResource("\(message)")))
        } catch let failure as ShortcutActions.Failure {
            throw ShortcutIntentError(message: failure.message)
        }
    }
}

struct ResumeAllIntent: AppIntent {
    static let title: LocalizedStringResource = "intentResumeAllTitle"
    static let description = IntentDescription("intentResumeAllDescription")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let message = try await ShortcutActions.resumeAll(model: ShortcutActions.model())
            return .result(dialog: IntentDialog(LocalizedStringResource("\(message)")))
        } catch let failure as ShortcutActions.Failure {
            throw ShortcutIntentError(message: failure.message)
        }
    }
}

/// Dosyaları Yükle (madde 97): Kestirmeler'de ve Hızlı Eylem olarak (Finder'da seçilenler kestirmenin girdisidir) dosya ve
/// klasörleri bir bağlantıya yükler, `requestUpload`'ın yoluyla (aynı adlı öğe sayfası, korunan klasörler). Uygulama öne
/// gelir: bağlantı verilmez ya da bulunamazsa "Descarcator ile Yükle" sayfası sorar; aynı adlı öğe varsa sayfası sorar.
struct UploadFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "intentUploadTitle"
    static let description = IntentDescription("intentUploadDescription")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "intentFilesParameter", supportedContentTypes: [.item], inputConnectionBehavior: .connectToPreviousIntentResult)
    var files: [IntentFile]

    @Parameter(title: "intentConnectionParameter")
    var connection: String?

    @Parameter(title: "syncRemoteFolder")
    var folder: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            // Madde 490: diskte yolu olmayan dosya (yalnızca içeriği) atılmaz, geçici bir dosyaya yazılır.
            let handed = files.map { file in file.fileURL.map(ShortcutFile.url) ?? .data(file.data, name: file.filename) }
            let message = try await ShortcutActions.uploadFiles(handed, connection: connection, folder: folder,
                                                                model: ShortcutActions.model())
            return .result(dialog: IntentDialog(LocalizedStringResource("\(message)")))
        } catch let failure as ShortcutActions.Failure {
            throw ShortcutIntentError(message: failure.message)
        }
    }
}

// Tek bir aktarım, eşitleme çifti ya da bağlantı için eylemler (madde 98). Her biri arka planda, çalışan uygulamayla
// yapılır ve arayüzün çağırdığı model işlevine gider (`ShortcutActions`); kullanıcının yanıtı gerektiğinde (karşılaştırılmamış
// çift, yüklenmeyi bekleyen dosyalar, kullanımdaki birim, bağlanamayan bağlantı) ana pencere öne gelir ve uygulama sorar.

/// Aktarımı Duraklat: listedeki Duraklat düğmesinin yolu.
struct PauseTransferIntent: AppIntent {
    static let title: LocalizedStringResource = "intentPauseTransferTitle"
    static let description = IntentDescription("intentPauseTransferDescription")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "intentTransferParameter")
    var transfer: TransferEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await ShortcutIntentError.dialog { try await ShortcutActions.pauseTransfer(transfer.id, model: ShortcutActions.model()) })
    }
}

/// Aktarımı Sürdür: listedeki Sürdür düğmesinin yolu (disk, klasör izni ve pil beklemesi denetimleriyle).
struct ResumeTransferIntent: AppIntent {
    static let title: LocalizedStringResource = "intentResumeTransferTitle"
    static let description = IntentDescription("intentResumeTransferDescription")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "intentTransferParameter")
    var transfer: TransferEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await ShortcutIntentError.dialog { try await ShortcutActions.resumeTransfer(transfer.id, model: ShortcutActions.model()) })
    }
}

/// Şimdi Eşitle: Eşitleme listesindeki ve menü çubuğundaki Şimdi Eşitle'nin yolu.
struct SyncNowIntent: AppIntent {
    static let title: LocalizedStringResource = "syncNow"
    static let description = IntentDescription("intentSyncNowDescription")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "intentSyncPairParameter")
    var pair: SyncPairEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await ShortcutIntentError.dialog { try await ShortcutActions.syncNow(pair.id, model: ShortcutActions.model()) })
    }
}

/// Finder'da Bağla: kenar çubuğundaki ve menü çubuğundaki Finder'da Bağla'nın yolu.
struct MountConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "volumeMount"
    static let description = IntentDescription("intentMountDescription")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "intentConnectionParameter")
    var connection: ConnectionEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await ShortcutIntentError.dialog { try await ShortcutActions.mount(connection.id, model: ShortcutActions.model()) })
    }
}

/// Bağlamayı Kaldır: birim satırındaki Bağlamayı Kaldır'ın yolu (bekleyen yüklemeler ve kullanımdaki birim sorulur).
struct UnmountConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "volumeUnmount"
    static let description = IntentDescription("intentUnmountDescription")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "intentConnectionParameter")
    var connection: ConnectionEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await ShortcutIntentError.dialog { try await ShortcutActions.unmount(connection.id, model: ShortcutActions.model()) })
    }
}

/// Alternatif Hızı Ayarla: menü çubuğundaki ve araç çubuğundaki alternatif hız anahtarının yolu.
struct SetAlternativeSpeedIntent: AppIntent {
    static let title: LocalizedStringResource = "intentAltSpeedTitle"
    static let description = IntentDescription("intentAltSpeedDescription")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "intentAltSpeedParameter", default: .on)
    var mode: AlternativeSpeedMode

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: try await ShortcutIntentError.dialog {
            try await ShortcutActions.setAlternativeSpeed(mode == .on, model: ShortcutActions.model())
        })
    }
}

/// Kestirmenin gösterdiği hata: uygulamanın dilindeki ileti, bağlantıyı içermez.
struct ShortcutIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource("\(message)") }

    /// Eylemin yanıtı; `ShortcutActions.Failure` kestirmenin hatası olur.
    @MainActor
    static func dialog(_ body: () async throws -> String) async throws -> IntentDialog {
        do {
            return IntentDialog(LocalizedStringResource("\(try await body())"))
        } catch let failure as ShortcutActions.Failure {
            throw ShortcutIntentError(message: failure.message)
        }
    }
}

/// Siri ve Spotlight'ın kendiliğinden sunduğu kestirmeler. Cümleler İngilizce yazılır ve `AppShortcuts.strings`'in
/// anahtarlarıdır; Türkçe ve Romence karşılıkları `Scripts/dev/strings_source.py`'deki `APP_SHORTCUTS`'tan üretilir.
struct DescarcatorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddLinkIntent(),
            phrases: ["Add a link to \(.applicationName)", "Download a link with \(.applicationName)"],
            shortTitle: "intentAddLinkTitle",
            systemImageName: "link.badge.plus"
        )
        AppShortcut(
            intent: PauseAllIntent(),
            phrases: ["Pause all downloads in \(.applicationName)", "Pause \(.applicationName)"],
            shortTitle: "intentPauseAllTitle",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResumeAllIntent(),
            phrases: ["Resume all downloads in \(.applicationName)", "Resume \(.applicationName)"],
            shortTitle: "intentResumeAllTitle",
            systemImageName: "play.circle"
        )
        // Madde 98: parametreli cümleler. Çiftlerin ve bağlantıların adları `updateAppShortcutParameters()` ile bildirilir
        // (`AppModel.refreshShortcutParameters`); aktarımların adları sık değiştiği için cümlelerde yoktur, eylemleri
        // Kestirmeler'de seçilir.
        AppShortcut(
            intent: SyncNowIntent(),
            phrases: ["Sync \(\.$pair) with \(.applicationName)"],
            shortTitle: "syncNow",
            systemImageName: "arrow.triangle.2.circlepath"
        )
        AppShortcut(
            intent: MountConnectionIntent(),
            phrases: ["Mount \(\.$connection) with \(.applicationName)"],
            shortTitle: "volumeMount",
            systemImageName: "externaldrive.badge.plus"
        )
        AppShortcut(
            intent: UnmountConnectionIntent(),
            phrases: ["Unmount \(\.$connection) in \(.applicationName)"],
            shortTitle: "volumeUnmount",
            systemImageName: "eject"
        )
        AppShortcut(
            intent: SetAlternativeSpeedIntent(),
            phrases: ["Turn alternative speed \(\.$mode) in \(.applicationName)"],
            shortTitle: "intentAltSpeedTitle",
            systemImageName: "tortoise"
        )
    }
}

extension AppModel {
    /// Siri cümlelerindeki çift ve bağlantı adlarını yeniler (madde 98; yalnızca gerçek uygulama paketinde).
    func refreshShortcutParameters() {
        guard Bundle.main.bundleIdentifier == AppInfo.bundleIdentifier else { return }
        DescarcatorShortcuts.updateAppShortcutParameters()
    }
}
