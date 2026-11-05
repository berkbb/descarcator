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
            let message = try await ShortcutActions.uploadFiles(files.compactMap(\.fileURL), connection: connection, folder: folder,
                                                                model: ShortcutActions.model())
            return .result(dialog: IntentDialog(LocalizedStringResource("\(message)")))
        } catch let failure as ShortcutActions.Failure {
            throw ShortcutIntentError(message: failure.message)
        }
    }
}

/// Kestirmenin gösterdiği hata: uygulamanın dilindeki ileti, bağlantıyı içermez.
struct ShortcutIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource("\(message)") }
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
    }
}
